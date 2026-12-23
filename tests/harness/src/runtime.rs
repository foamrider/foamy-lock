//! The runtime test: the real Service.qml in an offscreen Quickshell with a
//! simulated session lock, PAM and view, stand-in desktop commands on PATH, a
//! fake Omarchy tree and shell.json, driven over `quickshell ipc` and checked
//! through `lock status`. It never locks the desktop or authenticates a user.

use std::collections::BTreeMap;
use std::fs;
use std::io::Read;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::os::unix::process::CommandExt;
use std::panic::Location;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::thread::sleep;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};

use crate::{app, host, png};

type R<T = ()> = Result<T, String>;

const SHELL: &str = include_str!("runtime.qml");
const SESSION_LOCK: &str = include_str!("../fixtures/mocks/SessionLock.qml");
const PAM_CONTEXT: &str = include_str!("../fixtures/mocks/PamContext.qml");
const LOCK_VIEW: &str = include_str!("../fixtures/mocks/LockView.qml");
const IDLE_MONITOR: &str = include_str!("../fixtures/mocks/IdleMonitor.qml");
const HYPRLAND: &str = include_str!("../fixtures/mocks/Hyprland.qml");
const PNG_MAGIC: &[u8; 8] = b"\x89PNG\r\n\x1a\n";
/// shell.json's default: the stock lock plugin is disabled.
const STOCK_OFF: &[&str] = &["omarchy.lock"];
const ENROLLED: &str = "found 1 devices\n - #0: right-index-finger\n";
const PROBE_ERROR: &str = "D-Bus activation failed\n";

/// Every command that could affect the desktop, replaced; identity probes
/// also answer with test data. (name, script body after `#!/bin/sh`.)
const COMMANDS: [(&str, &str); 11] = [
    // FoamyPeerIpc's fallback for a target IpcRegistry can't run: recorded,
    // and answered as omarchy-shell answers a missing function.
    (
        "omarchy-shell",
        r#"printf "%s\n" "$*" >> "$HOME/omarchy-shell-calls"; echo "Function not found.""#,
    ),
    // $HOME/getent-hang and $HOME/fprintd-hang make those probes hang (the
    // pid in getent-pid, fprintd-pid); $HOME/getent-name is the real name.
    (
        "getent",
        r#"if [ -e "$HOME/getent-hang" ]; then sleep 60 & echo $! > "$HOME/getent-pid"; wait; fi
printf "fixture:x:1000:1000:%s:%s:/bin/sh\n" "$(cat "$HOME/getent-name" 2>/dev/null || echo "Foamy User")" "$HOME""#,
    ),
    ("busctl", "exit 1"),
    ("magick", "exit 1"),
    (
        "fprintd-list",
        r#"if [ -e "$HOME/fprintd-hang" ]; then sleep 60 & echo $! > "$HOME/fprintd-pid"; wait; fi
cat "$HOME/fingerprint-output" 2>/dev/null || echo no"#,
    ),
    (
        "omarchy-hyprland-session-lock-stranded",
        "printf \"%s\\n\" \"$1\" > \"$HOME/stranded-parent\"\nexit \"$(cat \"$HOME/stranded-result\" 2>/dev/null || echo 1)\"",
    ),
    // omarchy-system-wake as Omarchy ships it: display on, keyboard restore,
    // the clamshell check, each step's status ignored. $HOME/wake-plan says
    // what each run does, one line per run, taken in order (none: works):
    // "exit127" ends at once with 127, as a missing command does;
    // "hang-early" hangs before display on until its deadline kills it;
    // "hang-restore" hangs in the keyboard restore, after display on;
    // "hold-early" waits before display on until $HOME/wake-held is
    // removed, "hold-dark" too and then runs as "dark"; "dark" runs every
    // step, but display on has no effect. $HOME/wake-hang makes every
    // keyboard restore hang (a hang's or hold's pid in wake-pid). $HOME/blank-slow holds the display-off step for that
    // many seconds, and $HOME/blank-hold holds it until the file is removed
    // (either one's pid in blank-pid). $HOME/dpms is the fake compositor's
    // DPMS state (mocks/Hyprland.qml): display on lights it, and the
    // display-off step turns it off once it is done, unless
    // $HOME/blank-fails says that the step does not take effect.
    // $HOME/keyboard is the keyboard backlight: the blank's first step
    // turns it off, the wake's restore lights it. Blanks are counted as
    // "omarchy-brightness-display" lines, display on as
    // "omarchy-brightness-display on".
    (
        "omarchy-system-wake",
        r#"printf "%s\n" "omarchy-system-wake" >> "$HOME/calls"
step=
if [ -s "$HOME/wake-plan" ]; then step=$(head -n 1 "$HOME/wake-plan"); sed -i 1d "$HOME/wake-plan"; fi
case $step in
exit127) exit 127 ;;
hang-early) sleep 60 & echo $! > "$HOME/wake-pid"; wait ;;
hold-early) touch "$HOME/wake-held"; (while [ -e "$HOME/wake-held" ]; do sleep 0.05; done) & echo $! > "$HOME/wake-pid"; wait ;;
hold-dark) touch "$HOME/wake-held"; (while [ -e "$HOME/wake-held" ]; do sleep 0.05; done) & echo $! > "$HOME/wake-pid"; wait
FAKE_DISPLAY_ON_FAILS=1; export FAKE_DISPLAY_ON_FAILS ;;
hang-restore) FAKE_RESTORE_HANGS=1; export FAKE_RESTORE_HANGS ;;
dark) FAKE_DISPLAY_ON_FAILS=1; export FAKE_DISPLAY_ON_FAILS ;;
esac
omarchy-brightness-display on
omarchy-brightness-keyboard restore
omarchy-hyprland-monitor-clamshell >/dev/null 2>&1 || true"#,
    ),
    (
        "omarchy-brightness-keyboard",
        r#"if [ "$1" = restore ]; then
printf "%s\n" "omarchy-brightness-keyboard restore" >> "$HOME/calls"
if [ -e "$HOME/wake-hang" ] || [ -n "$FAKE_RESTORE_HANGS" ]; then sleep 60 & echo $! > "$HOME/wake-pid"; wait; fi
echo lit > "$HOME/keyboard"
exit 0
fi
printf "%s\n" "omarchy-brightness-keyboard" >> "$HOME/calls"
if [ "$1" = off ]; then echo off > "$HOME/keyboard"; fi"#,
    ),
    (
        "omarchy-brightness-display",
        r#"if [ "$1" = on ]; then
printf "%s\n" "omarchy-brightness-display on" >> "$HOME/calls"
if [ -z "$FAKE_DISPLAY_ON_FAILS" ]; then echo on > "$HOME/dpms"; fi
exit 0
fi
printf "%s\n" "omarchy-brightness-display" >> "$HOME/calls"
if [ -e "$HOME/blank-slow" ]; then sleep "$(cat "$HOME/blank-slow")" & echo $! > "$HOME/blank-pid"; wait; fi
if [ -e "$HOME/blank-hold" ]; then (while [ -e "$HOME/blank-hold" ]; do sleep 0.05; done) & echo $! > "$HOME/blank-pid"; wait; fi
if [ "$1" = off ] && [ ! -e "$HOME/blank-fails" ]; then echo off > "$HOME/dpms"; fi"#,
    ),
    // The lock's wake check, `hyprctl monitors all -j` (anything else fails,
    // as hyprctl without a Hyprland session does): $HOME/monitors.json when
    // the test gives one, else two monitors in use with $HOME/dpms's state.
    // $HOME/check-hold holds it until removed. Each run is a "hyprctl
    // monitors" line in $HOME/checks.
    (
        "hyprctl",
        r#"if [ "$1 $2 $3" != "monitors all -j" ]; then exit 1; fi
if [ -e "$HOME/check-hold" ]; then (while [ -e "$HOME/check-hold" ]; do sleep 0.05; done) & wait; fi
printf "%s\n" "hyprctl monitors" >> "$HOME/checks"
if [ -e "$HOME/monitors.json" ]; then cat "$HOME/monitors.json"; [ ! -e "$HOME/monitor-query-error" ]; exit $?; fi
lit=true
if [ "$(cat "$HOME/dpms" 2>/dev/null)" = off ]; then lit=false; fi
printf '[{"name":"DP-1","disabled":false,"dpmsStatus":%s},{"name":"DP-2","disabled":false,"dpmsStatus":%s}]\n' "$lit" "$lit""#,
    ),
    // The wake's last step: recorded, never the real one.
    (
        "omarchy-hyprland-monitor-clamshell",
        r#"printf "%s\n" "omarchy-hyprland-monitor-clamshell" >> "$HOME/calls""#,
    ),
];

/// Fail the current check with the line it is on.
macro_rules! ensure {
    ($cond:expr) => {
        ensure!($cond, "{}", stringify!($cond))
    };
    ($cond:expr, $($message:tt)+) => {
        let holds: bool = $cond;
        if !holds {
            return Err(format!("runtime.rs:{}: {}", line!(), format!($($message)+)));
        }
    };
}

pub fn run(args: &[String]) -> R {
    let mut choice = host::DEFAULT.to_string();
    let mut rest = args.iter();
    while let Some(arg) = rest.next() {
        match arg.as_str() {
            "--host" => choice = rest.next().cloned().ok_or("--host needs a value")?,
            other => return Err(format!("unknown argument {other:?}")),
        }
    }
    let hosts = host::selected(&choice)?;
    let mut failed = Vec::new();
    for (name, shell) in &hosts {
        if hosts.len() > 1 {
            println!("== host {name}: {}", shell.display());
        }
        println!("Host {name}: {}", shell.display());
        if let Err(message) = run_host(shell) {
            eprintln!("{message}");
            failed.push(name.clone());
        }
    }
    if failed.is_empty() {
        Ok(())
    } else {
        Err(format!("runtime failed on host {}", failed.join(", ")))
    }
}

/// Point Service.qml at the mocks and the PAM fixture, and expose the timers
/// and PAM contexts the test drives. Every pattern must still be there.
fn patch_service(service: &str, pam: &Path) -> R<String> {
    let pam = pam.display().to_string();
    let aliases = "  id: root
  property alias testPasswordPam: passwordPam
  property alias testFingerprintPam: fingerprintPam
  property alias testRetry: fingerprintRetryTimer
  property alias testProbeRetry: fingerprintRecheckTimer
  property alias testResume: fingerprintResumeTimer
  property alias testWeatherRetry: weatherRetryTimer
  property alias testFoamyIpc: foamyLockIpc
  property alias testLockIpc: lockIpc
  property alias testWake: wakeProcess
  property alias testBlank: blankProcess
  property alias testDisplayCommands: displayCommands
  property alias testIdleBlank: idleBlankTimer
  property alias testInputIdle: lockInputMonitor
  property alias testDisplayWatch: displayPowerWatch
  property QtObject testHyprland: Mock.Hyprland {}
  property alias testPasswd: passwdIdentityProc
  property alias testAccounts: accountsIdentityProc
  property alias testFingerprintCheck: fingerprintCheckProc
  property alias testPoster: posterProc
  property alias testWallpaperProbe: wallpaperProbeProc
  property bool testPosterUnstartable: false
  property bool testWakeUnstartable: false
  property bool testNoScreens: false
  property alias testFingerprintReach: fingerprintReachTimer
  property bool testStaleLocked: false";
    let replacements = [
        ("import Quickshell.Wayland", "import \"mocks\" as Mock"),
        ("  id: root", aliases),
        (
            "readonly property bool locked: lockRequested",
            "readonly property bool locked: testStaleLocked || lockRequested",
        ),
        ("  WlSessionLock {", "  Mock.SessionLock {"),
        ("    WlSessionLockSurface {", "    Rectangle {"),
        ("  PamContext {", "  Mock.PamContext {"),
        ("LockView {", "Mock.LockView {"),
        ("  IdleMonitor {", "  Mock.IdleMonitor {"),
        // The display watch reads the fake compositor (no Hyprland session
        // reaches the test) every 0.5 s, each read answered within 0.25 s.
        (
            "readonly property var hyprlandIpc: hyprlandSession ? Hyprland : null",
            "readonly property var hyprlandIpc: testHyprland",
        ),
        (
            "readonly property int displayWatchMs: 5000",
            "readonly property int displayWatchMs: 500",
        ),
        (
            "readonly property int displayReadMs: 2000",
            "readonly property int displayReadMs: 250",
        ),
        ("  PanelWindow {", "  Rectangle {"),
        // A video wallpaper's still comes from the helper's video-probe; a
        // stand-in answers here ($HOME/fake-video-probe: missing is a
        // missing helper), and can hand over to the real one.
        (
            r#"readonly property var posterProbeCommand: FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["video-probe"])"#,
            r#"readonly property var posterProbeCommand: ["bash", "-c", "exec \"$0\" video-probe", root.home + "/fake-video-probe"]"#,
        ),
        // A wake that can't start (no exited(), only `running` going false),
        // switched on by testWakeUnstartable.
        (
            r#"    command: root.wakeDeadline.concat(["bash", "-c", "omarchy-system-wake"])"#,
            r#"    command: root.testWakeUnstartable ? [root.home + "/no-such-command"] : root.wakeDeadline.concat(["bash", "-c", "omarchy-system-wake"])"#,
        ),
        // A poster probe that can't start (no exited(), only `running` going
        // false), switched on by testPosterUnstartable.
        (
            r#"    command: ["timeout", "--kill-after=1s", "65s"].concat(root.posterProbeCommand)"#,
            r#"    command: root.testPosterUnstartable ? [root.home + "/no-such-command"] : ["timeout", "--kill-after=1s", "65s"].concat(root.posterProbeCommand)"#,
        ),
        (
            "    anchors {\n      top: true\n      bottom: true\n      left: true\n      right: true\n    }",
            "    width: 800; height: 600",
        ),
        (
            "var screens = Quickshell.screens || []",
            "var screens = root.testNoScreens ? [] : [{ name: \"fixture\", width: 1920, height: 1080 }]",
        ),
        // The weather polls every 2.5 s and retries a pending reply after 0.2 s.
        (
            "readonly property int weatherPollMs: 900000",
            "readonly property int weatherPollMs: 2500",
        ),
        (
            "readonly property int weatherRetryMs: 10000",
            "readonly property int weatherRetryMs: 200",
        ),
        // The wake and blank deadlines: 3 s each (display_commands waits
        // them out). They leave the overlap cases, which hold one of them
        // while several IPC calls run, room on a loaded machine.
        (
            r#"readonly property var wakeDeadline: ["timeout", "--kill-after=1s", "15s"]"#,
            r#"readonly property var wakeDeadline: ["timeout", "--kill-after=1s", "3s"]"#,
        ),
        (
            r#"readonly property var blankDeadline: ["timeout", "--kill-after=1s", "10s"]"#,
            r#"readonly property var blankDeadline: ["timeout", "--kill-after=1s", "3s"]"#,
        ),
        // The identity and fingerprint probes' deadlines: 2 s (probe_deadlines
        // waits them out).
        (
            r#"readonly property var identityDeadline: ["timeout", "--kill-after=1s", "5s"]"#,
            r#"readonly property var identityDeadline: ["timeout", "--kill-after=1s", "2s"]"#,
        ),
        (
            r#"readonly property var fingerprintProbeDeadline: ["timeout", "--kill-after=1s", "10s"]"#,
            r#"readonly property var fingerprintProbeDeadline: ["timeout", "--kill-after=1s", "2s"]"#,
        ),
        // Both PAM services are fixtures; enrollment must not depend on host setup.
        ("/etc/pam.d/omarchy-lock-password", &pam),
        ("/etc/pam.d/omarchy-lock-fingerprint", &pam),
    ];
    let mut text = service.to_string();
    for (from, to) in replacements {
        if !text.contains(from) {
            return Err(format!(
                "Service.qml no longer contains {from:?}; update runtime.rs"
            ));
        }
        text = text.replace(from, to);
    }
    // The preview window's layer-shell properties and input mask have no
    // Rectangle equivalent.
    Ok(text
        .split_inclusive('\n')
        .filter(|line| {
            !(line.ends_with('\n')
                && line.strip_prefix("    ").is_some_and(|rest| {
                    rest.starts_with("WlrLayershell.")
                        || rest.starts_with("exclusionMode:")
                        || rest.starts_with("mask:")
                }))
        })
        .collect())
}

/// Python truthiness, which the checks below were written against.
fn truthy(value: &Value) -> bool {
    match value {
        Value::Null => false,
        Value::Bool(value) => *value,
        Value::Number(value) => value.as_f64() != Some(0.0),
        Value::String(value) => !value.is_empty(),
        Value::Array(value) => !value.is_empty(),
        Value::Object(value) => !value.is_empty(),
    }
}

/// The member at a dotted `path`; a missing one is an error.
fn at<'a>(value: &'a Value, path: &str) -> R<&'a Value> {
    path.split('.').try_fold(value, |value, key| {
        value
            .get(key)
            .ok_or_else(|| format!("no {path:?} in {value}"))
    })
}

fn on(value: &Value, path: &str) -> R<bool> {
    at(value, path).map(truthy)
}

fn num(value: &Value, path: &str) -> R<f64> {
    let found = at(value, path)?;
    found
        .as_f64()
        .ok_or_else(|| format!("{path:?} is not a number: {found}"))
}

fn text<'a>(value: &'a Value, path: &str) -> R<&'a str> {
    let found = at(value, path)?;
    found
        .as_str()
        .ok_or_else(|| format!("{path:?} is not a string: {found}"))
}

fn parse(reply: &str) -> R<Value> {
    serde_json::from_str(reply).map_err(|error| format!("not JSON ({error}): {reply:?}"))
}

fn write(path: &Path, contents: impl AsRef<[u8]>) -> R {
    fs::write(path, contents).map_err(app::io(path.display()))
}

fn read(path: &Path) -> R<String> {
    fs::read_to_string(path).map_err(app::io(path.display()))
}

fn link(target: impl AsRef<Path>, path: &Path) -> R {
    symlink(target, path).map_err(app::io(path.display()))
}

fn unlink(path: &Path) -> R {
    fs::remove_file(path).map_err(app::io(path.display()))
}

fn ms(millis: u64) {
    sleep(Duration::from_millis(millis));
}

/// Signal a process group (std has no killpg).
fn kill_group(child: &Child, signal: &str) {
    let _ = Command::new("kill")
        .arg(format!("-{signal}"))
        .arg(format!("-{}", child.id()))
        .stderr(Stdio::null())
        .status();
}

/// The temporary app, its home and the environment quickshell runs in.
struct Test {
    base: PathBuf,
    app: PathBuf,
    env: BTreeMap<String, String>,
    config: PathBuf,
    background: PathBuf,
    poster: PathBuf,
}

