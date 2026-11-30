"""Exercise the real artwork controller and helper without a real desktop lock."""

import importlib.util
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import time

source = Path(__file__).resolve().parents[1]
# foamy-kit's test helpers (the harness's isolation and condition waits).
KIT = Path(os.environ.get("FOAMY_KIT", Path.home() / "GitHub/Personal/foamy-kit"))
sys.path.insert(0, str(KIT / "preview"))
import harness  # noqa: E402
import hostenv  # noqa: E402

# Fixture images (the helper itself is tested in artwork_test.py).
spec = importlib.util.spec_from_file_location("png_fixture", source / "tests" / "png_fixture.py")
artwork = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artwork)

HELPER_STAND_IN = """#!/usr/bin/python3 -I
import json, os, signal, sys, time
REAL = %r
line = sys.stdin.buffer.readline()
request = json.loads(line)
with open(os.environ["HOME"] + "/jobs", "a") as record:
    record.write(request["url"] + "\\n")
if request["url"].endswith("slow.png"):
    signal.signal(signal.SIGTERM, lambda *_: None)
    release = os.environ["HOME"] + "/release-slow"
    deadline = time.monotonic() + 20
    while not os.path.exists(release) and time.monotonic() < deadline:
        time.sleep(0.02)
    print(json.dumps({"ok": True, "path": os.environ["XDG_CACHE_HOME"] + "/omarchy/foamy.lock/artwork/" + "a" * 64 + ".png"}))
elif request["url"].endswith("hostile.png"):
    print(json.dumps({"ok": True, "path": "/tmp/" + "a" * 64 + ".png"}))
elif request["url"].endswith("sibling.png"):
    # As long as a real cache path, so only the directory check can refuse it.
    print(json.dumps({"ok": True, "path": os.environ["XDG_CACHE_HOME"] + "/omarchy/foamy.lock/artworx/" + "a" * 64 + ".png"}))
elif request["url"].endswith("dotdot.png"):
    print(json.dumps({"ok": True, "path": os.environ["XDG_CACHE_HOME"] + "/omarchy/foamy.lock/artwork/../" + "a" * 64 + ".png"}))
elif request["url"].endswith("garbage.png"):
    print("not json")
elif request["url"].endswith("leaky.png"):
    print(json.dumps({"ok": False, "error": "https://secret.example/token"}))
else:
    read, write = os.pipe()
    os.write(write, line)
    os.close(write)
    os.dup2(read, 0)
    os.execv(REAL, [REAL, *sys.argv[1:]])
"""

SHELL_QML = """import QtQuick
import Quickshell
import Quickshell.Io
ShellRoot {
  QtObject {
    id: fixturePlayer
    property string uniqueId: "fixture"
    property string trackTitle: "Track"
    property string trackArtist: "Artist"
    property string trackArtUrl: ""
  }
  Artwork { id: artwork; player: fixturePlayer }
  IpcHandler {
    target: "test"
    function track(url: string, title: string): string {
      fixturePlayer.trackTitle = title; fixturePlayer.trackArtUrl = url; return "ok"
    }
    // A burst of track changes in one call ("url<TAB>title" lines): separate
    // IPC calls can land further apart than the debounce window on a busy
    // machine. Not JSON: qs ipc reads a JSON array as several arguments.
    function tracks(list: string): string {
      for (const line of list.split("\n")) {
        const [url, title] = line.split("\t")
        fixturePlayer.trackTitle = title; fixturePlayer.trackArtUrl = url
      }
      return "ok"
    }
    function lock(value: bool): string { artwork.locked = value; return "ok" }
    function enabled(value: bool): string { artwork.allowed = value; return "ok" }
    function unstartable(value: bool): string { artwork.testUnstartable = value; return "ok" }
    function status(): string {
      return JSON.stringify({state: artwork.state, error: artwork.error, path: artwork.path,
        busy: artwork.busy, pending: artwork.testPending, entries: artwork.entries.length,
        starts: artwork.testStarts,
        hold: (artwork.cached(artwork.requestKey) || {}).retryAt - Date.now()})
    }
  }
}
"""

