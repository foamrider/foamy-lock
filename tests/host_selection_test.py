"""Check the Lock harness's release label and exact selected shell."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SELECTOR = Path(__file__).parent / "harness/select_host.py"


class HostSelection(unittest.TestCase):
    def test_installed_and_extracted(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            installed = base / "usr/share/omarchy/shell"
            old = base / "old/usr/share/omarchy/shell"
            new = base / "new/usr/share/omarchy/shell"
            for shell in (installed, old, new):
                (shell / "Ui").mkdir(parents=True)
                (shell / "Commons").mkdir()
            desc = base / "var/lib/pacman/local/omarchy-4.6.0-1/desc"
            desc.parent.mkdir(parents=True)
            desc.write_text("%NAME%\nomarchy\n\n%VERSION%\n4.6.0-1\n")
            for shell, version in ((old, "4.5"), (new, "4.6")):
                (shell.parents[3] / ".PKGINFO").write_text(f"pkgname = omarchy\npkgver = {version}.0-1\n")

            cases = [
                ({}, "auto", "4.6", installed),
                ({"FOAMY_HOST_45": old, "FOAMY_HOST_46": new}, "auto", "4.5", old),
                ({"FOAMY_HOST_46": new}, "4.6", "4.6", new),
                ({"FOAMY_HOST_46": new}, "installed", "4.6", installed),
                ({"OMARCHY_TEST_ROOT": new.parent, "FOAMY_HOST_45": old}, "auto", "4.6", new),
                ({"OMARCHY_SHELL_PATH": old}, "4.5", "4.5", old),
                ({"FOAMY_HOST_46": old}, "4.6", None, None),
                ({}, "4.5", None, None),
            ]
            for kit in dict.fromkeys([None, os.environ.get("FOAMY_KIT")]):
                for overrides, choice, version, shell in cases:
                    with self.subTest(kit=kit, overrides=overrides, choice=choice):
                        env = {"HOME": tmp, "FOAMY_PACKAGE_ROOT": tmp, **overrides}
                        if kit:
                            env["FOAMY_KIT"] = kit
                        result = subprocess.run(
                            [sys.executable, "-I", "-B", SELECTOR, choice],
                            env=env,
                            capture_output=True,
                            text=True,
                            timeout=10,
                        )
                        if version:
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertEqual(json.loads(result.stdout), [version, str(shell)])
                        else:
                            self.assertNotEqual(result.returncode, 0)
                            self.assertIn(choice, result.stderr)


if __name__ == "__main__":
    unittest.main(defaultTest=HostSelection.__name__)