impl Test {
    fn create(base: &Path, shell: &Path) -> R<Self> {
        let source = app::plugin_root();
        let commons = shell.join("Commons");
        // Omarchy routes `lock` and the weather peer through IpcRegistry;
        // a shell without it is not one this plugin supports.
        ensure!(
            commons.join("IpcRegistry.qml").is_file(),
            "{} has no IpcRegistry.qml: unsupported Omarchy shell",
            commons.display()
        );
        let app = base.join("app");
        let mkdir = |path: &Path| fs::create_dir_all(path).map_err(app::io(path.display()));
        mkdir(&app.join("mocks"))?;
        link(&commons, &app.join("Commons"))?;
        // The plugin's stamped kit (FoamyIpc, FoamyI18n), catalogs, elements
        // (the preview banner) and preset thumbnails (the catalog names
        // them), unmodified.
        for name in ["kit", "i18n", "bin", "elements", "previews"] {
            link(source.join(name), &app.join(name))?;
        }
        // Model.js, FingerprintModel.js and any other script Service.qml may import.
        let mut copies = vec!["Artwork.qml".to_string()];
        for entry in fs::read_dir(&source).map_err(app::io(source.display()))? {
            let name = entry.map_err(app::io("plugin root"))?.file_name();
            let name = name.to_string_lossy();
            if name.ends_with(".js") {
                copies.push(name.into_owned());
            }
        }
        for name in &copies {
            write(
                &app.join(name),
                fs::read(source.join(name)).map_err(app::io(name))?,
            )?;
        }
        write(&app.join("mocks/SessionLock.qml"), SESSION_LOCK)?;
        write(&app.join("mocks/PamContext.qml"), PAM_CONTEXT)?;
        write(&app.join("mocks/LockView.qml"), LOCK_VIEW)?;
        write(&app.join("mocks/IdleMonitor.qml"), IDLE_MONITOR)?;
        write(&app.join("mocks/Hyprland.qml"), HYPRLAND)?;
        let pam = base.join("pam-password");
        write(&pam, "")?;
        let service = read(&source.join("Service.qml"))?;
        write(&app.join("Service.qml"), patch_service(&service, &pam)?)?;
        write(&app.join("shell.qml"), SHELL)?;
        app::register_types(&app)?;

        let runtime = base.join("runtime");
        mkdir(&runtime)?;
        fs::set_permissions(&runtime, fs::Permissions::from_mode(0o700))
            .map_err(app::io("runtime"))?;
        let bin = base.join("bin");
        mkdir(&bin)?;
        for (name, body) in COMMANDS {
            let path = bin.join(name);
            write(&path, format!("#!/bin/sh\n{body}\n"))?;
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755))
                .map_err(app::io(path.display()))?;
        }
        let omarchy = base.join("omarchy");
        // The stand-in for the helper's video-probe behind a video
        // wallpaper's still (posterProbeCommand, patched above).
        let poster = base.join("fake-video-probe");
        let background = base.join(".local/state/omarchy/current/background");
        let config = base.join(".config/omarchy/shell.json");
        // Omarchy's own poster.sh (ffmpegthumbnailer outside any sandbox) is
        // there but must never run: it leaves a mark if it does.
        let omarchy_poster = omarchy.join("shell/plugins/lock/poster.sh");
        for path in [&omarchy_poster, &background, &config] {
            mkdir(path.parent().unwrap_or(base))?;
        }
        write(
            &omarchy_poster,
            "#!/bin/sh\n: > \"$HOME/poster-sh-ran\"\nexit 1\n",
        )?;
        fs::set_permissions(&omarchy_poster, fs::Permissions::from_mode(0o755))
            .map_err(app::io(omarchy_poster.display()))?;
        // A real account picture goes through the sandboxed helper into the cache.
        let face: Vec<u8> = [200, 80, 40].repeat(256 * 256);
        write(&base.join(".face"), png::encode_rgb(256, 256, &face))?;

        // No desktop config, language, compositor or session bus reaches the shell.
        let mut env: BTreeMap<String, String> =
            host::hermetic(base, &runtime, &base.join("no-language"), shell)
                .into_iter()
                .filter(|(key, _)| key != "OMARCHY_LANGUAGE_FILE")
                .collect();
        let path = format!("{}:{}", bin.display(), env["PATH"]);
        for (key, value) in [
            ("USER", "fixture".to_string()),
            ("LOGNAME", "fixture".to_string()),
            ("XDG_CACHE_HOME", base.join("cache").display().to_string()),
            ("OMARCHY_PATH", omarchy.display().to_string()),
            ("QT_QPA_PLATFORM", "offscreen".to_string()),
            ("QT_QPA_PLATFORMTHEME", "basic".to_string()),
            ("QT_STYLE_OVERRIDE", "Fusion".to_string()),
            ("PATH", path),
        ] {
            env.insert(key.to_string(), value);
        }
        let test = Test {
            base: base.to_path_buf(),
            app,
            env,
            config,
            background,
            poster,
        };
        test.write_config(STOCK_OFF, json!({}))?;
        Ok(test)
    }

    fn path(&self, relative: &str) -> PathBuf {
        self.base.join(relative)
    }

    fn write_config(&self, disabled: &[&str], settings: Value) -> R {
        let mut plugin = json!({"id": "foamy.lock"});
        if let (Some(plugin), Value::Object(settings)) = (plugin.as_object_mut(), settings) {
            plugin.extend(settings);
        }
        let config =
            json!({"version": 1, "plugins": [plugin], "disabledPlugins": disabled}).to_string();
        write(&self.config, config)
    }

    /// Point the wallpaper link at `target` (None removes it).
    fn background(&self, target: Option<&Path>) -> R {
        if self.background.symlink_metadata().is_ok() {
            unlink(&self.background)?;
        }
        target.map_or(Ok(()), |target| link(target, &self.background))
    }

    fn spawn(&self, log_path: &Path) -> R<Child> {
        let log = fs::File::create(log_path).map_err(app::io(log_path.display()))?;
        Command::new("dbus-run-session")
            .args(["--", "quickshell", "-p"])
            .arg(&self.app)
            .arg("--no-color")
            .env_clear()
            .envs(&self.env)
            .stdin(Stdio::null())
            .stdout(log.try_clone().map_err(app::io("log"))?)
            .stderr(log)
            .process_group(0)
            .spawn()
            .map_err(app::io("dbus-run-session quickshell"))
    }

    /// `quickshell ipc call target method args…` against the test instance,
    /// trimmed; a non-zero exit or 3 s without an answer is an error.
    fn ipc(&self, target: &str, method: &str, args: &[&str]) -> R<String> {
        let call = format!("ipc call {target} {method} {args:?}");
        let mut command = vec!["call", target, method];
        command.extend_from_slice(args);
        self.quickshell_ipc(&call, &command)
    }

    /// `quickshell ipc -p <app> <command…>`, trimmed. A stuck instance must
    /// fail the run, not hang it: after 3 s its process group is killed.
    fn quickshell_ipc(&self, call: &str, command: &[&str]) -> R<String> {
        let mut child = Command::new("quickshell")
            .args(["ipc", "-p"])
            .arg(&self.app)
            .args(command)
            .env_clear()
            .envs(&self.env)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
            .map_err(app::io(call))?;
        let mut stdout = child.stdout.take().ok_or("no stdout")?;
        let (sender, receiver) = mpsc::channel();
        std::thread::spawn(move || {
            let mut output = Vec::new();
            let _ = sender.send(stdout.read_to_end(&mut output).map(|_| output));
        });
        let output = match receiver.recv_timeout(Duration::from_secs(3)) {
            Ok(output) => output.map_err(app::io(call))?,
            Err(_) => {
                kill_group(&child, "KILL");
                let _ = child.wait();
                return Err(format!("{call}: timed out after 3 s"));
            }
        };
        let status = child.wait().map_err(app::io(call))?;
        let output = String::from_utf8_lossy(&output).trim().to_string();
        if !status.success() {
            return Err(format!("{call}: {status}: {output}"));
        }
        Ok(output)
    }

    /// `quickshell ipc show`: each target and the names of what it offers
    /// (`function name`, or the line as printed for anything else).
    fn ipc_show(&self) -> R<BTreeMap<String, Vec<String>>> {
        let shown = self.quickshell_ipc("ipc show", &["show"])?;
        let mut targets: BTreeMap<String, Vec<String>> = BTreeMap::new();
        let mut current = None;
        for line in shown.lines().filter(|line| !line.trim().is_empty()) {
            if let Some(target) = line.strip_prefix("target ") {
                current = Some(target.trim().to_string());
                targets.entry(target.trim().to_string()).or_default();
                continue;
            }
            let target = current.clone().ok_or(format!("ipc show: {shown}"))?;
            let member = line.trim();
            let member = match member.strip_prefix("function ") {
                Some(rest) => format!("function {}", rest.split('(').next().unwrap_or(rest)),
                None => member.to_string(),
            };
            targets.entry(target).or_default().push(member);
        }
        Ok(targets)
    }

    fn test(&self, method: &str) -> R<String> {
        self.ipc("test", method, &[])
    }

    fn test_args(&self, method: &str, args: &[&str]) -> R<String> {
        self.ipc("test", method, args)
    }

    fn test_json(&self, method: &str) -> R<Value> {
        parse(&self.test(method)?)
    }

    fn lock(&self, method: &str) -> R<String> {
        self.ipc("lock", method, &[])
    }

    fn status(&self) -> R<Value> {
        parse(&self.lock("status")?)
    }

    fn wallpaper(&self) -> R<Value> {
        self.test_json("wallpaperState")
    }

    fn fingerprint(&self) -> R<Value> {
        self.test_json("fingerprintState")
    }

    fn refresh_wallpaper(&self) -> R {
        self.refresh_wallpaper_state().map(drop)
    }

    /// The wallpaper state right after the refresh call.
    fn refresh_wallpaper_state(&self) -> R<Value> {
        self.test_json("wallpaperRefresh")
    }

    /// Wait until no display command runs or waits to run again (a re-run
    /// waits while the commands are unsettled), so none can start later on
    /// its own.
    #[track_caller]
    fn display_settled(&self) -> R<Value> {
        let caller = Location::caller().line();
        let mut last = Value::Null;
        self.wait_for(|_| {
            last = self.test_json("displayCommands")?;
            Ok(["wake", "blank", "unsettled"]
                .iter()
                .all(|flag| !truthy(&last[*flag]))
                && last["phase"] == "idle")
        })
        .map_err(|error| {
            format!("runtime.rs:{caller}: display commands never settled ({error})")
        })?;
        Ok(last)
    }

    fn submit(&self, password: &str) -> R {
        self.ipc("test", "submit", &[password]).map(drop)
    }

    /// Poll `lock status` until `predicate` holds, for up to 5 s. Failed
    /// calls, unparsable replies and predicate errors are retried.
    #[track_caller]
    fn wait_for(&self, mut predicate: impl FnMut(&Value) -> R<bool>) -> R<Value> {
        let caller = Location::caller().line();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut last = String::new();
        while Instant::now() < deadline {
            match self.status() {
                Ok(state) => match predicate(&state) {
                    Ok(true) => return Ok(state),
                    Ok(false) => last = state.to_string(),
                    Err(error) => last = error,
                },
                Err(error) => last = error,
            }
            ms(50);
        }
        Err(format!(
            "runtime.rs:{caller}: Timed out waiting for state; last: {last}"
        ))
    }
}

fn run_host(shell: &Path) -> R {
    let base = app::temp_dir("foamy-lock-runtime")?;
    let test = Test::create(&base, shell)?;
    let log_path = base.join("runtime.log");
    let mut child = test.spawn(&log_path)?;
    let result = scenarios(&test);
    if matches!(child.try_wait(), Ok(None)) {
        kill_group(&child, "TERM");
        let deadline = Instant::now() + Duration::from_secs(3);
        while matches!(child.try_wait(), Ok(None)) && Instant::now() < deadline {
            ms(50);
        }
        if matches!(child.try_wait(), Ok(None)) {
            kill_group(&child, "KILL");
            let _ = child.wait();
        }
    }
    print!("{}", fs::read_to_string(&log_path).unwrap_or_default());
    println!("Runtime evidence: {}", base.display());
    result?;
    // Every host command the Service runs has a fake in `bin`.
    let unfaked = host::host_commands(&base);
    ensure!(
        unfaked.is_empty(),
        "host commands ran without a fake:\n{unfaked}"
    );
    Ok(())
}

fn scenarios(test: &Test) -> R {
    identity_conflict_registry(test)?;
    preview(test)?;
    look(test)?;
    video(test)?;
    user_presets(test)?;
    cover_art(test)?;
    weather(test)?;
    wallpaper(test)?;
    settings_and_password(test)?;
    no_screen(test)?;
    fingerprint(test)?;
    stranded(test)?;
    display_commands(test)?;
    wake_recovery(test)?;
    wake_request_boundaries(test)?;
    blank_after_resume(test)?;
    blank_after_outside_wake(test)?;
    blank_after_outside_light(test)?;
    lid_wake(test)?;
    failed_blank(test)?;
    display_watch_waits(test)?;
    probe_deadlines(test)?;
    launcher(test)?;
    // The password PAM file removed while the shell runs: no lock is
    // taken ("missing-pam" is foamy-idle-suspend's contract).
    unlink(&test.path("pam-password"))?;
    test.wait_for(|s| Ok(!on(s, "passwordPam")?))?;
    ensure!(test.lock("lock")? == "missing-pam");
    ensure!(!on(&test.status()?, "locked")?);
    println!(
        "PASS: settings reload/atomic save, invalid/missing settings retain policy and locking, disabled/timed blanking, simulated wrong/right password, missing PAM refuses lock, a lock ends the preview hold and preview refuses while locked"
    );
    Ok(())
}

fn identity_conflict_registry(test: &Test) -> R {
    let avatar_cache = test.path("cache/omarchy/foamy.lock/avatar.png");
    test.wait_for(|s| Ok(on(s, "passwordPam")? && !on(s, "configError")?))?;
    let state = test.wait_for(|s| Ok(on(s, "avatarRenderPath")? || on(s, "avatarError")?))?;
    ensure!(
        *at(&state, "avatarRenderPath")? == avatar_cache.display().to_string()
            && !on(&state, "avatarError")?,
        "{state}"
    );
    let cached = fs::read(&avatar_cache).map_err(app::io(avatar_cache.display()))?;
    ensure!(
        cached.starts_with(PNG_MAGIC),
        "the avatar cache is not a PNG"
    );
    ensure!(
        !on(&state, "conflict")? && *at(&state, "conflictReasons")? == json!([]),
        "{state}"
    );
    let foamy = parse(&test.ipc("foamy.lock", "status", &[])?)?;
    ensure!(
        *at(&foamy, "secure")? == json!(false),
        "foamy.lock status target answers"
    );
    test.write_config(&[], json!({}))?;
    let state = test.wait_for(|s| on(s, "conflict"))?;
    ensure!(
        *at(&state, "conflictReasons")? == json!(["stock-lock-enabled"]),
        "{state}"
    );
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(!on(s, "conflict")?))?;
    registry(test)?;
    println!(
        "PASS: sandboxed avatar thumbnail, conflict flag from disabledPlugins, foamy.lock status target"
    );
    Ok(())
}

/// The omarchy-shell socket's IpcRegistry.
fn registry(test: &Test) -> R {
    let direct = test.test_json("registryDirect")?;
    ensure!(
        on(&direct, "direct.ran")? && on(&parse(text(&direct, "direct.output")?)?, "passwordPam")?,
        "{direct}"
    );
    ensure!(
        *at(&direct, "refused")? == json!({"ran": false}),
        "undeclared functions stay unreachable"
    );
    ensure!(*at(&test.status()?, "ipcRouteFirst")? == json!(true));
    // What a caller can reach, decided on purpose: only these functions,
    // over the shell socket's IpcRegistry and over qs ipc, and none of
    // them unlocks. No other target (a raw IpcHandler never enters
    // IpcRegistry, so only qs ipc shows one).
    let lock_functions = ["hidePreview", "isLocked", "lock", "preview", "status", "wake"];
    let foamy_functions = [
        "catalog",
        "deletePreset",
        "previewLook",
        "previewPreset",
        "renamePreset",
        "saveLook",
        "savePreset",
        "setCoverArt",
        "status",
    ];
    ensure!(
        *at(&direct, "lockFunctions")? == json!(lock_functions)
            && *at(&direct, "foamyFunctions")? == json!(foamy_functions),
        "IpcRegistry's functions: {direct}"
    );
    let shown = test.ipc_show()?;
    let listed = |target: &str| -> Vec<String> {
        let mut names = shown.get(target).cloned().unwrap_or_default();
        names.sort();
        names
    };
    let functions = |names: &[&str]| -> Vec<String> {
        names
            .iter()
            .map(|name| format!("function {name}"))
            .collect()
    };
    let targets: Vec<&String> = shown.keys().filter(|target| *target != "test").collect();
    ensure!(
        targets == ["foamy.lock", "lock"]
            && listed("lock") == functions(&lock_functions)
            && listed("foamy.lock") == functions(&foamy_functions),
        "qs ipc show: {shown:?}"
    );
    ensure!(
        test.test("registryShadow")? == "true",
        "fixture put the stand-in handler first"
    );
    // FoamyIpcPreference re-claims the route on its own (5 s timer), no call needed.
    let deadline = Instant::now() + Duration::from_secs(7);
    let mut route = test.test_json("registryRoute")?;
    while !on(&route, "first")? && Instant::now() < deadline {
        ms(250);
        route = test.test_json("registryRoute")?;
    }
    ensure!(
        on(&route, "first")?,
        "foamy-lock did not re-claim the lock route"
    );
    let routed = parse(text(&route, "status.output")?)?;
    let shared = at(&routed, "conflictReasons")?
        .as_array()
        .is_some_and(|reasons| reasons.contains(&json!("lock-target-shared")));
    ensure!(
        on(&routed, "conflict")? && shared && on(&routed, "ipcRouteFirst")?,
        "{route}"
    );
    ensure!(
        *at(&route, "isLocked")? == json!({"ran": true, "output": "false"}),
        "{route}"
    );
    ensure!(
        *at(&route, "lock")? == json!({"ran": true, "output": "ok"}),
        "lock must reach foamy-lock, not the second handler"
    );
    test.wait_for(|s| on(s, "secure"))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.test("registryCleanup")?;
    test.wait_for(|s| Ok(!on(s, "conflict")?))?;
    ensure!(*at(&test.status()?, "ipcFastPath")? == json!(true));
    println!(
        "PASS: IpcRegistry routes lock to foamy, keeps it ahead of a second lock handler and reports the conflict"
    );
    Ok(())
}

fn preview(test: &Test) -> R {
    ensure!(test.lock("preview")? == "ok" && test.test("previewState")? == "true");
    // A banner says it is a preview, in plain text; the view has no unlock
    // hint (it isn't a lock).
    let parts = parse(&test.test("previewParts")?)?;
    ensure!(
        on(&parts, "banner")?
            && text(&parts, "title")? == "Preview"
            && text(&parts, "hint")? == "Not locked. Any key or click closes the preview."
            && on(&parts, "plain")?
            && on(&parts, "drawn")?
            && on(&parts, "view")?
            && *at(&parts, "unlockHint")? == json!(false),
        "the preview's banner and view: {parts}"
    );
    // Any key closes it; for previewHoldMs after, the overlay's surface stays
    // up with its key item focused, so the next key is still the overlay's,
    // and the view and banner are gone.
    let closed = Instant::now();
    let keys = test.test_json("previewKeyTwice")?;
    let parts = at(&keys, "parts")?;
    ensure!(
        on(&keys, "first")? && on(&keys, "second")? && on(&keys, "closed")?,
        "a key closes it and the next is swallowed: {keys}"
    );
    ensure!(
        on(parts, "holding")? && !on(parts, "banner")? && !on(parts, "view")?,
        "holding the keyboard after closing: {parts}"
    );
    ensure!(test.test("previewState")? == "false");
    loop {
        let parts = parse(&test.test("previewParts")?)?;
        if !on(&parts, "holding")? {
            break;
        }
        ensure!(
            closed.elapsed() < Duration::from_secs(3),
            "the hold never ends"
        );
        ms(25);
    }
    let held = closed.elapsed();
    ensure!(held >= Duration::from_millis(450), "held only {held:?}");
    // Opening it again during a hold ends the hold.
    ensure!(test.lock("preview")? == "ok");
    ensure!(on(&test.test_json("hidePreviewParts")?, "holding")?);
    ensure!(test.lock("preview")? == "ok");
    let parts = parse(&test.test("previewParts")?)?;
    ensure!(
        on(&parts, "visible")? && !on(&parts, "holding")? && on(&parts, "banner")?,
        "reopened: {parts}"
    );
    println!(
        "PASS: the preview overlay has a Preview banner and no unlock hint, any key closes it and keys are swallowed for {held:?} after"
    );
    Ok(())
}