# Sockets live in hostenv.socket_dir() so XDG_RUNTIME_DIR fits Unix's 107-byte
# sun_path limit even when TMPDIR is long ("Failed to start IPC server").
base = Path(tempfile.mkdtemp(prefix=f"foamy-artwork-runtime-{os.getpid()}-"))
sockets = None
shell = None
log_path = base / "runtime.log"
try:
    sockets = hostenv.socket_dir("foamy-artwork-s-")
    app = base / "app"
    app.mkdir()
    runtime = sockets / "runtime"
    runtime.mkdir(mode=0o700)
    cache = base / "cache"
    cache.mkdir()
    shutil.copy(source / "Model.js", app)
    # The worker's command, switchable to one that can't start (no exited(),
    # only `running` going false), a count of started jobs (the helper's own
    # record misses a job cancelled before the helper read its request), and
    # whether a job is waiting in the debounce: no job starts without one or a
    # busy worker, so "not busy, nothing pending, starts unchanged" proves that
    # none will start, without waiting for one.
    controller = (source / "Artwork.qml").read_text()
    for before, after in [
        (
            "  property bool busy: false\n",
            "  property bool busy: false\n  property bool testUnstartable: false\n  property int testStarts: 0\n"
            "  readonly property bool testPending: debounce.running\n",
        ),
        ("    lastStarted = Date.now()\n", "    lastStarted = Date.now()\n    testStarts += 1\n"),
        (
            "    command: FoamyNative.command(",
            '    command: root.testUnstartable ? [root.cacheHome + "/no-such-command"] : FoamyNative.command(',
        ),
    ]:
        assert controller.count(before) == 1, "Artwork.qml no longer contains " + repr(before)
        controller = controller.replace(before, after)
    (app / "Artwork.qml").write_text(controller)
    # The plugin's stamped kit (FoamyNative) and a recording stand-in for the
    # helper at bin/<arch>/foamy-lock-helper: it logs each real invocation and
    # execs the real helper. The slow case ignores SIGTERM and answers only once
    # the test creates $HOME/release-slow (or after 20 s), so the test cancels it
    # while it surely runs and proves that generation checks reject the late
    # result of a cancelled job. The hostile cases answer what a broken or
    # compromised helper could: a path outside the cache, a path that climbs
    # out of it, a line that is not JSON, and an error that carries a URL.
    (app / "kit").symlink_to(source / "kit", target_is_directory=True)
    machine = platform.machine()
    helper = app / "bin" / machine / "foamy-lock-helper"
    helper.parent.mkdir(parents=True)
    helper.write_text(HELPER_STAND_IN % str(source / "bin" / machine / "foamy-lock-helper"))
    helper.chmod(0o755)
    for name, color in [("first.png", [34, 120, 156]), ("second.png", [140, 90, 55])]:
        (cache / name).write_bytes(artwork.encode_png(bytes(color) * 256 * 256))
    (app / "shell.qml").write_text(SHELL_QML)
    env = dict(
        os.environ,
        HOME=str(base),
        TMPDIR=str(sockets),
        XDG_RUNTIME_DIR=str(runtime),
        XDG_CACHE_HOME=str(cache),
        QT_QPA_PLATFORM="offscreen",
        QT_QPA_PLATFORMTHEME="basic",
        QT_STYLE_OVERRIDE="Fusion",
    )
    # No Omarchy command, audio server, display or desktop bus: the controller
    # runs only the helper (qs gets dbus-run-session's private bus).
    hostenv.isolate(env, base, session_bus=f"unix:path={sockets}/no-session-bus")
    env.update(
        PULSE_SERVER=f"unix:{sockets}/no-pulse",
        PIPEWIRE_REMOTE=f"{sockets}/no-pipewire",
        DBUS_SYSTEM_BUS_ADDRESS=f"unix:path={sockets}/no-system-bus",
    )

    def ipc(method, *args):
        return subprocess.check_output(
            ["quickshell", "ipc", "-p", str(app), "call", "test", method, *args],
            env=env,
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=3,
        ).strip()

    def status():
        return json.loads(ipc("status"))

    def wait_for(predicate):
        def matching():
            try:
                value = status()
            except (ValueError, subprocess.SubprocessError):
                return None
            return value if predicate(value) else None

        value = harness.wait_for(matching, 7, interval=0.04)
        if value is None:
            raise AssertionError("Artwork state timed out: " + repr(status()))
        return value

    def jobs():
        return (base / "jobs").read_text().splitlines() if (base / "jobs").exists() else []

    with log_path.open("w") as log:
        # The group takes dbus-run-session, its bus, qs and the helpers qs started.
        shell = hostenv.ProcessGroup(
            ["dbus-run-session", "--", "quickshell", "-p", str(app), "--no-color"],
            env=env,
            stdout=log,
            stderr=log,
        )
        wait_for(lambda s: s["state"] == "empty")
        first, second = (cache / "first.png").as_uri(), (cache / "second.png").as_uri()
        ipc("track", first, "First")
        ready = wait_for(lambda s: s["state"] == "ready" and not s["busy"])
        first_path = ready["path"]
        assert Path(first_path).is_file()
        assert len(jobs()) == 1
        ipc("lock", "true")
        assert status()["path"] == first_path
        starts = status()["starts"]
        ipc("track", second, "Second")
        missed = status()
        assert missed["state"] == "locked-miss" and not missed["path"], missed
        assert not missed["busy"] and not missed["pending"] and missed["starts"] == starts, (
            "a cache miss while locked started or queued a helper: " + repr(missed)
        )
        assert len(jobs()) == 1
        ipc("track", first, "First")
        assert status()["path"] == first_path
        ipc("lock", "false")
        before, starts = len(jobs()), status()["starts"]
        ipc("track", "https://images.example.com/cover.png", "Remote")
        denied = wait_for(lambda s: s["state"] == "fallback" and not s["busy"])
        assert denied["error"] == "host-not-allowed"
        assert not denied["pending"] and denied["starts"] == starts and len(jobs()) == before, (
            "a host outside artworkHosts started or queued a helper: " + repr(denied)
        )
        # A failed thumbnail is held for 60 s: going back to its track, or
        # locking and unlocking, shows the failure again without a new job.
        (cache / "broken.png").write_bytes(b"not an image")
        broken = (cache / "broken.png").as_uri()
        count = len(jobs())
        ipc("track", broken, "Broken")
        failed = wait_for(lambda s: s["state"] == "fallback" and not s["busy"] and len(jobs()) == count + 1)
        assert failed["error"] == "unsupported-format", failed
        assert 55000 < failed["hold"] <= 60000, "a failed thumbnail is not held for 60 s: " + repr(failed)
        held = failed["starts"]
        ipc("track", first, "First")
        assert status()["state"] == "ready"
        for step in ["track", "lock"]:
            if step == "track":
                ipc("track", broken, "Broken")
            else:
                ipc("lock", "true")
                ipc("lock", "false")
            again = status()
            assert again["state"] == "fallback" and again["error"] == "unsupported-format", (step, again)
            assert not again["busy"] and not again["pending"] and again["starts"] == held, (
                "failed artwork was retried without backoff after " + step + ": " + repr(again)
            )
        assert len(jobs()) == count + 1
        count = len(jobs())
        ipc("track", (cache / "slow.png").as_uri(), "Slow")
        wait_for(lambda s: s["busy"] and len(jobs()) > count)
        ipc("lock", "true")
        (base / "release-slow").touch()
        wait_for(lambda s: not s["busy"])
        assert status()["state"] == "locked-miss" and not status()["path"], "late cancelled result was accepted"
        # Unlocking retries the cancelled track (released, so it answers at
        # once); let it settle so its job can't count towards the burst.
        ipc("lock", "false")
        wait_for(lambda s: s["state"] == "ready" and not s["busy"])
        # Several changes inside the debounce window should launch only the last.
        count, starts = len(jobs()), status()["starts"]
        burst = [(first, "Changing 1"), (first, "Changing 2"), (second, "Final")]
        # qs ipc exits 0 when a call is refused; only the answer says it ran.
        assert ipc("tracks", "\n".join(url + "\t" + title for url, title in burst)) == "ok"
        ready = wait_for(lambda s: s["state"] == "ready" and not s["busy"])
        assert ready["path"] != first_path and Path(ready["path"]).is_file()
        assert ready["starts"] == starts + 1 and len(jobs()) == count + 1, "a burst started more than one job"
        # A worker that can't start reports no exit: the job still ends (no
        # busy left behind, well before the 10 s watchdog), and later tracks
        # still get a worker.
        for name, color in [("unstartable.png", [9, 99, 199]), ("after.png", [199, 99, 9])]:
            (cache / name).write_bytes(artwork.encode_png(bytes(color) * 256 * 256))
        count = len(jobs())
        ipc("unstartable", "true")
        ipc("track", (cache / "unstartable.png").as_uri(), "Unstartable")
        started = time.monotonic()
        failed = wait_for(lambda s: s["state"] == "fallback" and not s["busy"])
        assert failed["error"] == "helper-exited", failed
        assert time.monotonic() - started < 5, "settled by the watchdog, not the failed start"
        assert len(jobs()) == count
        ipc("unstartable", "false")
        ipc("track", (cache / "after.png").as_uri(), "After")
        ready = wait_for(lambda s: s["state"] == "ready" and not s["busy"])
        assert Path(ready["path"]).is_file() and len(jobs()) == count + 1
        # A reply the view must not trust leaves the fallback in place and
        # reports a fixed code: an image path outside <cache>/artwork/<hash>.png
        # never reaches the view, and an error text never reaches the log.
        for name in ["hostile.png", "sibling.png", "dotdot.png", "garbage.png", "leaky.png"]:
            ran = len(jobs()) + 1
            ipc("track", (cache / name).as_uri(), "Hostile " + name)
            rejected = wait_for(lambda s, ran=ran: s["state"] == "fallback" and not s["busy"] and len(jobs()) == ran)
            assert rejected["error"] == "invalid-helper-result" and not rejected["path"], (name, rejected)
        assert "secret.example" not in log_path.read_text(), "a helper's error text reached the log"
        # No helper for this CPU (bash's exec exits 127): fallback, logged
        # once, and no helper is started for later tracks.
        helper.rename(helper.with_name("moved-away"))
        for index in range(3):
            (cache / f"other{index}.png").write_bytes(artwork.encode_png(bytes([index, 1, 2]) * 256 * 256))
        ipc("track", (cache / "other0.png").as_uri(), "Unavailable")
        unavailable = wait_for(lambda s: s["state"] == "fallback" and not s["busy"])
        assert unavailable["error"] == "helper-unavailable", unavailable
        for index in [1, 2]:
            ipc("track", (cache / f"other{index}.png").as_uri(), f"Unavailable {index}")
            state = status()
            assert state["state"] == "fallback" and state["error"] == "helper-unavailable" and not state["busy"], state
        helper.with_name("moved-away").rename(helper)
        ipc("enabled", "false")
        assert status()["state"] == "empty" and not status()["path"]
        assert log_path.read_text().count("foamy.lock artwork: helper-unavailable") == 1, "logged once"
        print(
            "PASS: real thumbnail, locked cache hit/miss, denied HTTPS, 60 s hold of a failed thumbnail, cancellation, stale result, coalescing, unstartable worker, hostile helper replies, unavailable helper, disabled artwork"
        )
finally:
    if shell is not None:
        shell.stop()
    if log_path.exists():
        print(log_path.read_text())
    if sockets is not None:
        shutil.rmtree(sockets, ignore_errors=True)
    shutil.rmtree(base, ignore_errors=True)
