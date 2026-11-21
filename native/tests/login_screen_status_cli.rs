//! `studio login-screen status` as Studio runs it: one JSON line on stdout
//! and the exit status, with a cleared environment and a fake system root
//! (`FOAMY_LOCK_SYSTEM_ROOT`), so the real `/etc` and `/usr` are never read.

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::{Value, json};

const HASH: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

struct System(PathBuf);

impl System {
    fn new(tag: &str) -> System {
        let path =
            std::env::temp_dir().join(format!("foamy-lock-login-cli-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(path.join("plugin")).unwrap();
        fs::write(path.join("plugin/LockView.qml"), "").unwrap();
        System(path)
    }

    fn root(&self) -> PathBuf {
        self.0.join("root")
    }

    fn file(&self, rel: &str, text: &str) -> PathBuf {
        let path = self.root().join(rel);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, text).unwrap();
        path
    }

    /// SDDM enabled, its greeter installed and Omarchy's theme selected.
    fn sddm(&self) {
        let unit = self
            .root()
            .join("etc/systemd/system/display-manager.service");
        fs::create_dir_all(unit.parent().unwrap()).unwrap();
        symlink("/usr/lib/systemd/system/sddm.service", unit).unwrap();
        let greeter = self.file("usr/bin/sddm-greeter-qt6", "");
        fs::set_permissions(greeter, fs::Permissions::from_mode(0o755)).unwrap();
        self.file(
            "etc/sddm.conf.d/10-theme.conf",
            "[Theme]\nCurrent=omarchy\n",
        );
    }

    fn theme(&self) {
        self.theme_in("usr/share/sddm/themes/foamy-lock");
    }

    fn theme_in(&self, dir: &str) {
        self.file(&format!("{dir}/Main.qml"), "Item {}\n");
        self.file(&format!("{dir}/kit/FoamyStyle.qml"), "QtObject {}\n");
        let manifest = json!({"version": 1, "plugin": "1.4.1", "hash": HASH,
            "files": [{"name": "Main.qml", "size": 8, "sha256": HASH},
                      {"name": "kit/FoamyStyle.qml", "size": 12, "sha256": HASH}]});
        self.file(&format!("{dir}/manifest.json"), &manifest.to_string());
    }

    fn run(&self, args: &[&str], root: &Path) -> (Value, i32) {
        let output = Command::new(env!("CARGO_BIN_EXE_foamy-lock-helper"))
            .args(args)
            .env_clear()
            .env("HOME", self.0.join("home"))
            .env("PATH", self.0.join("bin"))
            .env("FOAMY_LOCK_PLUGIN_DIR", self.0.join("plugin"))
            .env("FOAMY_LOCK_SYSTEM_ROOT", root)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .output()
            .unwrap();
        let text = String::from_utf8(output.stdout).unwrap();
        assert_eq!(text.matches('\n').count(), 1, "one line: {text:?}");
        (
            serde_json::from_str(&text).unwrap(),
            output.status.code().unwrap(),
        )
    }

    fn status(&self) -> (Value, i32) {
        self.run(&["studio", "login-screen", "status"], &self.root())
    }
}

impl Drop for System {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn status_follows_the_fake_system() {
    let system = System::new("states");
    fs::create_dir_all(system.root()).unwrap();
    assert_eq!(
        system.status(),
        (
            json!({"ok": true, "state": "unavailable", "reason": "not-sddm", "theme": "",
                   "themeSetIn": null, "themeDir": "/usr/share/sddm/themes", "autologin": false,
                   "installed": null, "managed": {"theme": false, "dropin": false}}),
            0
        )
    );
    system.sddm();
    system.file(
        "etc/sddm.conf.d/autologin.conf",
        "[Autologin]\nUser=me\nSession=omarchy.desktop\n",
    );
    assert_eq!(
        system.status(),
        (
            json!({"ok": true, "state": "not-installed", "theme": "omarchy",
                   "themeSetIn": "/etc/sddm.conf.d/10-theme.conf",
                   "themeDir": "/usr/share/sddm/themes", "autologin": true, "installed": null,
                   "managed": {"theme": false, "dropin": false}}),
            0
        )
    );
    system.theme();
    system.file(
        "etc/sddm.conf.d/50-foamy-lock.conf",
        "[Theme]\nCurrent=foamy-lock\n",
    );
    assert_eq!(
        system.status(),
        (
            json!({"ok": true, "state": "installed", "theme": "foamy-lock",
                   "themeSetIn": "/etc/sddm.conf.d/50-foamy-lock.conf",
                   "themeDir": "/usr/share/sddm/themes", "autologin": true,
                   "installed": {"plugin": "1.4.1", "hash": HASH},
                   "managed": {"theme": true, "dropin": false}}),
            0
        )
    );
}