/// The look (preset, layout, background, glass) reloads live, is validated
/// apart from the settings, and previewPreset shows a preset without saving.
fn look(test: &Test) -> R {
    let state = test.status()?;
    ensure!(
        text(&state, "preset")? == "foamy" && text(&state, "lookError")?.is_empty(),
        "{state}"
    );
    test.write_config(
        STOCK_OFF,
        json!({"preset": "corner", "layout": {"media": {"hidden": true}}}),
    )?;
    test.wait_for(|s| Ok(text(s, "preset")? == "corner" && on(s, "look.elements.media.hidden")?))?;
    // A look mistake keeps the previous look and never touches the settings.
    test.write_config(
        STOCK_OFF,
        json!({"preset": "corner", "layout": {"password": {"hidden": true}}, "timeFormat": "12h"}),
    )?;
    let state = test.wait_for(|s| Ok(text(s, "lookError")?.contains("password")))?;
    ensure!(
        text(&state, "preset")? == "corner"
            && *at(&state, "settings.timeFormat")? == "12h"
            && text(&state, "configError")?.is_empty(),
        "{state}"
    );
    // A settings mistake keeps the settings and still applies the look.
    test.write_config(STOCK_OFF, json!({"preset": "zen", "timeFormat": "system"}))?;
    let state = test.wait_for(|s| Ok(text(s, "preset")? == "zen"))?;
    ensure!(
        text(&state, "configError")?.contains("timeFormat")
            && *at(&state, "settings.timeFormat")? == "12h"
            && text(&state, "lookError")?.is_empty(),
        "{state}"
    );
    // The preview overlay shows a preset without saving it.
    ensure!(test.ipc("foamy.lock", "previewPreset", &["editorial"])? == "ok");
    let state = test.status()?;
    ensure!(
        text(&state, "previewPreset")? == "editorial"
            && text(&state, "preset")? == "zen"
            && test.test("previewState")? == "true",
        "{state}"
    );
    ensure!(test.lock("hidePreview")? == "ok");
    ensure!(text(&test.status()?, "previewPreset")?.is_empty());
    // catalog: what an editor reads (Lock Studio, README "Editors use three
    // more calls"). The values come from Layout.js and are tested in
    // tests/layout.test.cjs and tests/shapes.test.cjs; here only the keys
    // and what Service itself puts together.
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(num(&catalog, "version")? == 7.0, "{}", catalog["version"]);
    let mut keys: Vec<&str> = catalog
        .as_object()
        .ok_or("the catalog is not an object")?
        .keys()
        .map(String::as_str)
        .collect();
    keys.sort_unstable();
    ensure!(
        keys == [
            "backgroundAnimations",
            "backgroundColors",
            "backgroundDecor",
            "backgroundDefaults",
            "backgroundMotions",
            "backgroundSources",
            "coverArt",
            "coverArtModes",
            "defaultPreset",
            "elementKeys",
            "elementKeysFor",
            "elementLimits",
            "elements",
            "glassTints",
            "look",
            "lookError",
            "passwordZones",
            "presets",
            "screens",
            "shapeKinds",
            "shapeLimits",
            "statusItems",
            "styles",
            "templates",
            "userPreset",
            "userPresetLimits",
            "userPresets",
            "userPresetsError",
            "userPresetsInvalid",
            "version",
            "weather",
            "zones",
        ],
        "the catalog's keys: {keys:?}"
    );
    // Every selectable preset, in order, with a thumbnail file that exists.
    let presets = at(&catalog, "presets")?
        .as_array()
        .ok_or("presets is not a list")?;
    let names: Vec<&str> = presets
        .iter()
        .map(|p| p["name"].as_str().unwrap_or("?"))
        .collect();
    ensure!(
        names == app::selectable_presets()?,
        "the catalog's presets: {names:?}"
    );
    for preset in presets {
        let name = preset["name"].as_str().unwrap_or("?");
        let thumbnail = preset["thumbnail"].as_str().unwrap_or("");
        ensure!(
            thumbnail.ends_with(&format!("/previews/presets/{name}.png"))
                && Path::new(thumbnail).is_file(),
            "{name}'s thumbnail is not a file: {thumbnail:?}"
        );
    }
    // Each element's own keys, for every element and only for it.
    let elements = at(&catalog, "elements")?
        .as_array()
        .ok_or("elements is not a list")?;
    let keys_for = at(&catalog, "elementKeysFor")?
        .as_object()
        .ok_or("elementKeysFor is not an object")?;
    let mut listed: Vec<&str> = keys_for.keys().map(String::as_str).collect();
    let mut named: Vec<&str> = elements.iter().filter_map(Value::as_str).collect();
    listed.sort_unstable();
    named.sort_unstable();
    ensure!(
        listed == named && named.len() == elements.len(),
        "elementKeysFor {listed:?}, elements {named:?}"
    );
    let has = |element: &str, key: &str| {
        keys_for[element]
            .as_array()
            .is_some_and(|keys| keys.iter().any(|k| k == key))
    };
    ensure!(
        has("password", "reveal")
            && has("password", "textAlign")
            && has("password", "shake")
            && !has("clock", "reveal")
            && !has("clock", "textAlign"),
        "elementKeysFor: {}",
        catalog["elementKeysFor"]
    );
    // No foamy.weather target yet (the weather scenario registers one).
    ensure!(
        *at(&catalog, "weather.target")? == json!(false),
        "{}",
        catalog["weather"]
    );
    ensure!(
        at(&catalog, "look")? == at(&test.status()?, "look")?,
        "the catalog passes the saved look on: {}",
        catalog["look"]
    );
    let custom =
        json!({"preset": "corner", "layout": {"media": {"zone": "bottom-center"}}}).to_string();
    ensure!(test.ipc("foamy.lock", "previewLook", &[&custom])? == "ok");
    ensure!(text(&test.status()?, "previewPreset")? == "corner");
    ensure!(test.lock("hidePreview")? == "ok");
    // Both functions answer with the look parser's own error (the parser's
    // rules are tested in tests/layout.test.cjs).
    let look = json!({"layout": {"password": {"scale": 2}}}).to_string();
    for function in ["previewLook", "saveLook"] {
        let reply = test.ipc("foamy.lock", function, &[&look])?;
        ensure!(
            reply.starts_with("invalid: layout.password.scale must be"),
            "{function} {look}: {reply}"
        );
    }
    // saveLook writes the look keys through Omarchy's updateEntryInline and
    // keeps every other key of the entry.
    test.write_config(
        STOCK_OFF,
        json!({"timeFormat": "12h", "background": {"dim": 0.5}, "layout": {"date": {"hidden": true}}}),
    )?;
    test.wait_for(|s| Ok(*at(s, "settings.timeFormat")? == "12h"))?;
    let save = json!({"preset": "editorial", "layout": {"clock": {"hidden": true}}}).to_string();
    ensure!(test.ipc("foamy.lock", "saveLook", &[&save])? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        text(&saved, "module")? == "foamy.lock"
            && *at(&saved, "entry.timeFormat")? == "12h"
            && text(&saved, "entry.preset")? == "editorial"
            && on(&saved, "entry.layout.clock.hidden")?
            && at(&saved, "entry.background").is_err()
            && at(&saved, "entry.id").is_err(),
        "{saved}"
    );
    ensure!(test.ipc("foamy.lock", "saveLook", &[&save])? == "unchanged");
    let extra = json!({"preset": "zen", "timeFormat": "24h"}).to_string();
    ensure!(
        test.ipc("foamy.lock", "saveLook", &[&extra])?
            .starts_with("invalid: unknown key")
    );
    ensure!(test.ipc("foamy.lock", "previewLook", &["{not json"])? == "invalid-json");
    // JSON arguments over 64 KiB are refused before they are parsed (valid
    // JSON padded with spaces, so only the size can refuse it); 64 KiB is
    // parsed (saveLook and savePreset then refuse what they read, so nothing
    // is written). Called in the process: `quickshell ipc` itself can't carry
    // them.
    let big = parse(&test.test("bigArguments")?)?;
    for function in ["previewLook", "saveLook", "savePreset"] {
        ensure!(
            text(&big, &format!("{function}.over"))? == "invalid: argument over 65536 bytes",
            "{function} over 64 KiB: {big}"
        );
    }
    ensure!(
        text(&big, "previewLook.at")? == "ok"
            && text(&big, "saveLook.at")? == "invalid: unknown key bogus"
            && text(&big, "savePreset.at")?.starts_with("invalid: name must be"),
        "64 KiB is parsed: {big}"
    );
    ensure!(test.lock("hidePreview")? == "ok");
    for name in ["field-only", "../editorial", ""] {
        ensure!(
            test.ipc("foamy.lock", "previewPreset", &[name])? == "unknown-preset",
            "previewPreset {name:?}"
        );
    }
    // Omarchy saves shell.json by rename (FileView atomicWrites): the watch
    // must follow the new file, more than once.
    for preset in ["editorial", "corner"] {
        let staged = test.path(".config/omarchy/shell.json.saving");
        let config = json!({"version": 1, "plugins": [{"id": "foamy.lock", "preset": preset}],
            "disabledPlugins": STOCK_OFF});
        write(&staged, config.to_string())?;
        std::fs::rename(&staged, &test.config).map_err(|e| format!("rename: {e}"))?;
        test.wait_for(|s| Ok(text(s, "preset")? == preset))?;
    }
    // A picture goes through the helper's sandbox; the view gets only the
    // prepared PNG, and a missing file leaves the theme colour.
    let picture = test.path("lake.png");
    write(
        &picture,
        crate::png::encode_rgb(64, 48, &vec![90; 64 * 48 * 3]),
    )?;
    test.write_config(
        STOCK_OFF,
        json!({"background": {"source": "picture", "path": picture.display().to_string(), "blur": 0.5}}),
    )?;
    let state = test.wait_for(|s| {
        Ok(!text(s, "picturePath")?.is_empty() || !text(s, "pictureError")?.is_empty())
    })?;
    let prepared = text(&state, "picturePath")?.to_string();
    ensure!(
        text(&state, "pictureError")?.is_empty()
            && prepared.contains("/omarchy/foamy.lock/background/"),
        "{state}"
    );
    let bytes = std::fs::read(&prepared).map_err(|e| format!("{prepared}: {e}"))?;
    ensure!(
        crate::png::size(&bytes).is_some_and(|(w, h)| w >= 16 && h >= 16),
        "the prepared background is a PNG"
    );
    test.write_config(
        STOCK_OFF,
        json!({"background": {"source": "picture", "path": test.path("missing.png").display().to_string()}}),
    )?;
    let state = test.wait_for(|s| Ok(text(s, "pictureError")? == "background-missing"))?;
    ensure!(text(&state, "picturePath")?.is_empty(), "{state}");
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| {
        Ok(text(s, "preset")? == "foamy"
            && text(s, "configError")?.is_empty()
            && text(s, "pictureError")?.is_empty())
    })?;
    println!(
        "PASS: look presets and overrides reload live, look and settings mistakes stay apart, previewPreset shows without saving, sandboxed picture background and missing picture"
    );
    Ok(())
}

/// A video background: the real helper's video-probe (in its sandbox)
/// gives the poster while unlocked; the clip is found only once it was
/// converted (as Lock Studio does, with the size the lock asked for), and a
/// broken file leaves the theme colour. Never a picture job for a video.
fn video(test: &Test) -> R {
    if !Path::new("/usr/bin/ffmpeg").is_file() || !Path::new("/usr/bin/ffprobe").is_file() {
        println!("SKIP: video backgrounds (no ffmpeg)");
        return Ok(());
    }
    let clip = test.path("loop.mp4");
    let made = Command::new("/usr/bin/ffmpeg")
        .args(["-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i"])
        .args([
            "testsrc2=size=96x54:rate=10:duration=1",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
        ])
        .arg(&clip)
        .status()
        .map_err(app::io("ffmpeg"))?;
    ensure!(made.success(), "ffmpeg made the test clip");
    let entry = |motion: &str, path: &Path| json!({"background": {"source": "picture", "path": path.display().to_string(), "motion": motion}});
    test.write_config(STOCK_OFF, entry("play", &clip))?;
    let state = test.wait_for(|s| {
        Ok(!text(s, "video.poster")?.is_empty() || !text(s, "video.error")?.is_empty())
    })?;
    let poster = text(&state, "video.poster")?.to_string();
    ensure!(
        text(&state, "video.error")?.is_empty()
            && poster.contains("/omarchy/foamy.lock/video/")
            && text(&state, "video.clip")?.is_empty()
            && text(&state, "picturePath")?.is_empty()
            && text(&state, "pictureError")?.is_empty(),
        "{state}"
    );
    let bytes = std::fs::read(&poster).map_err(|e| format!("{poster}: {e}"))?;
    let request = at(&state, "video.request")?.clone();
    let size = (
        num(&request, "width")? as u32,
        num(&request, "height")? as u32,
    );
    ensure!(
        crate::png::size(&bytes) == Some(size) || size.0 > 3840 || size.1 > 2160,
        "the poster is the screen's size: {request}"
    );
    // Converted as Lock Studio converts it, then probed again.
    let helper =
        app::plugin_root().join(format!("bin/{}/foamy-lock-helper", std::env::consts::ARCH));
    let mut convert = Command::new(&helper)
        .arg("video-convert")
        .env_clear()
        .env("HOME", &test.base)
        .env("PATH", "/usr/bin")
        .env("XDG_CACHE_HOME", test.path("cache"))
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .spawn()
        .map_err(app::io(helper.display()))?;
    {
        use std::io::Write;
        let mut stdin = convert.stdin.take().ok_or("no stdin")?;
        writeln!(stdin, "{request}").map_err(app::io("video-convert"))?;
    }
    let output = convert
        .wait_with_output()
        .map_err(app::io("video-convert"))?;
    let reply = String::from_utf8_lossy(&output.stdout)
        .lines()
        .last()
        .unwrap_or("")
        .to_string();
    let reply = parse(&reply)?;
    ensure!(on(&reply, "ok")?, "video-convert: {reply}");
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(text(s, "video.poster")?.is_empty()))?;
    test.write_config(STOCK_OFF, entry("play", &clip))?;
    let state = test.wait_for(|s| {
        Ok(!text(s, "video.clip")?.is_empty() || !text(s, "video.error")?.is_empty())
    })?;
    ensure!(
        text(&state, "video.clip")? == text(&reply, "clip")?
            && text(&state, "video.poster")? == poster,
        "{state}"
    );
    // Still: the same probe (its poster, and the clip the look won't
    // play), never a picture job for the video.
    test.write_config(STOCK_OFF, entry("still", &clip))?;
    let state = test.wait_for(|s| Ok(text(s, "look.background.motion").is_err()))?;
    ensure!(
        text(&state, "video.poster")? == poster
            && text(&state, "video.clip")? == text(&reply, "clip")?
            && *at(&state, "video.request")? == request
            && text(&state, "video.error")?.is_empty()
            && text(&state, "picturePath")?.is_empty()
            && text(&state, "pictureError")?.is_empty(),
        "a still video: {state}"
    );
    // A video Omarchy wallpaper: its still is the real helper's sandboxed
    // video-probe poster (the stand-in hands over to it), in the same cache.
    write(
        &test.poster,
        format!("#!/bin/sh\nexec '{}' \"$@\"\n", helper.display()),
    )?;
    fs::set_permissions(&test.poster, fs::Permissions::from_mode(0o755))
        .map_err(app::io(test.poster.display()))?;
    test.background(Some(&clip))?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| {
        let state = test.wallpaper()?;
        Ok(text(&state, "path")?.contains("/omarchy/foamy.lock/video/")
            && text(&state, "error")?.is_empty())
    })?;
    let still = text(&test.wallpaper()?, "path")?.to_string();
    let bytes = std::fs::read(&still).map_err(|e| format!("{still}: {e}"))?;
    ensure!(
        crate::png::size(&bytes).is_some(),
        "the wallpaper's still is a PNG: {still}"
    );
    test.background(None)?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| Ok(text(&test.wallpaper()?, "path")?.is_empty()))?;
    // A broken file: no poster, no clip, the theme colour.
    let broken = test.path("broken.mp4");
    write(&broken, b"\0\0\0\x20ftypisom\0\0\x02\0garbage, not a video")?;
    test.write_config(STOCK_OFF, entry("play", &broken))?;
    let state = test.wait_for(|s| Ok(text(s, "video.error")? == "decode-failed"))?;
    ensure!(
        text(&state, "video.poster")?.is_empty() && text(&state, "video.clip")?.is_empty(),
        "{state}"
    );
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(text(s, "video.error")?.is_empty() && at(s, "video.request")?.is_null()))?;
    println!(
        "PASS: a video background's poster and clip from the sandboxed video-probe while unlocked, the clip only once converted for the lock's size, a video Omarchy wallpaper's still from the same probe, a broken video keeps the theme colour"
    );
    Ok(())
}

/// User presets (`userPresets`): read item by item apart from the settings
/// and the look, listed in status and catalog, previewed as `user:<id>`,
/// and saved, renamed and deleted one at a time through Omarchy's
/// updateEntryInline (the fake records each write; it never writes the
/// file, so a second write in a row shows the first was taken as the entry).
fn user_presets(test: &Test) -> R {
    let mine = |id: &str, name: &str, preset: &str| json!({"id": id, "name": name, "look": {"preset": preset, "layout": {"media": {"hidden": true}}}});
    // A bad item is skipped and counted; the good one, the look and the
    // settings stay.
    test.write_config(
        STOCK_OFF,
        json!({"preset": "corner", "timeFormat": "12h", "userPreset": "a",
            "userPresets": [mine("a", "Mine", "zen"), {"id": "Bad Id", "name": "x", "look": {}}]}),
    )?;
    let state = test
        .wait_for(|s| Ok(text(s, "preset")? == "corner" && num(s, "userPresetsInvalid")? == 1.0))?;
    ensure!(
        *at(&state, "userPresets")? == json!([{"id": "a", "name": "Mine"}])
            && text(&state, "userPresetsError")?.starts_with("userPresets[1]: id must be")
            && text(&state, "userPreset")? == "a"
            && *at(&state, "settings.timeFormat")? == "12h"
            && text(&state, "lookError")?.is_empty(),
        "{state}"
    );
    // Bad presets list, look still applies; an unknown link is ignored.
    test.write_config(
        STOCK_OFF,
        json!({"preset": "zen", "timeFormat": "12h", "userPreset": "gone", "userPresets": "nope"}),
    )?;
    let state = test.wait_for(|s| Ok(text(s, "preset")? == "zen"))?;
    ensure!(
        *at(&state, "userPresets")? == json!([])
            && num(&state, "userPresetsInvalid")? == 1.0
            && text(&state, "userPreset")?.is_empty()
            && text(&state, "lookError")?.is_empty()
            && text(&state, "configError")?.is_empty(),
        "{state}"
    );
    test.write_config(
        STOCK_OFF,
        json!({"timeFormat": "12h", "userPresets": [mine("a", "Mine", "editorial")]}),
    )?;
    test.wait_for(|s| {
        Ok(at(s, "userPresets")?
            .as_array()
            .is_some_and(|p| p.len() == 1))
    })?;
    // The catalog lists them with their look and their preset's thumbnail.
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        at(&catalog, "userPresets")?[0]["id"] == "a"
            && at(&catalog, "userPresets")?[0]["look"]["preset"] == "editorial"
            && at(&catalog, "userPresets")?[0]["entry"]["layout"]["media"]["hidden"] == true
            && at(&catalog, "userPresets")?[0]["thumbnail"]
                .as_str()
                .is_some_and(|t| t.ends_with("/previews/presets/editorial.png"))
            && num(&catalog, "userPresetLimits.count")? == 50.0
            && num(&catalog, "userPresetLimits.bytes")? == 262144.0
            && num(&catalog, "userPresetsInvalid")? == 0.0,
        "{catalog}"
    );
    // previewPreset user:<id> shows it; nothing is saved.
    ensure!(test.ipc("foamy.lock", "previewPreset", &["user:a"])? == "ok");
    ensure!(text(&test.status()?, "previewPreset")? == "editorial");
    ensure!(test.lock("hidePreview")? == "ok");
    for name in ["user:nope", "user:", "user:A"] {
        ensure!(
            test.ipc("foamy.lock", "previewPreset", &[name])? == "unknown-preset",
            "{name}"
        );
    }
    // savePreset: a new id goes first, the rest of the entry is kept; a
    // retry is the same save.
    let id = "constructor";
    let item = mine(id, "Ålesund ✓", "corner");
    let save = item.to_string();
    ensure!(test.ipc("foamy.lock", "savePreset", &[&save])? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        text(&saved, "module")? == "foamy.lock"
            && *at(&saved, "entry.timeFormat")? == "12h"
            && at(&saved, "entry.userPresets")?
                .as_array()
                .is_some_and(|p| p.len() == 2
                    && p[0]["id"] == id
                    && p[0]["name"] == "Ålesund ✓"
                    && p[1]["id"] == "a")
            && at(&saved, "entry.id").is_err(),
        "{saved}"
    );
    ensure!(test.ipc("foamy.lock", "savePreset", &[&save])? == "unchanged");
    // The catalog shows the saved preset before any file watch reports the write.
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        at(&catalog, "userPresets")?
            .as_array()
            .is_some_and(|p| p.len() == 2
                && p[0]["id"] == id
                && p[0]["name"] == "Ålesund ✓"
                && p[0]["entry"] == item["look"]
                && p[1]["id"] == "a")
            && num(&catalog, "userPresetsInvalid")? == 0.0,
        "saved preset missing or invalid in the catalog: {catalog}"
    );
    ensure!(test.ipc("foamy.lock", "renamePreset", &[id, "Bee"])? == "ok");
    ensure!(test.ipc("foamy.lock", "previewPreset", &[&format!("user:{id}")])? == "ok");
    ensure!(test.lock("hidePreview")? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        at(&saved, "entry.userPresets")?
            .as_array()
            .is_some_and(|p| p.len() == 2
                && p[0]["name"] == "Bee"
                && p[0]["look"]["preset"] == "corner"
                && p[1]["id"] == "a")
            && *at(&saved, "entry.timeFormat")? == "12h",
        "two quick operations both stay: {saved}"
    );
    ensure!(test.ipc("foamy.lock", "renamePreset", &[id, "Bee"])? == "unchanged");
    ensure!(test.ipc("foamy.lock", "renamePreset", &["zz", "Bee"])? == "unknown-preset");
    // A new name never starts with "-" (a caller's command line would read
    // it as an option); called in the process, as `quickshell ipc` would.
    let dashed = test.test("dashedRename")?;
    ensure!(
        dashed == "invalid: name must not start with -",
        "renamePreset a --help: {dashed}"
    );
    // saveLook links the look to it (a fifth key), and a look saved
    // without the key drops the link; the presets stay either way.
    let linked =
        json!({"preset": "corner", "layout": {"media": {"hidden": true}}, "userPreset": id})
            .to_string();
    ensure!(test.ipc("foamy.lock", "saveLook", &[&linked])? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        text(&saved, "entry.userPreset")? == id
            && text(&saved, "entry.preset")? == "corner"
            && at(&saved, "entry.userPresets")?
                .as_array()
                .is_some_and(|p| p.len() == 2),
        "{saved}"
    );
    ensure!(text(&test.status()?, "userPreset")? == id);
    let unlinked = json!({"preset": "corner", "layout": {"media": {"hidden": true}}}).to_string();
    ensure!(test.ipc("foamy.lock", "saveLook", &[&unlinked])? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        at(&saved, "entry.userPreset").is_err()
            && at(&saved, "entry.userPresets")?
                .as_array()
                .is_some_and(|p| p.len() == 2),
        "{saved}"
    );
    ensure!(test.ipc("foamy.lock", "saveLook", &[&linked])? == "ok");
    // deletePreset: gone with its link, the look kept; a retry is unchanged.
    ensure!(test.ipc("foamy.lock", "deletePreset", &[id])? == "ok");
    let saved = parse(&test.test("savedEntry")?)?;
    ensure!(
        at(&saved, "entry.userPreset").is_err()
            && text(&saved, "entry.preset")? == "corner"
            && at(&saved, "entry.userPresets")?
                .as_array()
                .is_some_and(|p| p.len() == 1 && p[0]["id"] == "a"),
        "{saved}"
    );
    ensure!(test.ipc("foamy.lock", "deletePreset", &[id])? == "unchanged");
    // Strict parsing: each function's own check (the item rules are tested
    // in tests/user-presets.test.cjs).
    for (function, args, reply) in [
        ("savePreset", vec!["{nope"], "invalid-json"),
        (
            "savePreset",
            vec![r#"{"id":"Bad","name":"x","look":{}}"#],
            "invalid: id must be",
        ),
        ("renamePreset", vec!["a", ""], "invalid: name must be"),
        ("deletePreset", vec!["../a"], "invalid: id must be"),
        (
            "saveLook",
            vec![r#"{"userPreset":"Not An Id"}"#],
            "invalid: userPreset must be",
        ),
    ] {
        let answer = test.ipc("foamy.lock", function, &args)?;
        ensure!(answer.starts_with(reply), "{function} {args:?}: {answer}");
    }
    // A full list (50 presets) refuses a new one; the other caps are tested
    // in tests/user-presets.test.cjs.
    let fifty: Vec<Value> = (0..50)
        .map(|i| mine(&format!("p{i}"), "Many", "zen"))
        .collect();
    test.write_config(STOCK_OFF, json!({"userPresets": fifty}))?;
    test.wait_for(|s| {
        Ok(at(s, "userPresets")?
            .as_array()
            .is_some_and(|p| p.len() == 50))
    })?;
    ensure!(
        test.ipc(
            "foamy.lock",
            "savePreset",
            &[&mine("new", "New", "zen").to_string()]
        )? == "full"
    );
    // A shell.json Omarchy can't read is never written (persistShellConfig
    // skips it): write-failed, not ok.
    write(&test.config, "{ \"version\": 1, \"plugins\": [")?;
    test.wait_for(|s| Ok(!text(s, "configError")?.is_empty()))?;
    for (function, arg) in [
        ("savePreset", mine("w", "W", "zen").to_string()),
        ("saveLook", json!({"preset": "zen"}).to_string()),
        ("deletePreset", "a".to_string()),
    ] {
        let answer = test.ipc("foamy.lock", function, &[&arg])?;
        ensure!(answer == "write-failed", "{function}: {answer}");
    }
    // No entry to merge into.
    write(
        &test.config,
        json!({"version": 1, "plugins": [], "disabledPlugins": STOCK_OFF}).to_string(),
    )?;
    test.wait_for(|s| Ok(text(s, "configError")?.contains("exactly one")))?;
    ensure!(
        test.ipc(
            "foamy.lock",
            "savePreset",
            &[&mine("w", "W", "zen").to_string()]
        )? == "no-entry"
    );
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| {
        Ok(text(s, "preset")? == "foamy"
            && text(s, "configError")?.is_empty()
            && num(s, "userPresetsInvalid")? == 0.0)
    })?;
    println!(
        "PASS: user presets read item by item (a bad list never touches the look or settings), listed, previewed as user:<id>, saved, renamed and deleted one at a time with the caps, the link as saveLook's fifth key, two quick writes kept, write-failed and no-entry"
    );
    Ok(())
}

