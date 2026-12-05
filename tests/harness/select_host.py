"""Resolve one shell for the Lock harness, including in a standalone plugin checkout."""

import json
import os
from pathlib import Path
import re
import sys

RELEASES = {"4.5": "FOAMY_HOST_45", "4.6": "FOAMY_HOST_46"}


def release_of(version):
    match = re.fullmatch(r"(?:[0-9]+:)?([0-9]+\.[0-9]+)[.\w+~-]*", version)
    if not match or match[1] not in RELEASES:
        raise SystemExit(f"unsupported Omarchy version {version!r}")
    return match[1]


def host_text(path):
    # A package record or Bar.qml fits in 1 MiB on both supported releases.
    limit = 1024 * 1024
    with path.open("rb") as source:
        data = source.read(limit + 1)
    if len(data) > limit:
        raise SystemExit(f"{path} exceeds the 1 MiB host metadata limit")
    return data.decode("utf-8")


def installed_release(root):
    versions = []
    for desc in (root / "var/lib/pacman/local").glob("omarchy-*/desc"):
        text = host_text(desc)
        if "\n%NAME%\nomarchy\n" in "\n" + text:
            versions.extend(re.findall(r"^%VERSION%\n([^\n]+)$", text, re.M))
    if len(versions) != 1:
        raise SystemExit(f"expected one installed omarchy package under {root}/var/lib/pacman/local")
    return release_of(versions[0])


def fixture_release(shell, installed, root, named):
    if not all((shell / part).is_dir() for part in ("Ui", "Commons")):
        raise SystemExit(f"no Omarchy shell at {shell}")
    path = shell.resolve()
    package = installed_release(root) if path == installed.resolve() else None
    if path.parts[-4:] == ("usr", "share", "omarchy", "shell"):
        info = path.parents[3] / ".PKGINFO"
        if info.is_file():
            text = host_text(info)
            versions = re.findall(r"^pkgver = (.+)$", text, re.M)
            if re.findall(r"^pkgname = (.+)$", text, re.M) != ["omarchy"] or len(versions) != 1:
                raise SystemExit(f"{info} does not identify one omarchy package")
            extracted = release_of(versions[0])
            if package and extracted != package:
                raise SystemExit(f"{info} says {extracted}, installed package says {package}")
            package = extracted
    bar = shell / "plugins/bar/Bar.qml"
    text = host_text(bar) if bar.is_file() else ""
    # The same release-specific bar geometry as foamy-kit's _bar_window_of.
    shapes = [
        release
        for release, marker in (
            ("4.5", "implicitHeight: root.vertical ? 0 : (screen ? screen.height : thickness)"),
            ("4.6", "property int surfaceThickness"),
        )
        if marker in text
    ]
    identity = package or named or (shapes[0] if len(shapes) == 1 else None)
    if not identity or (named and identity != named) or (len(shapes) == 1 and shapes[0] != identity):
        raise SystemExit(
            f"{shell}: incompatible or unknown Omarchy release (requested {named}, package {package}, bar {shapes})"
        )
    return identity


def standalone(choice):
    root = Path(os.environ.get("FOAMY_PACKAGE_ROOT") or "/").absolute()
    installed = root / "usr/share/omarchy/shell"
    test_root = os.environ.get("OMARCHY_TEST_ROOT")
    configured = [
        (None, Path(test_root) / "shell" if test_root else None),
        *((key, os.environ.get(var)) for key, var in RELEASES.items()),
        (None, os.environ.get("OMARCHY_SHELL_PATH")),
    ]
    hint, path = next(((key, path) for key, path in configured if path), (None, installed))
    if choice == "installed":
        hint, path = None, installed
    elif choice in RELEASES:
        if override := os.environ.get(RELEASES[choice]):
            hint, path = choice, override
        elif hint is not None:
            hint, path = None, installed
    shell = Path(path).absolute()
    release = fixture_release(shell, installed, root, hint)
    if choice in RELEASES and release != choice:
        if shell != installed and fixture_release(installed, installed, root, None) == choice:
            return choice, installed
        raise SystemExit(f"no Omarchy {choice} shell; set {RELEASES[choice]}")
    return release, shell


def selected(choice):
    if choice not in ("auto", "installed", *RELEASES):
        raise SystemExit(f"unknown host {choice!r}")
    configured = os.environ.get("FOAMY_KIT")
    preview = Path(configured or Path.home() / "GitHub/Personal/foamy-kit") / "preview"
    if (preview / "harness.py").is_file():
        sys.path.insert(0, str(preview))
        import harness

        if hasattr(harness, "test_host"):
            return harness.host_dir(harness.test_host() if choice == "auto" else choice, strict=True)
    elif configured:
        raise SystemExit(f"FOAMY_KIT={configured} has no preview/harness.py")
    return standalone(choice)


if __name__ == "__main__":
    try:
        release, path = selected(sys.argv[1])
        print(json.dumps([release, str(path)]))
    except (OSError, UnicodeError) as error:
        sys.exit(str(error))