/// Lock Studio's cover art choice: `setCoverArt` writes one of three fixed
/// pairs of showArtwork and artworkHosts (Spotify's host exactly) through
/// updateEntryInline (the fake records each write), keeps every other key,
/// takes no other argument, keeps the entry it wrote as the one a second
/// write merges into, and refuses while locked.
fn cover_art(test: &Test) -> R {
    let saved = |test: &Test| -> R<Value> {
        let saved = parse(&test.test("savedEntry")?)?;
        ensure!(text(&saved, "module")? == "foamy.lock", "{saved}");
        Ok(saved["entry"].clone())
    };
    test.write_config(
        STOCK_OFF,
        json!({"preset": "zen", "timeFormat": "12h", "artworkFileRoots": ["/tmp/covers"]}),
    )?;
    test.wait_for(|s| Ok(text(s, "preset")? == "zen"))?;
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        text(&catalog, "coverArt")? == "player"
            && *at(&catalog, "coverArtModes")? == json!(["off", "player", "spotify"]),
        "{catalog}"
    );
    ensure!(test.ipc("foamy.lock", "setCoverArt", &["spotify"])? == "ok");
    let written = saved(test)?;
    ensure!(
        written["showArtwork"] == json!(true)
            && written["artworkHosts"] == json!(["i.scdn.co"])
            && written["artworkFileRoots"] == json!(["/tmp/covers"])
            && written["timeFormat"] == "12h"
            && written["preset"] == "zen"
            && written.get("id").is_none(),
        "{written}"
    );
    ensure!(test.ipc("foamy.lock", "setCoverArt", &["spotify"])? == "unchanged");
    // A look saved at once merges over the entry just written (before the
    // file watch would report it).
    ensure!(test.ipc("foamy.lock", "saveLook", &[r#"{"preset":"corner"}"#])? == "ok");
    let written = saved(test)?;
    ensure!(
        written["artworkHosts"] == json!(["i.scdn.co"]) && written["preset"] == "corner",
        "{written}"
    );
    for (mode, show) in [("off", false), ("player", true)] {
        ensure!(
            test.ipc("foamy.lock", "setCoverArt", &[mode])? == "ok",
            "{mode}"
        );
        let written = saved(test)?;
        ensure!(
            written["showArtwork"] == json!(show)
                && written["artworkHosts"] == json!([])
                && written["artworkFileRoots"] == json!(["/tmp/covers"])
                && written["preset"] == "corner",
            "{mode}: {written}"
        );
    }
    // Only the three names: never a host or a list (the other names are
    // tested in tests/model.test.cjs).
    for bad in ["i.scdn.co", "[\"i.scdn.co\"]"] {
        let answer = test.ipc("foamy.lock", "setCoverArt", &[bad])?;
        ensure!(
            answer == "invalid: mode must be one of off, player, spotify",
            "{bad:?}: {answer}"
        );
    }
    ensure!(saved(test)?["artworkHosts"] == json!([]));
    // The catalog reads the mode back from the settings: hand-set hosts
    // are custom (Lock Studio shows a fourth choice for them).
    let hosts = json!(["images.example.com", "i.scdn.co"]);
    test.write_config(STOCK_OFF, json!({"artworkHosts": hosts}))?;
    test.wait_for(|s| Ok(*at(s, "settings.artworkHosts")? == hosts))?;
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        text(&catalog, "coverArt")? == "custom",
        "{}",
        catalog["coverArt"]
    );
    // Refused while locked (the harness's stand-in session lock).
    let before = saved(test)?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "locked"))?;
    ensure!(test.ipc("foamy.lock", "setCoverArt", &["spotify"])? == "locked");
    // Every other write and preview refuses too, each with its own check.
    let item = json!({"id": "w", "name": "W", "look": {"preset": "zen"}}).to_string();
    for (function, args) in [
        ("saveLook", vec![r#"{"preset":"zen"}"#]),
        ("savePreset", vec![item.as_str()]),
        ("renamePreset", vec!["a", "W"]),
        ("deletePreset", vec!["a"]),
        ("previewLook", vec![r#"{"preset":"zen"}"#]),
        ("previewPreset", vec!["zen"]),
    ] {
        let answer = test.ipc("foamy.lock", function, &args)?;
        ensure!(answer == "locked", "{function} while locked: {answer}");
    }
    ensure!(
        test.test("previewState")? == "false",
        "no preview over the lock"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(saved(test)? == before, "written while locked");
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| {
        Ok(text(s, "preset")? == "foamy" && *at(s, "settings.artworkHosts")? == json!([]))
    })?;
    println!(
        "PASS: setCoverArt writes off, player and spotify (i.scdn.co only) keeping every other key, merges with a write right after, refuses any other argument and while locked; the catalog names the mode, custom for hand-set hosts"
    );
    Ok(())
}

/// Poll the test's weather state until `predicate` holds, for up to 5 s.
#[track_caller]
fn wait_weather(test: &Test, mut predicate: impl FnMut(&Value) -> R<bool>) -> R<Value> {
    let caller = Location::caller().line();
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut last = String::new();
    while Instant::now() < deadline {
        match test.test_json("weather") {
            Ok(state) => match predicate(&state) {
                Ok(true) => return Ok(state),
                Ok(false) => last = state.to_string(),
                Err(error) => last = error,
            },
            Err(error) => last = error,
        }
        ms(50);
    }
    Err(format!(
        "runtime.rs:{caller}: Timed out waiting for the weather; last: {last}"
    ))
}

/// The weather element's data: fetched from Foamy Weather's `current()`
/// only while a shown look has the weather, checked, and hidden when the
/// target is missing, pending, stale, invalid or not ok. A fake
/// foamy.weather target in IpcRegistry stands in; omarchy-shell is a
/// stand-in that records calls.
fn weather(test: &Test) -> R {
    let shell_calls = test.path("omarchy-shell-calls");
    let shown = json!({"layout": {"weather": {"hidden": false, "details": "full"}}}).to_string();
    let reply = |value: Value| value.to_string();
    let good = json!({"ok": true, "temperature": 6, "unit": "C", "code": "lightrain_day",
        "condition": "Light rain", "high": 10, "low": 2, "location": "Bergen", "updatedAt": "__UPDATED__"});
    let peer = |reply: &str, age: i64, current: bool| -> R {
        let age = age.to_string();
        let current = current.to_string();
        test.ipc("test", "weatherPeer", &[reply, &age, &current])
            .map(drop)
    };
    let preview = |look: &str| -> R {
        ensure!(test.ipc("foamy.lock", "previewLook", &[look])? == "ok");
        Ok(())
    };
    let hide = || -> R {
        ensure!(test.lock("hidePreview")? == "ok");
        Ok(())
    };
    // No foamy.weather target: nothing is called, nothing shows.
    peer("none", 0, true)?;
    preview(&shown)?;
    let state = wait_weather(test, |w| Ok(text(w, "state")? == "absent"))?;
    ensure!(
        num(&state, "polls")? == 0.0 && at(&state, "shown")?.is_null(),
        "{state}"
    );
    hide()?;
    ensure!(
        !shell_calls.exists(),
        "an absent Foamy Weather starts no process"
    );
    // A look without the weather never asks.
    peer(&reply(good.clone()), 60, true)?;
    ensure!(test.ipc("foamy.lock", "previewPreset", &["corner"])? == "ok");
    ms(400);
    let state = test.test_json("weather")?;
    ensure!(
        num(&state, "calls")? == 0.0 && !on(&state, "wanted")?,
        "{state}"
    );
    hide()?;
    // Opening the preview asks at once; the report is checked and shown.
    preview(&shown)?;
    let state = wait_weather(test, |w| Ok(text(w, "state")? == "ok"))?;
    ensure!(
        num(&state, "shown.temperature")? == 6.0
            && text(&state, "shown.unit")? == "C"
            && text(&state, "shown.code")? == "lightrain_day"
            && text(&state, "shown.group")? == "rain"
            && text(&state, "shown.condition")? == "Light rain"
            && num(&state, "shown.high")? == 10.0
            && text(&state, "shown.location")? == "Bergen",
        "{state}"
    );
    let status = test.status()?;
    ensure!(
        text(&status, "weather.state")? == "ok"
            && on(&status, "weather.shown")?
            && !status.to_string().contains("Bergen"),
        "status never names the place: {status}"
    );
    // Lock Studio reads from the catalog whether Foamy Weather answers.
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        *at(&catalog, "weather")? == json!({"target": true, "state": "ok"}),
        "the catalog's weather with a foamy.weather target: {}",
        catalog["weather"]
    );
    // And again every poll interval while it shows.
    let polls = num(&state, "polls")?;
    wait_weather(test, |w| Ok(num(w, "polls")? > polls))?;
    hide()?;
    // Hidden again, it stops asking.
    let calls = num(&test.test_json("weather")?, "calls")?;
    ms(3000);
    ensure!(
        num(&test.test_json("weather")?, "calls")? == calls,
        "no polls without a shown weather"
    );
    // A cold service: "pending", asked again three times, then left until
    // the next poll; the old report stays meanwhile.
    peer(&reply(json!({"ok": false, "reason": "pending"})), 0, true)?;
    preview(&shown)?;
    let state = wait_weather(test, |w| {
        Ok(text(w, "state")? == "pending" && num(w, "pendingLeft")? == 0.0 && !on(w, "retrying")?)
    })?;
    ensure!(
        num(&state, "calls")? == 4.0 && num(&state, "shown.temperature")? == 6.0,
        "one call and three retries: {state}"
    );
    hide()?;
    // A pending service that becomes ready within the retries shows at once.
    peer(&reply(json!({"ok": false, "reason": "pending"})), 0, true)?;
    preview(&shown)?;
    wait_weather(test, |w| Ok(num(w, "calls")? >= 1.0))?;
    peer(&reply(good.clone()), 120, true)?;
    let state = wait_weather(test, |w| Ok(text(w, "state")? == "ok"))?;
    ensure!(num(&state, "shown.temperature")? == 6.0, "{state}");
    hide()?;
    // Too old (over three hours), not ok, or invalid (here too long to
    // read): hidden. Each field's checks are tested in tests/model.test.cjs.
    for (reply, age, expected) in [
        (good.to_string(), 3 * 3600 + 60, "stale"),
        (
            json!({"ok": false, "reason": "offline"}).to_string(),
            0,
            "unavailable",
        ),
        ("x".repeat(5000), 0, "invalid"),
    ] {
        // Shown first, so each case has something to hide.
        peer(&good.to_string(), 60, true)?;
        preview(&shown)?;
        wait_weather(test, |w| Ok(text(w, "state")? == "ok"))?;
        hide()?;
        peer(&reply, age, true)?;
        preview(&shown)?;
        let state = wait_weather(test, |w| Ok(text(w, "state")? == expected))?;
        ensure!(
            at(&state, "shown")?.is_null() && at(&state, "report")?.is_null(),
            "{expected}: {state}"
        );
        hide()?;
    }
    // An older Foamy Weather without current(): IpcRegistry can't run it,
    // FoamyPeerIpc asks omarchy-shell (the stand-in), and nothing shows.
    peer("", 0, false)?;
    preview(&shown)?;
    let state = wait_weather(test, |w| Ok(text(w, "state")? == "unavailable"))?;
    ensure!(at(&state, "shown")?.is_null(), "{state}");
    hide()?;
    ensure!(
        read(&shell_calls)?
            .lines()
            .all(|line| line == "foamy.weather current"),
        "only the weather call reaches omarchy-shell"
    );
    // The lock asks when it opens, and not while the display is blanked.
    peer(&good.to_string(), 60, true)?;
    test.write_config(STOCK_OFF, json!({"layout": {"weather": {"hidden": false}}}))?;
    test.wait_for(|s| Ok(!on(s, "look.elements.weather.hidden")?))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let state = wait_weather(test, |w| Ok(text(w, "state")? == "ok" && on(w, "wanted")?))?;
    ensure!(num(&state, "calls")? >= 1.0, "{state}");
    test.test("blank")?;
    let state = wait_weather(test, |w| Ok(!on(w, "wanted")?))?;
    let calls = num(&state, "calls")?;
    ms(3000);
    ensure!(
        num(&test.test_json("weather")?, "calls")? == calls,
        "no polls while the display is blanked"
    );
    test.test("wake")?;
    wait_weather(test, |w| on(w, "wanted"))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    peer("none", 0, true)?;
    let catalog = parse(&test.ipc("foamy.lock", "catalog", &[])?)?;
    ensure!(
        *at(&catalog, "weather.target")? == json!(false),
        "the catalog's weather once the target is gone: {}",
        catalog["weather"]
    );
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| on(s, "look.elements.weather.hidden"))?;
    println!(
        "PASS: weather from a foamy.weather peer only for a shown weather (absent target, preview, lock, polls, blanking), pending retries, stale, not ok, invalid and older peers hidden"
    );
    Ok(())
}

fn wallpaper(test: &Test) -> R {
    let path_is = |expected: &Path| {
        let expected = expected.display().to_string();
        move |_: &Value| Ok(*at(&test.wallpaper()?, "path")? == expected)
    };
    let source_is = |expected: &Path| {
        let expected = expected.display().to_string();
        move |_: &Value| Ok(*at(&test.wallpaper()?, "source")? == expected)
    };
    let error_is =
        |expected: &'static str| move |s: &Value| Ok(*at(s, "wallpaperError")? == expected);
    let path = || -> R<Value> { Ok(at(&test.wallpaper()?, "path")?.clone()) };
    let version = || num(&test.wallpaper()?, "version");

    let image = test.path("static # wallpaper.svg");
    write(
        &image,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"/>"#,
    )?;
    test.background(Some(&image))?;
    test.refresh_wallpaper()?;
    test.wait_for(path_is(&image))?;
    let before = version()?;
    write(&image, read(&image)?.replace("16", "32"))?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| Ok(version()? > before))?;
    // Unchanged: the probe runs and ends, and the image is not reloaded.
    let before = version()?;
    ensure!(
        on(&test.refresh_wallpaper_state()?, "probing")?,
        "a refresh probes the wallpaper"
    );
    test.wait_for(|_| {
        let state = test.wallpaper()?;
        Ok(!on(&state, "probing")? && !on(&state, "probeQueued")?)
    })?;
    ensure!(
        version()? == before,
        "unchanged wallpaper should reuse cache"
    );
    // A video wallpaper's still: the helper's video-probe poster (here a
    // stand-in that logs its request), never Omarchy's poster.sh.
    let cache = test.path("cache/omarchy/foamy.lock/video");
    let poster_a = cache.join(format!("{}.png", "a".repeat(64)));
    let poster_b = cache.join(format!("{}.png", "b".repeat(64)));
    let probe = |body: &str| -> R {
        write(
            &test.poster,
            format!(
                "#!/bin/sh\nread -r request\nprintf '%s %s\\n' \"$1\" \"$request\" >> \"$HOME/probe-requests\"\ncache=\"$XDG_CACHE_HOME/omarchy/foamy.lock/video\"\nmkdir -p \"$cache\"\n{body}\n"
            ),
        )?;
        fs::set_permissions(&test.poster, fs::Permissions::from_mode(0o755))
            .map_err(app::io(test.poster.display()))
    };
    let answer = |name: &str| {
        format!(
            "cp \"$HOME/static # wallpaper.svg\" \"$cache/{name}.png\"\nprintf '{{\"ok\":true,\"poster\":\"%s\"}}\\n' \"$cache/{name}.png\""
        )
    };
    if test.poster.exists() {
        unlink(&test.poster)?;
    }
    let video = test.path("movie.MP4");
    write(&video, "")?;
    test.background(Some(&video))?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-unavailable"))?;
    ensure!(
        path()? == "",
        "without the helper a video must never reach Image"
    );
    // A probe that can't start (no exited(), only `running` going false) is
    // a failure too, and the next refresh probes again.
    test.test_args("posterUnstartable", &["true"])?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-failed"))?;
    ensure!(path()? == "" && !on(&test.test_json("posterState")?, "running")?);
    test.test_args("posterUnstartable", &["false"])?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-unavailable"))?;
    probe("exit 1")?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-failed"))?;
    ensure!(path()? == "");
    // A reply that isn't ok, or a poster outside the lock's video cache, is
    // no poster either.
    probe("echo '{\"ok\":false,\"error\":\"decode-failed\"}'")?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-failed"))?;
    probe("printf '{\"ok\":true,\"poster\":\"%s\"}\\n' \"$HOME/static # wallpaper.svg\"")?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("video-poster-failed"))?;
    ensure!(path()? == "");
    probe(&format!("sleep 0.2\n{}", answer(&"a".repeat(64))))?;
    test.refresh_wallpaper()?;
    let shown = path_is(&poster_a);
    test.wait_for(|s| Ok(shown(s)? && !on(s, "wallpaperError")?))?;
    // The request: video-probe for the wallpaper at the screen's size.
    let requests = read(&test.path("probe-requests"))?;
    let last = requests.lines().last().unwrap_or("");
    let request = parse(
        last.strip_prefix("video-probe ")
            .ok_or(format!("not video-probe: {last}"))?,
    )?;
    ensure!(
        text(&request, "path")? == video.display().to_string()
            && num(&request, "width")? >= 16.0
            && num(&request, "height")? >= 16.0,
        "the probe's request: {request}"
    );
    // A stale video result must launch extraction for the newest video as well.
    let second_video = test.path("second.mp4");
    write(&second_video, "")?;
    let second_poster = poster_b.clone();
    let marker = test.path("poster-started");
    probe(&format!(
        ": > \"$HOME/poster-started\"\nsleep 0.3\ncase \"$request\" in *second.mp4*) {};; *) {};; esac",
        answer(&"b".repeat(64)),
        answer(&"a".repeat(64))
    ))?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| Ok(marker.exists()))?;
    test.background(Some(&second_video))?;
    test.refresh_wallpaper()?;
    test.wait_for(source_is(&second_video))?;
    test.wait_for(path_is(&second_poster))?;
    // Change the selection to a picture while extraction is still running;
    // the stale job then fails. A picture shows no poster, so only the
    // error can show a stale result that was not rejected.
    unlink(&marker)?;
    probe(": > \"$HOME/poster-started\"\nsleep 0.3\nexit 1")?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| Ok(marker.exists()))?;
    test.background(Some(&image))?;
    test.refresh_wallpaper()?;
    test.wait_for(source_is(&image))?;
    test.wait_for(|_| Ok(!on(&test.test_json("posterState")?, "running")?))?;
    let state = test.wallpaper()?;
    ensure!(
        text(&state, "error")?.is_empty()
            && text(&state, "path")? == image.display().to_string(),
        "the stale job's failure reached the picture: {state}"
    );
    test.background(None)?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("wallpaper-unavailable"))?;
    ensure!(path()? == "");
    // The helper's probe: a relative link chain, a retargeted link, a touch,
    // a dangling link and a directory, as Omarchy's theme switch leaves them.
    let other_dir = test.path("themes/other");
    fs::create_dir_all(&other_dir).map_err(app::io(other_dir.display()))?;
    let other = other_dir.join("other.svg");
    write(&other, read(&image)?)?;
    let theme = test
        .background
        .parent()
        .ok_or("background has no parent")?
        .join("theme");
    link("../../../../themes/other", &theme)?;
    test.background(Some(Path::new("theme/other.svg")))?;
    test.refresh_wallpaper()?;
    let shown = path_is(&other);
    test.wait_for(|s| Ok(shown(s)? && !on(s, "wallpaperError")?))?;
    let before = version()?;
    let touched = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000_000);
    fs::File::options()
        .write(true)
        .open(&other)
        .and_then(|file| {
            file.set_times(
                fs::FileTimes::new()
                    .set_accessed(touched)
                    .set_modified(touched),
            )
        })
        .map_err(app::io(other.display()))?;
    test.refresh_wallpaper()?;
    test.wait_for(|_| Ok(version()? > before))?;
    ensure!(
        path()? == other.display().to_string(),
        "a touch keeps the path and reloads the image"
    );
    let before = version()?;
    test.background(Some(&image))?;
    test.refresh_wallpaper()?;
    test.wait_for(path_is(&image))?;
    ensure!(version()? > before, "a retargeted link reloads the image");
    for target in [test.path("gone.svg"), other_dir] {
        test.background(Some(&target))?;
        test.refresh_wallpaper()?;
        test.wait_for(error_is("wallpaper-unavailable"))?;
        ensure!(path()? == "", "{}", target.display());
    }
    // No helper binary for this CPU: helper-unavailable, and no retry loop.
    let bin = test.app.join("bin");
    unlink(&bin)?;
    fs::create_dir(&bin).map_err(app::io(bin.display()))?;
    test.background(Some(&image))?;
    test.refresh_wallpaper()?;
    test.wait_for(error_is("helper-unavailable"))?;
    ensure!(path()? == "");
    fs::remove_dir(&bin).map_err(app::io(bin.display()))?;
    link(app::plugin_root().join("bin"), &bin)?;
    // A started probe would show in the refresh's own reply.
    let state = test.refresh_wallpaper_state()?;
    ensure!(
        !on(&state, "probing")?
            && *at(&state, "source")? == ""
            && *at(&state, "error")? == "helper-unavailable",
        "an unavailable helper is not started again: {state}"
    );
    ensure!(
        !on(&test.status()?, "locked")?,
        "wallpaper failures must not change lock state"
    );
    ensure!(
        !test.path("poster-sh-ran").exists(),
        "Omarchy's poster.sh (unsandboxed) must never run"
    );
    println!(
        "PASS: static wallpaper invalidation/cache reuse, a video wallpaper's still from the helper's video-probe (success, failure, a bad reply, missing helper, stale result rejection), never Omarchy's poster.sh"
    );
    println!(
        "PASS: helper wallpaper probe follows relative and retargeted links, touches; dangling link, directory and missing helper keep the themed background"
    );
    Ok(())
}

fn settings_and_password(test: &Test) -> R {
    let calls = test.path("calls");
    let failures = || test.test("failures");
    // Simulate a stale QML property binding during a pre-suspend IPC call.
    test.ipc("test", "staleLock", &["true"])?;
    ensure!(test.lock("isLocked")? == "false");
    // A preview just closed by a key holds the keyboard; a real lock ends
    // the hold at once.
    ensure!(test.lock("preview")? == "ok");
    let keys = test.test_json("previewKeyTwice")?;
    ensure!(
        on(&keys, "first")? && on(at(&keys, "parts")?, "holding")?,
        "{keys}"
    );
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| Ok(on(s, "requested")? && on(s, "secure")?))?;
    ensure!(
        test.test("previewState")? == "false",
        "a real lock hides the preview overlay"
    );
    ensure!(
        !on(&parse(&test.test("previewParts")?)?, "holding")?,
        "a real lock ends the preview's keyboard hold"
    );
    // Like previewLook and previewPreset, preview refuses over a real lock.
    ensure!(test.lock("preview")? == "locked" && test.test("previewState")? == "false");
    test.ipc("test", "staleLock", &["false"])?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    if calls.symlink_metadata().is_ok() {
        unlink(&calls)?;
    }
    test.write_config(
        STOCK_OFF,
        json!({"timeFormat": "12h", "showUserInfo": false, "showMedia": false, "blankAfterSec": null}),
    )?;
    test.wait_for(|s| {
        Ok(*at(s, "settings.timeFormat")? == "12h" && at(s, "settings.blankAfterSec")?.is_null())
    })?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    // The idle countdown is the only way to a blank; null leaves it off
    // (not at the 30 s default).
    let display = test.test_json("displayCommands")?;
    ensure!(
        !on(&display, "blankArmed")? && !calls.exists(),
        "null blank timeout should not blank the display: {display}"
    );
    write(&test.config, "{invalid")?;
    let state = test.wait_for(|s| on(s, "configError"))?;
    ensure!(
        on(&state, "secure")? && *at(&state, "settings.timeFormat")? == "12h",
        "{state}"
    );
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 0}))?;
    test.wait_for(|s| Ok(text(s, "configError")?.contains("blankAfterSec")))?;
    test.ipc("test", "doubleReport", &["true"])?;
    test.submit("incorrect")?;
    test.wait_for(|s| Ok(!on(s, "authenticating")? && on(s, "secure")?))?;
    let deadline = Instant::now() + Duration::from_secs(3);
    while failures()? != "1" && Instant::now() < deadline {
        ms(50);
    }
    ms(200);
    ensure!(
        failures()? == "1",
        "onError plus onCompleted must count one failure"
    );
    ensure!(
        test.test("rejections")? == "0",
        "a PAM error shook the field"
    );
    test.ipc("test", "doubleReport", &["false"])?;
    ensure!(on(&test.status()?, "secure")?);
    // A picture the sandbox refuses never reaches Qt: the initial is shown.
    write(&test.path(".face"), "not an image")?;
    test.submit("incorrect")?;
    test.wait_for(|_| Ok(failures()? == "2"))?;
    ensure!(
        test.test("rejections")? == "1",
        "wrong password missed the field"
    );
    test.submit("incorrect")?;
    test.wait_for(|_| Ok(failures()? == "3"))?;
    ensure!(
        test.test("rejections")? == "2",
        "repeated wrong password missed the field"
    );
    test.test("refuseBeforePrompt")?;
    test.submit("test-password")?;
    test.wait_for(|_| Ok(failures()? == "4"))?;
    ensure!(
        test.test("rejections")? == "2",
        "a PAM refusal before the password prompt shook the field"
    );
    ensure!(on(&test.status()?, "secure")?);
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 1}))?;
    test.wait_for(|s| Ok(!on(s, "configError")? && num(s, "settings.blankAfterSec")? == 1.0))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let state = test.wait_for(|s| on(s, "avatarError"))?;
    ensure!(
        *at(&state, "avatarError")? == "unsupported-format"
            && *at(&state, "avatarRenderPath")? == "",
        "{state}"
    );
    // A blank's display-off line (a wake's display on is "… on").
    let blanked = || {
        fs::read_to_string(&calls)
            .is_ok_and(|text| text.lines().any(|line| line == "omarchy-brightness-display"))
    };
    let deadline = Instant::now() + Duration::from_secs(3);
    while !blanked() && Instant::now() < deadline {
        ms(50);
    }
    ensure!(blanked());
    ensure!(
        on(&test.status()?, "secure")?,
        "blanking must not unlock the session"
    );
    // The view hears of it, so drawn backgrounds hold still while blank.
    ensure!(
        on(&test.status()?, "displayBlanked")?,
        "blanking is reported"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(
        !on(&test.status()?, "displayBlanked")?,
        "the wake on unlock clears the blank"
    );
    let replacement = test.config.with_extension("new");
    write(
        &replacement,
        json!({"version": 1, "plugins": [{"id": "foamy.lock", "showMedia": false}]}).to_string(),
    )?;
    fs::rename(&replacement, &test.config).map_err(app::io(replacement.display()))?;
    test.wait_for(|s| {
        Ok(!on(s, "settings.showMedia")? && num(s, "settings.blankAfterSec")? == 30.0)
    })?;
    unlink(&test.config)?;
    test.wait_for(|s| on(s, "configError"))?;
    ensure!(
        test.lock("lock")? == "ok",
        "missing preferences must not disable locking"
    );
    test.wait_for(|s| on(s, "secure"))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    Ok(())
}

/// No real screen: the lock waits (pending) and never locks a 0x0 output;
/// once a screen is there it locks.
fn no_screen(test: &Test) -> R {
    test.test_args("noScreens", &["true"])?;
    ensure!(test.lock("lock")? == "ok");
    let state = test.wait_for(|s| {
        Ok(on(s, "requested")?
            && on(s, "pending")?
            && text(s, "lastEvent")? == "lock-pending: no-real-screen")
    });
    let state = match state {
        Ok(state) => state,
        Err(error) => {
            test.test_args("noScreens", &["false"])?;
            return Err(error);
        }
    };
    ensure!(
        !on(&state, "secure")? && num(&state, "activeSurfaces")? == 0.0,
        "no lock without a screen: {state}"
    );
    test.test_args("noScreens", &["false"])?;
    test.wait_for(|s| Ok(on(s, "secure")? && !on(s, "pending")?))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    println!("PASS: without a real screen the lock waits, and locks once one is there");
    Ok(())
}

fn fingerprint(test: &Test) -> R {
    let output = test.path("fingerprint-output");
    let field = |path: &str| -> R<f64> { num(&test.fingerprint()?, path) };
    let flag = |path: &str| -> R<bool> { on(&test.fingerprint()?, path) };
    let active = |_: &Value| flag("active");
    test.write_config(STOCK_OFF, json!({"blankAfterSec": null}))?;
    test.wait_for(|s| Ok(at(s, "settings.blankAfterSec")?.is_null()))?;
    write(&output, ENROLLED)?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| Ok(on(s, "secure")? && on(s, "fingerprint")? && on(s, "authenticating")?))?;
    // A claim that never prompts is aborted at the reach bound (1 s here
    // for one firing, 20 s in the shell) and counts as unreached: no silent
    // hang. The retry it schedules, or the claim that retry started, keeps
    // this state until the next 20 s bound.
    test.wait_for(active)?;
    let generation = field("generation")?;
    test.test_args("fingerprintReach", &["1000"])?;
    test.wait_for(|_| {
        let state = test.fingerprint()?;
        Ok(num(&state, "generation")? == generation + 1.0
            && num(&state, "streak")? == 1.0
            && (on(&state, "retrying")? || on(&state, "active")?))
    })
    .map_err(|error| format!("the stuck claim was not aborted: {error}"))?;
    ensure!(field("delay")? == 1000.0, "{}", test.fingerprint()?);
    // The state the failure left, from the same call: the wake that follows
    // must land inside the retry wait.
    let fail = |streak: f64, delay: f64| -> R<Value> {
        test.wait_for(active)?;
        let state = parse(&test.test("fingerprintFail")?)?;
        ensure!(
            num(&state, "streak")? == streak,
            "error plus completed must settle once: {state}"
        );
        ensure!(num(&state, "delay")? == delay, "{state}");
        Ok(state)
    };
    let before = test.test("rejections")?;
    let failed = fail(2.0, 2000.0)?;
    ensure!(
        test.test("rejections")? == before,
        "fingerprint error shook the password field"
    );
    // Input says the reader is worth trying now: a backed-off wait becomes
    // a prompt retry, once per cooldown.
    let due = num(&failed, "due")?;
    let state = parse(&test.test("wake")?)?;
    ensure!(
        num(&state, "delay")? == 250.0 && on(&state, "retrying")? && num(&state, "due")? < due,
        "input nudges the backed-off retry: {state}"
    );
    let failed = fail(3.0, 4000.0)?;
    let due = num(&failed, "due")?;
    let state = parse(&test.test("wake")?)?;
    ensure!(
        num(&state, "delay")? == 4000.0 && num(&state, "due")? == due,
        "a second input within the cooldown leaves the wait: {state}"
    );
    let state = test.status()?;
    ensure!(on(&state, "fingerprintUnavailable")? && on(&state, "secure")?);
    test.submit("incorrect")?;
    test.wait_for(|_| Ok(test.test("failures")? == "1"))?;
    ensure!(
        on(&test.status()?, "secure")?,
        "wrong password while reader is unavailable must not unlock"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(
        !flag("retrying")?,
        "password fallback must stop fingerprint retries"
    );
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| Ok(on(s, "secure")? && flag("active")?))?;
    test.wait_for(active)?;
    test.test("fingerprintPrompt")?;
    ensure!(
        !on(&test.status()?, "fingerprintUnavailable")?,
        "prompt clears notice immediately"
    );
    // A prompt followed immediately by a device error is still an unusable attempt.
    test.test("fingerprintFail")?;
    ensure!(field("streak")? == 1.0 && field("delay")? == 1000.0);
    test.wait_for(active)?;
    test.test("fingerprintPrompt")?;
    test.test("fingerprintMismatch")?;
    ensure!(field("streak")? == 0.0 && field("delay")? == 250.0);
    test.wait_for(active)?;
    test.test("fingerprintPrompt")?;
    test.test("oldPrompt")?;
    test.test("fingerprintFail")?;
    ensure!(
        field("streak")? == 0.0,
        "normal full-window error should retry fast"
    );
    test.wait_for(active)?;
    let starts = field("starts")?;
    test.test("blank")?;
    ensure!(
        on(&test.status()?, "fingerprintPaused")? && flag("active")?,
        "blanking preserves the active attempt"
    );
    test.test("fingerprintFail")?;
    ms(1200);
    ensure!(field("starts")? == starts && !flag("retrying")?);
    test.test("unpause")?;
    ensure!(
        field("backoff")? == 1000.0,
        "wake must preserve the backoff tier"
    );
    test.wait_for(active)?;
    test.test("fingerprintFail")?;
    test.test("blank")?;
    let due = field("due")?;
    ms(100);
    test.test("unpause")?;
    ensure!(field("due")? == due && field("backoff")? == 2000.0);
    let delay = field("delay")?;
    ensure!(
        (250.0..2000.0).contains(&delay),
        "wake resumes the remaining delay"
    );
    test.test("blank")?;
    ensure!(test.lock("lock")? == "ok");
    ensure!(
        flag("resumeWatching")?,
        "repeat pre-suspend lock must watch for resume while blank"
    );
    test.test("sleepGap")?;
    test.wait_for(|s| Ok(!on(s, "fingerprintPaused")? && flag("active")?))?;
    ensure!(field("streak")? == 0.0);
    test.test("fingerprintPrompt")?;
    let generation = field("generation")?;
    test.test("resume")?;
    ensure!(field("generation")? == generation + 1.0);
    test.wait_for(active)?;
    ensure!(field("streak")? == 0.0, "resume clears the stale streak");
    write(&output, PROBE_ERROR)?;
    test.test("fingerprintProbe")?;
    ms(200);
    ensure!(
        field("probing")? == 0.0 && !flag("probeRetrying")?,
        "known enrollment must not spawn competing probes"
    );
    ensure!(
        on(&test.status()?, "fingerprint")?,
        "temporary probe error must retain enrollment state"
    );
    write(&output, ENROLLED)?;
    test.test("fingerprintProbe")?;
    test.wait_for(|_| Ok(field("probing")? == 0.0))?;
    test.test("fingerprintMatch")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(!flag("retrying")?, "unlock must stop pending retries");
    write(&output, "no\n")?;
    test.test("fingerprintProbe")?;
    test.wait_for(|s| Ok(!on(s, "fingerprint")?))?;
    write(&output, PROBE_ERROR)?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| Ok(on(s, "secure")? && on(s, "fingerprintUnavailable")?))?;
    ensure!(
        !on(&test.status()?, "fingerprint")?,
        "unknown initial enrollment must remain unknown"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(!flag("probeRetrying")? && !flag("resumeWatching")?);
    println!(
        "PASS: fingerprint pause/in-flight completion, deadline/backoff preservation, blank suspend recovery, fast device errors, initial probe failures"
    );
    println!(
        "PASS: fingerprint duplicate settlement, backoff, unavailable/recovered UI state, resume abort/retry, transient probe recovery, match unlock and retry cleanup"
    );
    Ok(())
}

fn stranded(test: &Test) -> R {
    let result = test.path("stranded-result");
    write(&result, "1")?;
    test.test("strandedCheck")?;
    test.wait_for(|_| Ok(test.test("strandedResolved")? == "true"))?;
    ensure!(
        !on(&test.status()?, "locked")?,
        "another live locker must not be taken over"
    );
    let parent = read(&test.path("stranded-parent"))?;
    ensure!(
        parent.trim().parse::<i64>().is_ok_and(|pid| pid > 0),
        "stranded helper receives the shell PID: {parent:?}"
    );
    write(&result, "2")?;
    test.test("strandedCheck")?;
    ms(600);
    ensure!(!on(&test.status()?, "locked")? && test.test("strandedResolved")? == "false");
    write(&result, "0")?;
    test.wait_for(|s| on(s, "secure"))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    println!(
        "PASS: direct lock-state decisions, live-owner refusal, unknown-output retry and orphan recovery"
    );
    Ok(())
}

/// The wake and blank commands: a hung one is stopped at its deadline,
/// with what it started, and the next one still runs; a wake during a
/// blank runs again once the blank is done, unless a blank came after it.
fn display_commands(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let running = |name: &str| -> R<bool> { on(&test.test_json("displayCommands")?, name) };
    // A live process (not a zombie) with the pid in `file`.
    let alive = |file: &str| -> R<bool> {
        let pid = read(&test.path(file))?;
        Ok(
            fs::read_to_string(format!("/proc/{}/stat", pid.trim())).is_ok_and(|stat| {
                stat.rsplit(')')
                    .next()
                    .is_some_and(|rest| !rest.trim_start().starts_with('Z'))
            }),
        )
    };
    for name in ["wake-pid", "blank-pid"] {
        let path = test.path(name);
        if path.exists() {
            unlink(&path)?;
        }
    }

    // A wake that hangs (in its keyboard restore, once): its deadline stops
    // it with what it started, and as a failed wake it runs once more.
    let hang = test.path("wake-hang");
    write(&test.path("wake-plan"), "hang-restore\n")?;
    let before = wakes();
    test.test("wake")?;
    test.wait_for(|_| {
        Ok(wakes() == before + 1 && test.path("wake-pid").exists() && running("wake")?)
    })?;
    ensure!(alive("wake-pid")?, "the hung wake is running");
    let started = Instant::now();
    test.wait_for(|_| Ok(!alive("wake-pid")?))?;
    ensure!(
        started.elapsed() < Duration::from_millis(5000),
        "the wake deadline stops it: {:?}",
        started.elapsed()
    );
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2 && !on(&state, "blanked")?,
        "the hung wake runs once more: {} wakes, {state}",
        wakes() - before
    );
    test.test("wake")?;
    test.wait_for(|_| Ok(wakes() == before + 3 && !running("wake")?))?;
    ensure!(!on(&test.test_json("displayCommands")?, "blanked")?);

    // A blank that hangs.
    let slow = test.path("blank-slow");
    write(&slow, "60")?;
    test.test("blank")?;
    test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
    ensure!(alive("blank-pid")?, "the hung blank is running");
    let started = Instant::now();
    test.wait_for(|_| Ok(!running("blank")?))?;
    ensure!(
        started.elapsed() < Duration::from_millis(5000),
        "the blank deadline stops it: {:?}",
        started.elapsed()
    );
    test.wait_for(|_| Ok(!alive("blank-pid")?))?;
    unlink(&test.path("blank-pid"))?;
    unlink(&slow)?;
    let blanks = count("omarchy-brightness-display");
    test.test("blank")?;
    test.wait_for(|_| Ok(!running("blank")? && count("omarchy-brightness-display") == blanks + 1))?;

    // The overlap cases hold the blank's display-off step until the case has
    // made its calls (blank-hold), not for a fixed time: a blank that ended
    // early would be no overlap at all, and its re-run wake was miscounted
    // on a loaded machine.
    let hold = test.path("blank-hold");
    let displays = || count("omarchy-brightness-display");

    // A wake while a blank runs: it runs then, and once more after the blank.
    write(&hold, "")?;
    let before = wakes();
    test.test("blank")?;
    test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
    test.test("wake")?;
    test.wait_for(|_| Ok(wakes() == before + 1))?;
    ensure!(running("blank")?, "the wake came during the blank");
    unlink(&hold)?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2 && !on(&state, "blanked")?,
        "one wake again, not more: {} wakes, {state}",
        wakes() - before
    );

    // A blank after that wake, still during the first blank: no wake again,
    // and the later blank runs once the first ends, as the wake's keyboard
    // restore came after the first blank's keyboard off.
    unlink(&test.path("blank-pid"))?;
    write(&hold, "")?;
    let before = wakes();
    let blanks = displays();
    test.test("blank")?;
    test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
    test.test("wake")?;
    test.wait_for(|_| Ok(wakes() == before + 1 && !running("wake")?))?;
    test.test("blank")?;
    ensure!(
        running("blank")? && displays() == blanks + 1,
        "the second blank came while the first still ran"
    );
    unlink(&hold)?;
    let state = test.display_settled()?;
    let lights = (
        read(&test.path("dpms"))?.trim().to_string(),
        read(&test.path("keyboard"))?.trim().to_string(),
    );
    ensure!(
        wakes() == before + 1
            && on(&state, "blanked")?
            && displays() == blanks + 2
            && lights == ("off".to_string(), "off".to_string()),
        "a later blank stands: {} wakes, {} blanks, {lights:?}, {state}",
        wakes() - before,
        displays() - blanks
    );

    // A blank while a wake runs waits for it: the wake's keyboard restore
    // would land after the blank's keyboard off. The wake is held (its sleep
    // in wake-pid) until the case has made its calls.
    let release = |file: &str| -> R {
        let pid = read(&test.path(file))?;
        let _ = Command::new("kill").arg(pid.trim()).status();
        Ok(())
    };
    test.test("wake")?;
    test.wait_for(|_| Ok(!running("wake")? && !running("blank")?))?;
    let _ = fs::remove_file(test.path("wake-pid"));
    write(&hang, "")?;
    let blanks = displays();
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-pid").exists() && running("wake")?))?;
    let state = test.test_json("blankNow")?;
    ensure!(
        on(&state, "wake")?
            && !on(&state, "blank")?
            && on(&state, "unsettled")?
            && *at(&state, "wanted")? == "blank"
            && *at(&state, "phase")? == "settling",
        "the blank waits for the wake: {state}"
    );
    ensure!(displays() == blanks, "no display off while the wake runs");
    unlink(&hang)?;
    release("wake-pid")?;
    test.wait_for(|_| Ok(!running("wake")? && displays() == blanks + 1))?;
    test.wait_for(|_| Ok(!running("blank")?))?;
    ensure!(on(&test.test_json("displayCommands")?, "blanked")?);
    // A wake in between drops the waiting blank.
    unlink(&test.path("wake-pid"))?;
    write(&hang, "")?;
    let blanks = displays();
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-pid").exists() && running("wake")?))?;
    ensure!(on(&test.test_json("blankNow")?, "unsettled")?);
    test.test("wake")?;
    unlink(&hang)?;
    release("wake-pid")?;
    let state = test.display_settled()?;
    ensure!(
        displays() == blanks && !on(&state, "blanked")?,
        "a later wake stands: {state}"
    );

    // Without overlap a wake runs once.
    let before = wakes();
    test.test("wake")?;
    test.display_settled()?;
    ensure!(wakes() == before + 1, "{} wakes", wakes() - before);

    // A blank asked for while a wake runs beside a held blank: the held
    // blank's keyboard off came before the wake's restore, so the later
    // blank runs once both have ended, in either order, and leaves the
    // display off and the keyboard dark.
    let effects = || -> R<(String, String)> {
        Ok((
            read(&test.path("dpms"))?.trim().to_string(),
            read(&test.path("keyboard"))?.trim().to_string(),
        ))
    };
    for wake_ends_first in [true, false] {
        let order = if wake_ends_first {
            "wake ends first"
        } else {
            "held blank ends first"
        };
        for name in ["wake-pid", "blank-pid"] {
            let _ = fs::remove_file(test.path(name));
        }
        let (before, blanks) = (wakes(), displays());
        write(&hold, "")?;
        test.test("blank")?;
        test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
        ensure!(effects()?.1 == "off", "{order}: the held blank turned the keyboard off");
        write(&hang, "")?;
        test.test("wake")?;
        test.wait_for(|_| Ok(test.path("wake-pid").exists() && running("wake")?))?;
        ensure!(effects()?.0 == "on", "{order}: the wake lit the display at once");
        let state = test.test_json("blankNow")?;
        ensure!(
            *at(&state, "phase")? == "overlapping"
                && on(&state, "unsettled")?
                && displays() == blanks + 1,
            "{order}: the later blank waits: {state}"
        );
        unlink(&hang)?;
        if wake_ends_first {
            release("wake-pid")?;
            test.wait_for(|_| Ok(!running("wake")? && effects()?.1 == "lit"))?;
            let state = test.test_json("displayCommands")?;
            ensure!(
                on(&state, "blank")?
                    && *at(&state, "phase")? == "settling"
                    && displays() == blanks + 1,
                "{order}: no blank beside the held one: {state}"
            );
            unlink(&hold)?;
        } else {
            unlink(&hold)?;
            test.wait_for(|_| Ok(!running("blank")? && effects()?.0 == "off"))?;
            let state = test.test_json("displayCommands")?;
            ensure!(
                on(&state, "wake")?
                    && *at(&state, "phase")? == "settling"
                    && displays() == blanks + 1,
                "{order}: no blank beside the wake: {state}"
            );
            release("wake-pid")?;
        }
        let state = test.display_settled()?;
        ensure!(
            effects()? == ("off".to_string(), "off".to_string())
                && on(&state, "blanked")?
                && displays() == blanks + 2
                && wakes() == before + 1,
            "{order}: the later blank runs once, after both: {:?}, {} blanks, {} wakes, {state}",
            effects()?,
            displays() - blanks,
            wakes() - before
        );
    }

    // A wake beside a held blank, both held: the blank ends first, then
    // the wake, with the wake still wanted. The wake runs once more, for the
    // overlap (the blank's display off came after its display on), not as a
    // failed wake's retry, and leaves the display on and the keyboard lit.
    let log = test.path("runtime.log");
    let retries = || {
        fs::read_to_string(&log)
            .map(|all| all.lines().filter(|line| line.contains(", trying again")).count())
            .unwrap_or(0)
    };
    for name in ["wake-pid", "blank-pid"] {
        let _ = fs::remove_file(test.path(name));
    }
    let (before, blanks, tries) = (wakes(), displays(), retries());
    write(&hold, "")?;
    test.test("blank")?;
    test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
    write(&hang, "")?;
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-pid").exists() && running("wake")?))?;
    unlink(&hold)?;
    test.wait_for(|_| Ok(!running("blank")? && effects()?.0 == "off"))?;
    ensure!(running("wake")?, "the wake still runs after the blank");
    unlink(&hang)?;
    release("wake-pid")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2
            && displays() == blanks + 1
            && retries() == tries
            && !on(&state, "blanked")?
            && effects()? == ("on".to_string(), "lit".to_string()),
        "a wake beside a held blank stands: {} wakes, {} blanks, {} retries, {:?}, {state}",
        wakes() - before,
        displays() - blanks,
        retries() - tries,
        effects()?
    );

    // The same request while its command runs alone is that command.
    let _ = fs::remove_file(test.path("blank-pid"));
    let blanks = displays();
    write(&hold, "")?;
    test.test("blank")?;
    test.wait_for(|_| Ok(test.path("blank-pid").exists() && running("blank")?))?;
    let state = test.test_json("blankNow")?;
    ensure!(
        *at(&state, "phase")? == "blanking" && !on(&state, "unsettled")?,
        "a second blank joins the first: {state}"
    );
    unlink(&hold)?;
    test.display_settled()?;
    ensure!(displays() == blanks + 1, "{} blanks", displays() - blanks);
    let _ = fs::remove_file(test.path("wake-pid"));
    let before = wakes();
    write(&hang, "")?;
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-pid").exists() && running("wake")?))?;
    test.test("wake")?;
    ensure!(*at(&test.test_json("displayCommands")?, "phase")? == "waking");
    unlink(&hang)?;
    release("wake-pid")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 1 && effects()? == ("on".to_string(), "lit".to_string()),
        "a second wake joins the first: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );
    println!(
        "PASS: hung wake and blank stopped at their deadlines with their children, later ones still run, a wake during a blank runs at once and again after it, a blank during a wake runs after it unless a wake came, a blank during an overlap runs once after both end in either order (display off, keyboard dark), and the same request while its command runs alone joins it"
    );
    Ok(())
}

/// A wake that fails: omarchy-system-wake ignores its steps' statuses, so
/// the lock takes no exit, 127 or its deadline as a failed wake, reads the
/// display once where it can, and runs a failed wake again at most twice per
/// request, unless a blank came after it. Each run is the fake wake
/// (wake-plan), each display the fake compositor's, with both monitors in
/// use unless the lid is closed (both disabled).
fn wake_recovery(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let blanks = || count("omarchy-brightness-display");
    let log = test.path("runtime.log");
    let logged = |text: &str| {
        fs::read_to_string(&log)
            .map(|all| all.lines().filter(|line| line.contains(text)).count())
            .unwrap_or(0)
    };
    let plan = |steps: &[&str]| -> R {
        write(
            &test.path("wake-plan"),
            steps.iter().map(|step| format!("{step}\n")).collect::<String>(),
        )
    };
    let effects = || -> R<(String, String)> {
        Ok((
            read(&test.path("dpms"))?.trim().to_string(),
            read(&test.path("keyboard"))?.trim().to_string(),
        ))
    };
    let pair = |display: &str, keyboard: &str| (display.to_string(), keyboard.to_string());
    let result = |state: &Value| -> R<String> { Ok(text(state, "wakeResult")?.to_string()) };
    // Each case starts from a blanked display and dark keyboard.
    let dark = || -> R {
        test.test("blank")?;
        test.display_settled()?;
        ensure!(effects()? == pair("off", "off"), "blanked: {:?}", effects()?);
        Ok(())
    };
    let retried = |failure: &str| logged(&format!("wake: {failure}, trying again"));
    let any_retry = || logged(", trying again");
    let gave_up = |failure: &str| logged(&format!("wake: {failure}, giving up until the next wake"));
    let monitors = test.path("monitors.json");
    let check_hold = test.path("check-hold");
    let phase = |state: &Value| -> R<String> { Ok(text(state, "phase")?.to_string()) };
    for name in [
        "wake-pid",
        "wake-held",
        "wake-plan",
        "wake-hang",
        "blank-hold",
        "blank-slow",
        "monitors.json",
        "check-hold",
    ] {
        let _ = fs::remove_file(test.path(name));
    }

    // A wake that works runs once and reads as one.
    dark()?;
    let (before, tries) = (wakes(), retried("display-off"));
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 1
            && result(&state)? == "ok"
            && effects()? == pair("on", "lit")
            && retried("display-off") == tries,
        "a working wake: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );

    // Transient failures: one deadline before display on, one 127; each
    // runs once more and the display lights.
    for (step, failure) in [("hang-early", "timed-out"), ("exit127", "launch-failed")] {
        dark()?;
        let (before, tries, gave) = (wakes(), retried(failure), gave_up(failure));
        plan(&[step])?;
        test.test("wake")?;
        let state = test.display_settled()?;
        ensure!(
            wakes() == before + 2
                && result(&state)? == "ok"
                && effects()? == pair("on", "lit")
                && retried(failure) == tries + 1
                && gave_up(failure) == gave,
            "{step}: one more run lights the display: {} wakes, {:?}, {state}",
            wakes() - before,
            effects()?
        );
    }

    // A wake that never starts: three tries, then the lock gives up and
    // says so, in its log and in status, and runs nothing more by itself.
    dark()?;
    let (tries, gave) = (retried("launch-failed"), gave_up("launch-failed"));
    test.test_args("wakeUnstartable", &["true"])?;
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(
        result(&state)? == "failed"
            && retried("launch-failed") == tries + 2
            && gave_up("launch-failed") == gave + 1
            && effects()? == pair("off", "off"),
        "an unstartable wake gives up after two more tries: {:?}, {state}",
        effects()?
    );
    ensure!(*at(&test.status()?, "displayWake")? == "failed");
    ms(800);
    ensure!(
        retried("launch-failed") == tries + 2 && gave_up("launch-failed") == gave + 1,
        "no try after giving up"
    );
    // The next wake asked for is one run again.
    test.test_args("wakeUnstartable", &["false"])?;
    let before = wakes();
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 1 && result(&state)? == "ok" && effects()? == pair("on", "lit"),
        "a wake after giving up: {} wakes, {state}",
        wakes() - before
    );

    // A wake that exits 0 with the display still off: three runs in all,
    // then nothing until the next request.
    dark()?;
    let (before, tries, gave) = (wakes(), retried("display-off"), gave_up("display-off"));
    plan(&["dark", "dark", "dark"])?;
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 3
            && result(&state)? == "failed"
            && retried("display-off") == tries + 2
            && gave_up("display-off") == gave + 1
            && effects()?.0 == "off",
        "a dark wake gives up after three runs: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );
    ms(800);
    ensure!(wakes() == before + 3, "no run after giving up: {}", wakes() - before);

    // A blank asked for while the second run is held: that run ends, the
    // blank runs after it, and no third run comes.
    dark()?;
    let (before, blanked, tries, gave) = (wakes(), blanks(), retried("display-off"), gave_up("display-off"));
    plan(&["dark", "hold-early"])?;
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-held").exists() && wakes() == before + 2))?;
    let state = test.test_json("displayCommands")?;
    ensure!(
        on(&state, "wake")? && result(&state)? == "retrying",
        "the second run: {state}"
    );
    // A wake asked for meanwhile joins it.
    test.test("wake")?;
    let state = test.test_json("blankNow")?;
    ensure!(
        on(&state, "unsettled")? && *at(&state, "wanted")? == "blank" && result(&state)?.is_empty(),
        "the blank waits for the run: {state}"
    );
    unlink(&test.path("wake-held"))?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2
            && blanks() == blanked + 1
            && on(&state, "blanked")?
            && effects()? == pair("off", "off")
            && retried("display-off") == tries + 1
            && gave_up("display-off") == gave,
        "a later blank stands: {} wakes, {} blanks, {:?}, {state}",
        wakes() - before,
        blanks() - blanked,
        effects()?
    );

    // A wake has to light every monitor in use: an external one on with
    // the laptop panel in use and off is a failed wake, three runs in all.
    // With the panel disabled (a closed lid in clamshell mode) the external
    // one is enough; with every monitor disabled nothing can be read, so a
    // wake that ran (exit 0) stands.
    for (list, runs, outcome) in [
        (
            r#"[{"name":"DP-1","disabled":false,"dpmsStatus":true},{"name":"eDP-1","disabled":false,"dpmsStatus":false}]"#,
            3,
            "failed",
        ),
        (
            r#"[{"name":"DP-1","disabled":false,"dpmsStatus":true},{"name":"eDP-1","disabled":true,"dpmsStatus":false}]"#,
            1,
            "ok",
        ),
        (
            r#"[{"name":"eDP-1","disabled":true,"dpmsStatus":false}]"#,
            1,
            "ok",
        ),
    ] {
        dark()?;
        write(&monitors, list)?;
        let (before, tries) = (wakes(), retried("display-off"));
        test.test("wake")?;
        let state = test.display_settled()?;
        unlink(&monitors)?;
        ensure!(
            wakes() == before + runs
                && result(&state)? == outcome
                && retried("display-off") == tries + runs - 1,
            "{list}: {} wakes, {state}",
            wakes() - before
        );
    }

    // A wake cut off at its deadline after display on, before the keyboard
    // restore: a failure though the display reads lit. Once: the next run
    // restores the keyboard. Every time: three runs, then it gives up with
    // the display on and the keyboard still dark.
    dark()?;
    let (before, tries) = (wakes(), retried("timed-out"));
    plan(&["hang-restore"])?;
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2
            && result(&state)? == "ok"
            && retried("timed-out") == tries + 1
            && effects()? == pair("on", "lit"),
        "a restore cut off once: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );
    dark()?;
    let (before, tries, gave) = (wakes(), retried("timed-out"), gave_up("timed-out"));
    plan(&["hang-restore", "hang-restore", "hang-restore"])?;
    test.test("wake")?;
    // Each run takes its 3 s deadline; wait for them one by one.
    test.wait_for(|_| Ok(wakes() >= before + 2))?;
    test.wait_for(|_| Ok(wakes() >= before + 3))?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 3
            && result(&state)? == "failed"
            && retried("timed-out") == tries + 2
            && gave_up("timed-out") == gave + 1
            && effects()? == pair("on", "off"),
        "a restore always cut off: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );

    // A wake asked for again while the first is checked, or while its
    // second run is held, joins it with the tries it has left: three runs
    // in all, never more.
    dark()?;
    write(&check_hold, "")?;
    let before = wakes();
    plan(&["dark", "dark", "dark"])?;
    test.test("wake")?;
    test.wait_for(|_| Ok(phase(&test.test_json("displayCommands")?)? == "checking"))?;
    test.test("wake")?;
    let state = test.test_json("displayCommands")?;
    ensure!(
        wakes() == before + 1 && phase(&state)? == "checking",
        "a wake while checked joins: {state}"
    );
    unlink(&check_hold)?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 3 && result(&state)? == "failed",
        "three runs for both: {} wakes, {state}",
        wakes() - before
    );
    dark()?;
    let before = wakes();
    plan(&["dark", "hold-dark", "dark", "dark"])?;
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-held").exists() && wakes() == before + 2))?;
    test.test("wake")?;
    unlink(&test.path("wake-held"))?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 3 && result(&state)? == "failed",
        "a wake while retried joins: {} wakes, {state}",
        wakes() - before
    );
    let _ = fs::remove_file(test.path("wake-plan"));

    // Locked: `lock wake` (lid open) answers at once though its wake runs
    // into the deadline, and the run after it lights the display. Input
    // after a wake that gave up is one more wake.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    dark()?;
    let before = wakes();
    plan(&["hang-early"])?;
    let asked = Instant::now();
    ensure!(test.lock("wake")? == "ok");
    ensure!(
        asked.elapsed() < Duration::from_millis(1500),
        "lock wake answers at once: {:?}",
        asked.elapsed()
    );
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2 && result(&state)? == "ok" && effects()? == pair("on", "lit"),
        "lock wake recovers: {} wakes, {state}",
        wakes() - before
    );
    dark()?;
    plan(&["dark", "dark", "dark"])?;
    test.test("wake")?;
    let state = test.display_settled()?;
    ensure!(result(&state)? == "failed", "{state}");
    let (before, input) = (wakes(), logged("wake: input after a failed wake"));
    test.test_args("inputIdle", &["true"])?;
    test.test_args("inputIdle", &["false"])?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 1
            && logged("wake: input after a failed wake") == input + 1
            && result(&state)? == "ok"
            && effects()? == pair("on", "lit"),
        "input wakes once: {} wakes, {state}",
        wakes() - before
    );
    // Input with the wake working changes nothing.
    test.test_args("inputIdle", &["true"])?;
    test.test_args("inputIdle", &["false"])?;
    ms(300);
    ensure!(wakes() == before + 1, "no wake on input while awake");
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.display_settled()?;

    // A late answer to the display watch's read (the display lit at its
    // request) never settles a wake's check: the check has its own query.
    // The watch needs a blank timeout (60 s: no countdown blank meanwhile).
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 60}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 60.0))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    dark()?;
    test.wait_for(|_| on(&test.test_json("displayCommands")?, "displayWatched"))?;
    test.test_args("hyprlandHold", &["true"])?;
    write(&test.path("dpms"), "on")?;
    test.test("watchTick")?;
    write(&test.path("dpms"), "off")?;
    write(&check_hold, "")?;
    let (before, tries) = (wakes(), retried("display-off"));
    plan(&["dark"])?;
    test.test_args("inputIdle", &["true"])?;
    test.test_args("inputIdle", &["false"])?;
    test.wait_for(|_| Ok(phase(&test.test_json("displayCommands")?)? == "checking"))?;
    test.test_args("hyprlandHold", &["false"])?;
    ms(300);
    let state = test.test_json("displayCommands")?;
    ensure!(
        phase(&state)? == "checking" && wakes() == before + 1,
        "the watch's late answer settled the check: {state}"
    );
    unlink(&check_hold)?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2
            && retried("display-off") == tries + 1
            && result(&state)? == "ok"
            && effects()? == pair("on", "lit"),
        "the check's own answer counts: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );
    test.write_config(STOCK_OFF, json!({"blankAfterSec": null}))?;
    test.wait_for(|s| Ok(at(s, "settings.blankAfterSec")?.is_null()))?;

    // Unlock is a restore of its own. Its run waits for a lock-time retry
    // still held (never two wakes at once), then runs with its own tries;
    // the lock's wake is no longer judged (password unlock).
    dark()?;
    let (before, gave) = (wakes(), gave_up("display-off"));
    plan(&["dark", "hold-early"])?;
    test.test("wake")?;
    test.wait_for(|_| Ok(test.path("wake-held").exists() && wakes() == before + 2))?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    let state = test.test_json("displayCommands")?;
    ensure!(
        wakes() == before + 2 && on(&state, "wake")? && result(&state)? == "pending" && on(&state, "unsettled")?,
        "the restore waits for the held run: {state}"
    );
    unlink(&test.path("wake-held"))?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 3
            && result(&state)? == "ok"
            && gave_up("display-off") == gave
            && effects()? == pair("on", "lit"),
        "the restore after unlock: {} wakes, {:?}, {state}",
        wakes() - before,
        effects()?
    );

    // A lock-time check still running at unlock no longer counts; the
    // restore runs at once (fingerprint unlock).
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    dark()?;
    write(&check_hold, "")?;
    let (before, tries) = (wakes(), retried("display-off"));
    plan(&["dark"])?;
    test.test("wake")?;
    test.wait_for(|_| Ok(phase(&test.test_json("displayCommands")?)? == "checking"))?;
    test.test("fingerprintMatch")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.wait_for(|_| Ok(wakes() == before + 2))?;
    unlink(&check_hold)?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 2
            && retried("display-off") == tries
            && result(&state)? == "ok"
            && effects()? == pair("on", "lit"),
        "the restore after a fingerprint unlock: {} wakes, {} retries, {state}",
        wakes() - before,
        retried("display-off") - tries
    );

    // A blank asked for during the restore: the restore's run ends, the
    // blank runs after it, and nothing runs again.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    dark()?;
    let (before, blanked, tries) = (wakes(), blanks(), any_retry());
    plan(&["hold-early"])?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.wait_for(|_| Ok(test.path("wake-held").exists()))?;
    test.test("blankNow")?;
    unlink(&test.path("wake-held"))?;
    let state = test.display_settled()?;
    ensure!(
        wakes() == before + 1
            && blanks() == blanked + 1
            && result(&state)?.is_empty()
            && any_retry() == tries
            && effects()? == pair("off", "off"),
        "a blank after the restore stands: {} wakes, {} blanks, {state}",
        wakes() - before,
        blanks() - blanked
    );
    test.test("wake")?;
    test.display_settled()?;

    // A wake that gave up before a lock is no failure of the new lock:
    // status says so, and input with the display lit wakes nothing.
    test.test_args("wakeUnstartable", &["true"])?;
    test.test("wake")?;
    test.display_settled()?;
    test.test_args("wakeUnstartable", &["false"])?;
    ensure!(*at(&test.status()?, "displayWake")? == "failed");
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 60}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 60.0))?;
    ensure!(test.lock("lock")? == "ok");
    let state = test.wait_for(|s| on(s, "secure"))?;
    ensure!(*at(&state, "displayWake")? == "", "a new lock: {state}");
    let before = wakes();
    test.test_args("inputIdle", &["true"])?;
    test.test_args("inputIdle", &["false"])?;
    ms(300);
    ensure!(wakes() == before, "input after a new lock woke");

    // A check with no answer from the compositor ends at its deadline (2 s,
    // and 1 s to kill it): the display is unknown, so a wake that ran
    // stands. It takes nothing from the display watch's warnings: the
    // watch's first read without an answer is still logged.
    write(&check_hold, "")?;
    let warned = logged("display-watch: no-answer");
    test.test("wake")?;
    test.wait_for(|_| Ok(phase(&test.test_json("displayCommands")?)? == "checking"))?;
    let started = Instant::now();
    let state = test.display_settled()?;
    ensure!(
        started.elapsed() < Duration::from_millis(4500) && result(&state)? == "ok",
        "a check without an answer ends: {:?}, {state}",
        started.elapsed()
    );
    unlink(&check_hold)?;
    ensure!(logged("display-watch: no-answer") == warned);
    dark()?;
    test.wait_for(|_| on(&test.test_json("displayCommands")?, "displayWatched"))?;
    test.test_args("hyprlandAnswer", &["none"])?;
    test.test("watchTick")?;
    test.wait_for(|_| Ok(logged("display-watch: no-answer") == warned + 1))?;
    test.test_args("hyprlandAnswer", &["ok"])?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.display_settled()?;
    test.write_config(STOCK_OFF, json!({"blankAfterSec": null}))?;
    test.wait_for(|s| Ok(at(s, "settings.blankAfterSec")?.is_null()))?;
    println!(
        "PASS: a wake that fails (no start, 127, its deadline before display on, a display still off after exit 0) runs again at most twice per request and lights the display after a transient failure, gives up with a log line and status displayWake failed, runs nothing by itself afterwards, yields to a later blank, joins a duplicate request, trusts a closed lid's disabled monitors, keeps lock wake immediate, input after giving up wakes once, a wake needs every monitor in use lit, a known failure stands though the display reads lit, a duplicate joins a check or a held run without new tries, the watch's late answer never settles a check, unlock is a restore of its own after a held lock-time run, past a lock-time check, and yields to a later blank, a check without an answer ends at its deadline and leaves the watch's warning to the watch, and a new lock starts without an earlier failure"
    );
    Ok(())
}

/// Duplicate lid-open events cannot extend a wake while its command is ending
/// or while an overlapping blank is still running. The monitor reply has a
/// byte limit even when its prefix is complete JSON.
fn wake_request_boundaries(test: &Test) -> R {
    let wake_count = || {
        fs::read_to_string(test.path("calls"))
            .unwrap_or_default()
            .lines()
            .filter(|line| *line == "omarchy-system-wake")
            .count()
    };
    test.write_config(STOCK_OFF, json!({"blankAfterSec": null}))?;
    test.wait_for(|s| Ok(on(s, "passwordPam")? && at(s, "settings.blankAfterSec")?.is_null()))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    test.test("blank")?;
    test.display_settled()?;
    let before = wake_count();
    write(&test.path("wake-plan"), "dark\ndark\ndark\n")?;
    test.test("duplicateAfterThirdWake")?;
    ensure!(test.lock("wake")? == "ok");
    let state = test.display_settled()?;
    let ending = (
        wake_count() - before,
        text(&state, "wakeResult")?.to_owned(),
    );

    let before = wake_count();
    let hold = test.path("blank-hold");
    write(&hold, "")?;
    test.test("blank")?;
    test.wait_for(|_| on(&test.test_json("displayCommands")?, "blank"))?;
    for _ in 0..3 {
        ensure!(test.lock("wake")? == "ok");
        test.wait_for(|_| {
            let state = test.test_json("displayCommands")?;
            Ok(on(&state, "blank")? && !on(&state, "wake")? && on(&state, "unsettled")?)
        })?;
    }
    unlink(&hold)?;
    let state = test.display_settled()?;
    let overlap = (
        wake_count() - before,
        text(&state, "wakeResult")?.to_owned(),
    );

    let monitors = test.path("monitors.json");
    let dark = r#"[{"disabled":false,"dpmsStatus":false}]"#;
    let mut readings = Vec::new();
    for (size, failed) in [(65536, false), (65537, false), (dark.len(), true)] {
        if failed {
            write(&test.path("monitor-query-error"), "")?;
        }
        write(
            &monitors,
            format!("{dark}{}", " ".repeat(size - dark.len())),
        )?;
        let before = wake_count();
        ensure!(test.lock("wake")? == "ok");
        let state = test.display_settled()?;
        readings.push((
            wake_count() - before,
            text(&state, "wakeResult")?.to_owned(),
        ));
    }
    unlink(&test.path("monitor-query-error"))?;
    unlink(&monitors)?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.display_settled()?;

    println!(
        "Wake attempts and results: after exit {ending:?}, during overlap {overlap:?}, at the limit, oversized and failed {readings:?}"
    );
    ensure!(
        ending == (3, "failed".into()),
        "duplicate at exit reset the retry budget: {ending:?}"
    );
    ensure!(
        overlap == (2, "ok".into()),
        "duplicate before blank completion started an extra wake: {overlap:?}"
    );
    ensure!(
        readings == [(3, "failed".into()), (1, "ok".into()), (1, "ok".into())],
        "wrong result for bounded or failed monitor replies: {readings:?}"
    );
    println!(
        "PASS: duplicate wakes share completion and overlapping blank recovery, and oversized monitor replies use the command result"
    );
    Ok(())
}

/// After a resume the display gets Omarchy's 15 s run-up before it blanks,
/// even with a shorter blankAfterSec: the panel lights seconds after the
/// lock hears of the resume. A display the watch sees lit, with no input,
/// keeps that run-up, also when it reads it before the resume tick.
fn blank_after_resume(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let displays = || count("omarchy-brightness-display");
    let wakes = || count("omarchy-system-wake");
    let display = || test.test_json("displayCommands");
    // A fingerprint attempt is open for the whole lock; only a password
    // check holds the display up, so the countdown still blanks it.
    let output = test.path("fingerprint-output");
    let previous = fs::read(&output).ok();
    write(&output, ENROLLED)?;
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 1}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 1.0))?;
    let blanks = displays();
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| {
        Ok(on(s, "secure")? && on(s, "fingerprint")? && on(&test.fingerprint()?, "active")?)
    })?;
    test.wait_for(|_| Ok(displays() == blanks + 1 && on(&display()?, "blanked")?))?;
    ensure!(
        on(&test.fingerprint()?, "active")?,
        "the blank keeps the fingerprint attempt"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    match previous {
        Some(previous) => write(&output, previous)?,
        None => unlink(&output)?,
    }

    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    ensure!(num(&display()?, "blankInterval")? == 2000.0);

    // The idle countdown froze through a suspend: it fires late, and takes
    // the resume run-up instead of blanking.
    let blanks = displays();
    test.test("blankGap")?;
    test.wait_for(|_| Ok(num(&display()?, "blankInterval")? == 15000.0))?;
    ensure!(on(&display()?, "blankArmed")?);
    ms(3000);
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after a resume"
    );
    // Input is the user back: blankAfterSec again.
    test.test("wake")?;
    ensure!(num(&display()?, "blankInterval")? == 2000.0);
    test.wait_for(|_| Ok(displays() == blanks + 1))?;

    // A display can return before either resume watch has ticked.
    test.display_settled()?;
    let woken = wakes();
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    let reader = parse(&test.test_args("displayArrival", &["true"])?)?;
    let state = display()?;
    ensure!(
        !on(&reader, "resumeWatching")?
            && on(&reader, "resumeGrace")?
            && on(&state, "blankArmed")?
            && num(&state, "blankInterval")? == 15000.0
            && wakes() == woken,
        "display arrival missed fingerprint recovery or the resume delay: {reader} {state}"
    );
    test.test("wake")?;
    test.wait_for(|_| Ok(displays() == blanks + 2 && on(&display()?, "blanked")?))?;

    // A resume the fingerprint's watch sees (the lock asked for again
    // while blanked, before a suspend): the same run-up.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    test.test("sleepGap")?;
    test.wait_for(|_| Ok(num(&display()?, "blankInterval")? == 15000.0))?;
    // A later screen arrival must preserve the delay the timer already armed.
    test.test_args("displayArrival", &["false"])?;
    ensure!(num(&display()?, "blankInterval")? == 15000.0);
    // The resumed display is reported lit, and no input comes: the lock
    // wakes and keeps the run-up, so nothing blanks after blankAfterSec.
    test.display_settled()?;
    let (woken, blanks) = (wakes(), displays());
    write(&test.path("dpms"), "on")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "a display lit with no input after a resume keeps the run-up: {state}"
    );
    // Six of the watch's 0.5 s intervals: past blankAfterSec's 2 s.
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after a display lit after a resume"
    );

    // The other order: the watch reads the display, lit by the resume,
    // before the resume timer's first tick after the sleep. Input first,
    // so the countdown that blanks the display leaves no run-up armed.
    test.test("wake")?;
    let blanks = displays();
    test.wait_for(|_| Ok(displays() == blanks + 1 && on(&display()?, "blanked")?))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    let state = test.display_settled()?;
    ensure!(
        !on(&state, "blankArmed")?,
        "no countdown before the resume: {state}"
    );
    let (woken, blanks) = (wakes(), displays());
    test.test("resumeLitFirst")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "a display read lit before the resume tick keeps the run-up: {state}"
    );
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after a display read lit before the resume tick"
    );

    // A sleep asked for while the lock is lit, so the resume timer does not
    // run, and the countdown blanks the display before the machine sleeps.
    // The display watch sees the sleep from its own late tick, and the
    // display the resume lit keeps the run-up.
    test.test("wake")?;
    ensure!(test.lock("lock")? == "ok");
    ensure!(
        !on(&test.fingerprint()?, "resumeWatching")?,
        "no resume watch for a sleep asked for while the lock is lit"
    );
    let blanks = displays();
    test.wait_for(|_| {
        let state = display()?;
        Ok(displays() == blanks + 1 && on(&state, "blanked")? && on(&state, "displayWatched")?)
    })?;
    test.display_settled()?;
    let (woken, blanks) = (wakes(), displays());
    test.test("watchSleepGap")?;
    write(&test.path("dpms"), "on")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "a display lit after a sleep the resume timer did not see keeps the run-up: {state}"
    );
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after a display lit after a sleep the resume timer did not see"
    );

    // A read in flight when the machine sleeps: its answer, the display lit
    // by the resume, comes before the watch or the resume timer ticks again.
    // Input first, so the countdown that blanks the display leaves no
    // run-up armed, then a lock request, so the resume timer runs.
    test.test("wake")?;
    let blanks = displays();
    test.wait_for(|_| Ok(displays() == blanks + 1 && on(&display()?, "blanked")?))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    let state = test.display_settled()?;
    ensure!(
        !on(&state, "blankArmed")?,
        "no countdown before the sleep: {state}"
    );
    let (woken, blanks) = (wakes(), displays());
    test.test("resumeReplyFirst")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "an answer that came across a sleep keeps the run-up: {state}"
    );
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after an answer that came across a sleep"
    );

    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: after a resume (a late idle countdown, the fingerprint's resume watch, the display watch) the display gets the 15 s run-up, also when it is then reported lit with no input, whichever of the answer, the watch's tick and the resume tick comes first, and blankAfterSec again after input"
    );
    Ok(())
}

/// Omarchy 4.6's omarchy-system-lid-open asks `lock wake` and runs
/// omarchy-system-wake itself unless the answer is "ok". Unlocked, the lock
/// answers "unlocked" and runs nothing. Locked, it wakes as input does: the
/// display lights, the countdown blanks it again and the lock stays; right
/// after a resume, before the resume timer has ticked, with the run-up.
fn lid_wake(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let displays = || count("omarchy-brightness-display");
    let display = || test.test_json("displayCommands");
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;

    // Unlocked: the lid-open script lights the display itself.
    test.display_settled()?;
    let woken = wakes();
    ensure!(test.lock("wake")? == "unlocked");
    let state = display()?;
    ensure!(
        !on(&state, "wake")? && !on(&state, "blankArmed")? && wakes() == woken,
        "no wake while unlocked: {state}"
    );
    ensure!(!on(&test.status()?, "locked")?, "a wake never locks");

    // The lid closed on the lock, and the countdown blanked the display.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let blanks = displays();
    test.wait_for(|_| Ok(displays() == blanks + 1 && on(&display()?, "blanked")?))?;
    test.display_settled()?;
    let woken = wakes();
    ensure!(test.lock("wake")? == "ok");
    let state = test.wait_for(|_| {
        let state = display()?;
        Ok(wakes() == woken + 1 && !on(&state, "blanked")? && on(&state, "blankArmed")?)
    })?;
    ensure!(on(&state, "secure")?, "a wake never unlocks: {state}");
    ensure!(num(&display()?, "blankInterval")? == 2000.0);
    test.wait_for(|_| Ok(displays() == blanks + 2 && on(&display()?, "blanked")?))?;

    // A blanked lock can suspend without a second lock request. The display
    // watch is then the only timer that records the sleep before lid-open.
    test.display_settled()?;
    ensure!(on(&display()?, "displayWatched")? && !on(&test.fingerprint()?, "resumeWatching")?);
    ensure!(test.test("wakeAfterSleep")? == "ok");
    let state = display()?;
    ensure!(
        on(&state, "blankArmed")? && num(&state, "blankInterval")? == 15000.0,
        "a blanked lock keeps the lid wake delay from the display watch alone: {state}"
    );
    test.display_settled()?;
    test.test("blankNow")?;
    test.wait_for(|_| on(&display()?, "blanked"))?;
    // The lid opened right after a resume (the lock asked for again while
    // blanked, before the suspend), before the resume timer's tick: the
    // wake is the resume's, so the display gets the run-up.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    test.display_settled()?;
    let (woken, blanks) = (wakes(), displays());
    ensure!(test.test("wakeAfterSleep")? == "ok");
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "a lid opened after a resume keeps the run-up: {state}"
    );
    ensure!(
        !on(&test.fingerprint()?, "resumeWatching")?,
        "the wake notes the resume"
    );
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        displays() == blanks && !on(&display()?, "blanked")?,
        "no blank 2 s after a lid opened after a resume"
    );

    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(test.lock("wake")? == "unlocked");

    // Suspend before the initially lit lock has ever blanked. Only the idle
    // countdown records the gap when the lid wake arrives before its callback.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let state = display()?;
    ensure!(
        on(&state, "blankArmed")?
            && !on(&state, "blanked")?
            && !on(&test.fingerprint()?, "resumeWatching")?,
        "the initially lit lock has only the blank countdown: {state}"
    );
    ensure!(test.test("wakeAfterSleep")? == "ok");
    let state = display()?;
    ensure!(
        on(&state, "blankArmed")? && num(&state, "blankInterval")? == 15000.0,
        "lid wake before the first blank timer callback keeps the resume delay: {state}"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: lock wake (4.6 lid open) answers unlocked and runs nothing while unlocked; locked, it lights the display, keeps the lock and blanks again, with the 15 s run-up right after a resume"
    );
    Ok(())
}

/// Input the lock surface never sees (a key that only wakes the display)
/// still reaches the compositor's input idle state. Omarchy's idle service
/// and Hyprland light the display on it without the lock; the lock wakes
/// from that state too, so its countdown blanks the display again.
fn blank_after_outside_wake(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let displays = || count("omarchy-brightness-display");
    let display = || test.test_json("displayCommands");
    // The display commands right after the idle state changed.
    let input_idle = |idle: bool| -> R<Value> {
        parse(&test.test_args("inputIdle", &[if idle { "true" } else { "false" }])?)
    };
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    ensure!(
        !on(&display()?, "inputWatched")?,
        "no input watch while unlocked"
    );
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let state = display()?;
    ensure!(
        on(&state, "inputWatched")? && !on(&state, "inputRespectsInhibitors")?,
        "the lock watches input, past inhibitors (a fullscreen game or video behind the lock): {state}"
    );

    // Input while lit is the lock surface's: no wake from the idle state.
    // (A wake first: a fresh 2 s countdown for the checks below.)
    test.test("wake")?;
    test.display_settled()?;
    input_idle(true)?;
    let state = input_idle(false)?;
    ensure!(
        !on(&state, "wake")? && !on(&state, "blanked")?,
        "no wake while the display is lit: {state}"
    );

    for lid_first in ["false", "true"] {
        let state = parse(&test.test_args("sleepDuringInput", &[lid_first])?)?;
        ensure!(
            !on(&state, "blanked")?
                && on(&state, "blankArmed")?
                && num(&state, "blankInterval")? == 15000.0,
            "lost resume delay while waiting for quiet (lid first {lid_first}): {state}"
        );
        test.display_settled()?;
        test.test("wake")?;
        test.display_settled()?;
        input_idle(false)?;
    }

    // A bound key can arrive just before expiry and never reach the lock surface.
    let blanks = displays();
    test.wait_for(|_| on(&display()?, "waitingForIdle"))?;
    ensure!(
        !on(&display()?, "blanked")? && displays() == blanks,
        "blanked during compositor input before the quiet second"
    );
    input_idle(true)?;
    test.wait_for(|_| {
        let state = display()?;
        Ok(displays() == blanks + 1 && on(&state, "blanked")? && !on(&state, "blank")?)
    })?;

    // Input beats the first resume tick after a sleep while blanked.
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    let before = wakes();
    let state = test.test_json("inputAfterSleep")?;
    ensure!(
        !on(&state, "resumeWatching")? && on(&state, "resumeGrace")?,
        "input missed the sleep gap before the first resume tick: {state}"
    );
    ensure!(num(&display()?, "blankInterval")? == 2000.0);
    test.wait_for(|_| {
        let state = display()?;
        Ok(wakes() == before + 1 && !on(&state, "blanked")? && on(&state, "blankArmed")?)
    })?;
    input_idle(true)?;
    test.wait_for(|_| Ok(displays() == blanks + 2 && on(&display()?, "blanked")?))?;
    ensure!(wakes() == before + 1, "one wake for one input");

    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(
        !on(&display()?, "inputWatched")?,
        "the input watch ends with the lock"
    );
    // After the unlock, input wakes nothing from the idle state.
    test.display_settled()?;
    input_idle(true)?;
    let state = input_idle(false)?;
    ensure!(
        !on(&state, "wake")?,
        "no wake from the idle state after unlock: {state}"
    );
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: input outside the lock surface (the compositor's input idle state, past inhibitors) wakes a blanked lock and it blanks again; no wake from it while lit or after unlock"
    );
    Ok(())
}

/// A display lit with no input while the lock has it blanked: Omarchy's
/// idle service lights it (omarchy-system-wake) when its monitor, which
/// respects idle inhibitors, sees activity, and the input idle state stays
/// idle. The lock reads the fake compositor's DPMS state while blanked
/// ($HOME/dpms, two monitors in mocks/Hyprland.qml), wakes, counts down once
/// and blanks the display once more. A display reported off (also while an
/// answer has reached only one monitor), a read without an answer and an
/// unreadable one change nothing, and each lock logs its first failed read;
/// nothing is read with blanking off or after the unlock.
fn blank_after_outside_light(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let blanks = || count("omarchy-brightness-display");
    let display = || test.test_json("displayCommands");
    // The shell's event lines with `event` in them, in the whole run.
    let log = test.path("runtime.log");
    let events = |event: &str| {
        fs::read_to_string(&log)
            .map(|text| text.lines().filter(|line| line.contains(event)).count())
            .unwrap_or(0)
    };
    let (lit, input) = (
        "wake: display lit while blanked",
        "wake: input while blanked",
    );
    let (no_answer, unreadable) = ("display-watch: no-answer", "display-watch: unreadable");
    let logged = [lit, input, no_answer, unreadable].map(events);
    let answer = |value: &str| test.test_args("hyprlandAnswer", &[value]).map(drop);
    // `n` more reads of the watch, and the display commands then.
    let reads = |n: f64| -> R<Value> {
        let first = num(&display()?, "displayReads")?;
        test.wait_for(|_| Ok(num(&display()?, "displayReads")? >= first + n))?;
        display()
    };
    // The reads made over three of the watch's intervals.
    let reads_meanwhile = || -> R<f64> {
        let state = display()?;
        let (first, ticks) = (num(&state, "displayReads")?, num(&state, "watchTicks")?);
        test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 3.0))?;
        Ok(num(&display()?, "displayReads")? - first)
    };
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let state = display()?;
    ensure!(
        !on(&state, "displayWatched")?,
        "no display watch while the lock has the display lit: {state}"
    );

    // The second monitor keeps a lit state from before the blank, as
    // Quickshell's list can, until the first answer reaches it.
    test.test("hyprlandStale")?;
    // The countdown blanks the display (the fake display-off step turns the
    // compositor's DPMS off); the watch starts once that blank is done.
    let (blanked, woken) = (blanks(), wakes());
    test.wait_for(|_| {
        let state = display()?;
        Ok(blanks() == blanked + 1 && on(&state, "blanked")? && on(&state, "displayWatched")?)
    })?;
    // Reported off over several reads, also the first, which reaches the
    // first monitor while the second still shows the old lit state: no
    // wake, no blank, no countdown.
    let state = reads(4.0)?;
    ensure!(
        wakes() == woken
            && blanks() == blanked + 1
            && on(&state, "blanked")?
            && !on(&state, "blankArmed")?,
        "a display reported off changes nothing: {state}"
    );

    // The display lit from outside the lock, and no input.
    write(&test.path("dpms"), "on")?;
    test.wait_for(|_| {
        let state = display()?;
        Ok(wakes() == woken + 1 && !on(&state, "blanked")? && on(&state, "blankArmed")?)
    })
    .map_err(|error| format!("a display lit while blanked never woke the lock: {error}"))?;
    ensure!(
        num(&display()?, "blankInterval")? == 2000.0,
        "the countdown is blankAfterSec, as after a wake"
    );
    // The countdown blanks it once more, and then it stays off.
    test.wait_for(|_| {
        let state = display()?;
        Ok(blanks() == blanked + 2 && on(&state, "blanked")? && on(&state, "displayWatched")?)
    })?;
    reads(4.0)?;
    ensure!(
        wakes() == woken + 1 && blanks() == blanked + 2,
        "one wake and one more blank for one lit display: {} wakes, {} blanks",
        wakes() - woken,
        blanks() - blanked - 1
    );
    ensure!(
        events(lit) == logged[0] + 1 && events(input) == logged[1],
        "one event line for the lit display, and no input"
    );
    // Every read so far was answered in time, so none is logged as failed.
    ensure!(
        events(no_answer) == logged[2] && events(unreadable) == logged[3],
        "answered reads are logged as failed"
    );

    // A read without an answer changes nothing, even with the display lit,
    // nor does an answer without a DPMS state; the first one is logged.
    answer("none")?;
    write(&test.path("dpms"), "on")?;
    reads(4.0)?;
    answer("garbled")?;
    let state = reads(4.0)?;
    ensure!(
        wakes() == woken + 1 && on(&state, "blanked")? && !on(&state, "blankArmed")?,
        "failed reads change nothing: {state}"
    );
    ensure!(
        events(no_answer) == logged[2] + 1 && events(unreadable) == logged[3],
        "the lock logs its first failed read only"
    );
    // Answered again: the lit display wakes the lock, which blanks it again.
    answer("ok")?;
    test.wait_for(|_| Ok(wakes() == woken + 2 && !on(&display()?, "blanked")?))?;
    test.wait_for(|_| {
        let state = display()?;
        Ok(blanks() == blanked + 3 && on(&state, "blanked")? && on(&state, "displayWatched")?)
    })?;

    // Blanking turned off while blanked: nothing is read.
    test.write_config(STOCK_OFF, json!({"blankAfterSec": null}))?;
    test.wait_for(|s| Ok(at(s, "settings.blankAfterSec")?.is_null()))?;
    let state = display()?;
    ensure!(
        on(&state, "blanked")? && !on(&state, "displayWatched")?,
        "no display watch with blanking off: {state}"
    );
    ensure!(reads_meanwhile()? == 0.0, "no read with blanking off");

    // Blanking on again: the watch reads again, until the unlock.
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    reads(1.0)?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    ensure!(
        !on(&display()?, "displayWatched")?,
        "the display watch ends with the lock"
    );
    ensure!(reads_meanwhile()? == 0.0, "no read after unlock");

    // The next lock logs its own first failed read: here an answer without
    // a DPMS state comes first, and only once however many follow.
    answer("garbled")?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    test.wait_for(|_| {
        let state = display()?;
        Ok(on(&state, "blanked")? && on(&state, "displayWatched")?)
    })?;
    reads(4.0)?;
    ensure!(
        events(unreadable) == logged[3] + 1 && events(no_answer) == logged[2] + 1,
        "a new lock logs its first unreadable read once: {} unreadable, {} without an answer",
        events(unreadable) - logged[3],
        events(no_answer) - logged[2]
    );
    answer("ok")?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: a display lit with no input while blanked (the compositor's DPMS state) wakes the lock once and it blanks again; a display reported off, a read without an answer and an unreadable one change nothing (each lock logs its first); no read with blanking off or after unlock"
    );
    Ok(())
}

/// The lock reads the display once when its own blank ends. Off confirms
/// the blank, so a display lit right after it is lit from outside. When the
/// display-off step does not take effect ($HOME/blank-fails), that read
/// finds the display lit. That is no wake from outside: the lock blanks
/// again, twice at most, with no wake, and each lock logs it once. A display
/// read off and lit later still wakes the lock, and so does one lit at a
/// resume, with the resume's run-up.
fn failed_blank(test: &Test) -> R {
    let calls = test.path("calls");
    let count = |name: &str| {
        fs::read_to_string(&calls)
            .map(|text| text.lines().filter(|line| *line == name).count())
            .unwrap_or(0)
    };
    let wakes = || count("omarchy-system-wake");
    let blanks = || count("omarchy-brightness-display");
    let display = || test.test_json("displayCommands");
    let log = test.path("runtime.log");
    let events = |event: &str| {
        fs::read_to_string(&log)
            .map(|text| text.lines().filter(|line| line.contains(event)).count())
            .unwrap_or(0)
    };
    let (failed, lit) = (
        "blank: display still lit after the lock's blank",
        "wake: display lit while blanked",
    );
    // `n` more reads of the watch, and the display commands then.
    let reads = |n: f64| -> R<Value> {
        let first = num(&display()?, "displayReads")?;
        test.wait_for(|_| Ok(num(&display()?, "displayReads")? >= first + n))?;
        display()
    };
    // A lock whose countdown blanks the display with the display-off step
    // failing: no wake, and the blanks, counted over several reads after.
    let failing_lock = || -> R<usize> {
        test.wait_for(|s| on(s, "secure"))?;
        let (blanked, woken) = (blanks(), wakes());
        // The reads at each blank's end bring the next blank at once.
        test.wait_for(|_| Ok(blanks() >= blanked + 3 || wakes() > woken))?;
        ensure!(
            wakes() == woken,
            "a display left on by the lock's blank is no wake from outside: {} wakes",
            wakes() - woken
        );
        test.display_settled()?;
        let state = reads(4.0)?;
        ensure!(
            wakes() == woken && on(&state, "blanked")? && !on(&state, "blankArmed")?,
            "the display stays blanked for the lock, with no wake: {state}"
        );
        Ok(blanks() - blanked)
    };
    // The read at the end of the lock's blank. With the watch's own reads a
    // minute apart, that read is the only one: it sees the display off, so a
    // display lit right after it is lit from outside and wakes the lock.
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    test.test_args("watchInterval", &["60000"])?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    let (blanked, woken) = (blanks(), wakes());
    let read = num(&display()?, "displayReads")?;
    test.wait_for(|_| {
        Ok(blanks() == blanked + 1 && num(&display()?, "displayReads")? == read + 1.0)
    })
    .map_err(|error| format!("no read at the end of the lock's blank: {error}"))?;
    write(&test.path("dpms"), "on")?;
    test.test("watchTick")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))
        .map_err(|error| {
            format!("a display lit right after the lock's blank never woke the lock: {error}")
        })?;
    test.test_args("watchInterval", &["0"])?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;

    let logged = [failed, lit].map(events);
    let fails = test.path("blank-fails");
    write(&fails, "")?;
    ensure!(test.lock("lock")? == "ok");
    let blanked = failing_lock()?;
    ensure!(
        blanked == 3,
        "a display left on by the lock's blank is blanked twice more: {blanked} blanks"
    );
    ensure!(
        events(failed) == logged[0] + 1 && events(lit) == logged[1],
        "one line for the failed blank, and no wake line"
    );

    // Read off, then lit from outside: a wake, as before.
    unlink(&fails)?;
    write(&test.path("dpms"), "off")?;
    reads(2.0)?;
    let woken = wakes();
    write(&test.path("dpms"), "on")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))?;
    ensure!(
        events(lit) == logged[1] + 1,
        "the outside light's wake line"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;

    // The next lock logs its own failed blank, and blanks twice more again.
    write(&fails, "")?;
    ensure!(test.lock("lock")? == "ok");
    let blanked = failing_lock()?;
    ensure!(
        blanked == 3 && events(failed) == logged[0] + 2,
        "a new lock: {blanked} blanks, {} failed-blank lines",
        events(failed) - logged[0]
    );

    // A resume after the blanks ran out, the display still lit: that is the
    // resume's, not the lock's blank failing. One wake, the resume's run-up,
    // and no further blank.
    let (woken, blanked) = (wakes(), blanks());
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|_| on(&test.fingerprint()?, "resumeWatching"))?;
    test.test("sleepGap")?;
    test.wait_for(|_| Ok(wakes() == woken + 1 && !on(&display()?, "blanked")?))
        .map_err(|error| {
            format!(
                "a display lit at a resume after the blanks ran out never woke the lock: {error}"
            )
        })?;
    let state = display()?;
    ensure!(
        num(&state, "blankInterval")? == 15000.0 && on(&state, "blankArmed")?,
        "the resume's run-up after the blanks ran out: {state}"
    );
    let ticks = num(&state, "watchTicks")?;
    test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 6.0))?;
    ensure!(
        wakes() == woken + 1 && blanks() == blanked && !on(&display()?, "blanked")?,
        "one wake and no further blank after the resume"
    );
    unlink(&fails)?;
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: a display left on by the lock's own blank is no wake: two more blanks at most and one line per lock; read off and lit later, or lit at a resume, it wakes the lock"
    );
    Ok(())
}

/// The display watch does not read while the lock's own blank or wake runs,
/// as those change the display themselves: a display-off step held for
/// three watch intervals, and a wake held with a blank waiting for it,
/// bring no read and no failed-blank line. Once they end, the blank's own
/// read comes as usual.
fn display_watch_waits(test: &Test) -> R {
    let display = || test.test_json("displayCommands");
    let log = test.path("runtime.log");
    let failed_lines = || {
        fs::read_to_string(&log)
            .map(|text| {
                text.lines()
                    .filter(|line| line.contains("blank: display still lit after the lock's blank"))
                    .count()
            })
            .unwrap_or(0)
    };
    // Three of the watch's intervals with no read and the watch stopped.
    let held = |what: &str| -> R {
        let state = display()?;
        let (reads, ticks) = (num(&state, "displayReads")?, num(&state, "watchTicks")?);
        ensure!(
            !on(&state, "displayWatched")?,
            "the display watch runs while {what}: {state}"
        );
        test.wait_for(|_| Ok(num(&display()?, "watchTicks")? >= ticks + 3.0))?;
        let state = display()?;
        ensure!(
            num(&state, "displayReads")? == reads && !on(&state, "displayWatched")?,
            "the display watch read while {what}: {state}"
        );
        Ok(())
    };
    // The blank done and its own read made: the display watch runs again.
    let read_after = |reads: f64| -> R {
        test.wait_for(|_| {
            let state = display()?;
            Ok(!on(&state, "blank")?
                && on(&state, "displayWatched")?
                && num(&state, "displayReads")? > reads)
        })
        .map(drop)
    };
    test.write_config(STOCK_OFF, json!({"blankAfterSec": 2}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 2.0))?;
    let failed = failed_lines();

    // The countdown's blank, its display-off step held (within the blank's
    // 3 s deadline here).
    let hold = test.path("blank-hold");
    write(&hold, "")?;
    ensure!(test.lock("lock")? == "ok");
    test.wait_for(|s| on(s, "secure"))?;
    test.wait_for(|_| {
        let state = display()?;
        Ok(on(&state, "blank")? && on(&state, "blanked")?)
    })?;
    let reads = num(&display()?, "displayReads")?;
    held("the lock's blank runs")?;
    unlink(&hold)?;
    read_after(reads)?;

    // A wake held, with a blank waiting for it.
    let (hang, pid) = (test.path("wake-hang"), test.path("wake-pid"));
    if pid.exists() {
        unlink(&pid)?;
    }
    write(&hang, "")?;
    test.test("wake")?;
    test.wait_for(|_| Ok(pid.exists() && on(&display()?, "wake")?))?;
    let state = test.test_json("blankNow")?;
    ensure!(
        on(&state, "wake")?
            && !on(&state, "blank")?
            && on(&state, "unsettled")?
            && on(&state, "blanked")?,
        "the blank waits for the wake: {state}"
    );
    let reads = num(&state, "displayReads")?;
    held("the lock's wake runs, with a blank waiting for it")?;
    unlink(&hang)?;
    let _ = Command::new("kill").arg(read(&pid)?.trim()).status();
    read_after(reads)?;
    ensure!(
        failed_lines() == failed,
        "a held blank or wake was taken for a failed blank"
    );
    test.submit("test-password")?;
    test.wait_for(|s| Ok(!on(s, "locked")?))?;
    test.write_config(STOCK_OFF, json!({}))?;
    test.wait_for(|s| Ok(num(s, "settings.blankAfterSec")? == 30.0))?;
    println!(
        "PASS: the display watch does not read while the lock's own blank or wake runs (a held display-off step, a held wake with a blank waiting), and then reads the blank as usual"
    );
    Ok(())
}

/// Lock Studio's launcher entry: the Service runs the helper's
/// `studio ensure` once, 20 s after the shell starts, in the shell's data
/// home, and reports its action.
fn launcher(test: &Test) -> R {
    let deadline = Instant::now() + Duration::from_secs(30);
    let mut state = test.status()?;
    while text(&state, "launcher")?.is_empty() && Instant::now() < deadline {
        ms(250);
        state = test.status()?;
    }
    let entry = test.path(".local/share/applications/foamy-lock-studio.desktop");
    ensure!(
        text(&state, "launcher")? == "installed" && entry.is_file(),
        "the launcher entry: {}, {} is a file: {}",
        state["launcher"],
        entry.display(),
        entry.is_file()
    );
    println!("PASS: the Lock Studio launcher entry is installed in the shell's data home");
    Ok(())
}

/// The account and fingerprint probes end at their deadlines (2 s here)
/// with their children; later probes still run.
fn probe_deadlines(test: &Test) -> R {
    let identity = || test.test_json("identity");
    let alive = |file: &str| -> R<bool> {
        let pid = read(&test.path(file))?;
        Ok(
            fs::read_to_string(format!("/proc/{}/stat", pid.trim())).is_ok_and(|stat| {
                stat.rsplit(')')
                    .next()
                    .is_some_and(|rest| !rest.trim_start().starts_with('Z'))
            }),
        )
    };
    // getent hangs (a network NSS): cut off, the name stays, and the next
    // refresh reads the new one.
    let hang = test.path("getent-hang");
    write(&hang, "")?;
    write(&test.path("getent-name"), "Renamed User")?;
    let name = text(&identity()?, "name")?.to_string();
    test.test("identityRefresh")?;
    test.wait_for(|_| Ok(test.path("getent-pid").exists() && on(&identity()?, "passwd")?))?;
    let started = Instant::now();
    test.wait_for(|_| Ok(!on(&identity()?, "passwd")?))?;
    ensure!(
        started.elapsed() < Duration::from_millis(4500),
        "the identity deadline stops getent: {:?}",
        started.elapsed()
    );
    test.wait_for(|_| Ok(!alive("getent-pid")?))?;
    ensure!(
        text(&identity()?, "name")? == name,
        "a cut-off probe is no answer"
    );
    unlink(&hang)?;
    test.wait_for(|_| Ok(!on(&identity()?, "accounts")?))?;
    test.test("identityRefresh")?;
    test.wait_for(|_| Ok(text(&identity()?, "name")? == "Renamed User"))?;
    unlink(&test.path("getent-name"))?;
    test.test("identityRefresh")?;
    test.wait_for(|_| Ok(text(&identity()?, "name")? == name))?;

    // fprintd-list hangs: no answer ("unknown", asked again), not "no".
    let output = test.path("fingerprint-output");
    write(&output, "no")?;
    test.test("fingerprintProbe")?;
    test.wait_for(|_| {
        let state = test.fingerprint()?;
        Ok(!on(&state, "probeRunning")? && num(&state, "probing")? == 0.0)
    })?;
    let hang = test.path("fprintd-hang");
    write(&hang, "")?;
    test.test("fingerprintProbe")?;
    test.wait_for(|_| {
        Ok(test.path("fprintd-pid").exists() && on(&test.fingerprint()?, "probeRunning")?)
    })?;
    let started = Instant::now();
    test.wait_for(|_| Ok(!on(&test.fingerprint()?, "probeRunning")?))?;
    ensure!(
        started.elapsed() < Duration::from_millis(4500),
        "the probe deadline stops fprintd-list: {:?}",
        started.elapsed()
    );
    test.wait_for(|_| Ok(!alive("fprintd-pid")?))?;
    ensure!(
        num(&test.fingerprint()?, "probing")? == 1.0,
        "a cut-off probe is unknown"
    );
    unlink(&hang)?;
    test.test("fingerprintProbe")?;
    test.wait_for(|_| {
        let state = test.fingerprint()?;
        Ok(!on(&state, "probeRunning")? && num(&state, "probing")? == 0.0)
    })?;
    unlink(&output)?;
    println!(
        "PASS: a hung getent and fprintd-list end at their deadlines with their children; the name stays, the fingerprint is unknown, and later probes run"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The real Service.qml still has every pattern the runtime patches (so
    /// `--fast` sees the drift the full suite would), and the patched copy
    /// reaches nothing of the session: no session lock, PAM, idle monitor,
    /// layer shell, host PAM file or Hyprland IPC for the display watch.
    #[test]
    fn service_patch() {
        let real = read(&app::plugin_root().join("Service.qml")).unwrap();
        let patched = patch_service(&real, Path::new("/tmp/pam")).unwrap();
        for real_only in [
            "import Quickshell.Wayland",
            "WlSessionLock",
            "PanelWindow",
            "WlrLayer",
            "ExclusionMode",
            "/etc/pam.d/",
            "hyprlandSession ? Hyprland : null",
        ] {
            assert!(!patched.contains(real_only), "{real_only} is left");
        }
        for mocked in ["PamContext {", "IdleMonitor {", "LockView {"] {
            assert_eq!(
                patched.matches(mocked).count(),
                patched.matches(&format!("Mock.{mocked}")).count(),
                "a {mocked} outside the mocks"
            );
        }
        assert_eq!(patched.matches("Mock.PamContext {").count(), 2);
        assert_eq!(patched.matches("Mock.SessionLock {").count(), 1);
        let drifted = patch_service(
            &real.replace("  PanelWindow {", "  Window {"),
            Path::new("/tmp/pam"),
        );
        assert!(drifted.unwrap_err().contains("PanelWindow"));
    }
}
