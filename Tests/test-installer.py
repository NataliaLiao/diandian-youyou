#!/usr/bin/env python3
"""Offline install/update regression tests. Never touches the real application or login."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
NAME = "点点与悠悠.app"


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="petduo-installer-test-")
        self.root = Path(self.tmp.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        self.release = self.root / "release"
        for folder in (self.home, self.bin, self.release):
            folder.mkdir()
        self.env = dict(os.environ, HOME=str(self.home), PATH=f"{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin",
                        FIXTURE=str(self.release), PETDUO_NO_OPEN="1", TMPDIR=str(self.root))
        self.env.pop("GH_TOKEN", None)
        self.env.pop("GITHUB_TOKEN", None)
        for key in ("PETDUO_APP_DIR", "PETDUO_CONFIG_DIR", "PETDUO_BIN_DIR"):
            self.env.pop(key, None)
        # Never let an app in /Applications take precedence over our fixture.
        self.env["PETDUO_APP_DIR"] = str(self.home / "Applications")
        self.command("gh", "#!/bin/bash\necho 'Installer must not require gh' >&2\nexit 99\n")
        self.command("curl", '''#!/bin/bash
set -e
[[ "$1" == -q ]] || exit 90
if [[ "${DOWNLOAD_FAIL:-0}" == 1 ]]; then exit 22; fi
url=""; dest=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) dest="$2"; shift 2;;
    --write-out|--proto|--proto-redir|--connect-timeout|--max-time) shift 2;;
    --fail|--silent|--show-error|--location|-q) shift;;
    https://*) url="$1";shift;;
    *) exit 91;;
  esac
done
case "$url" in
  https://github.com/NataliaLiao/diandian-youyou/releases/latest)
    printf '%s' "${LATEST_URL:-https://github.com/NataliaLiao/diandian-youyou/releases/tag/v1.0.0}" ;;
  https://github.com/NataliaLiao/diandian-youyou/releases/download/v1.0.0/*)
    cp "$FIXTURE/${url##*/}" "$dest" ;;
  *) exit 92;;
esac
''')
        self.command("pgrep", "#!/bin/bash\nexit 1\n")
        self.command("mv", '''#!/bin/bash
if [[ "${FAIL_REPLACE:-0}" == 1 && "$1" == */next.app ]]; then exit 1; fi
exec /bin/mv "$@"
''')
        self.app = self.root / "source" / NAME
        (self.app / "Contents/MacOS").mkdir(parents=True)
        shutil.copy("/usr/bin/true", self.app / "Contents/MacOS/PetDuo")
        self.write_info("1.0.0")
        self.pack()

    def tearDown(self):
        self.tmp.cleanup()

    def command(self, name, text):
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def write_info(self, version):
        with (self.app / "Contents/Info.plist").open("wb") as f:
            plistlib.dump(dict(CFBundleIdentifier="com.petduo.macos", CFBundleExecutable="PetDuo",
                              CFBundlePackageType="APPL", CFBundleVersion="1",
                              CFBundleShortVersionString=version), f)

    def pack(self):
        subprocess.run(["codesign", "--force", "--sign", "-", str(self.app)], check=True, capture_output=True)
        archive = self.release / "PetDuo-macOS-universal.zip"
        archive.unlink(missing_ok=True)
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(self.app), str(archive)], check=True)
        shutil.copy2(ROOT / "scripts/install.sh", self.release / "install.sh")
        self.checksums()

    def checksums(self):
        names = ("PetDuo-macOS-universal.zip", "install.sh")
        (self.release / "SHA256SUMS.txt").write_text("".join(
            f"{hashlib.sha256((self.release / name).read_bytes()).hexdigest()}  {name}\n" for name in names))

    @property
    def destination(self):
        return self.home / "Applications" / NAME

    def run_installer(self, mode="install", success=True):
        result = subprocess.run(["/bin/bash", str(ROOT / "scripts/install.sh"), mode],
                                env=self.env, capture_output=True, text=True)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def seed_old(self):
        self.write_info("0.9.0")
        self.destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(self.app, self.destination)
        (self.destination / "old-marker").write_text("keep old on failure")

    def test_install_and_cli_version_and_noop_update(self):
        self.run_installer()
        self.assertTrue(self.destination.is_dir())
        wrapper = self.home / ".local/bin/petduo"
        result = subprocess.run([str(wrapper), "version"], env=self.env, capture_output=True, text=True)
        self.assertEqual(result.stdout.strip(), "1.0.0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.home / ".config/petduo/config.env").exists())
        self.assertEqual((self.home / ".config/petduo").stat().st_mode & 0o777, 0o700)
        self.assertIn("已是最新版本", self.run_installer("update").stdout)
        self.assertEqual(list(self.root.glob("petduo-download.*")), [])

    def test_update_preserves_existing_preferences(self):
        self.seed_old()
        pref = self.home / "Library/Preferences/com.petduo.macos.plist"
        pref.parent.mkdir(parents=True)
        pref.write_bytes(b"user pairing data")
        self.run_installer("update")
        self.assertFalse((self.destination / "old-marker").exists())
        self.assertEqual(pref.read_bytes(), b"user pairing data")

    def test_bad_checksum_preserves_old(self):
        self.seed_old()
        with (self.release / "PetDuo-macOS-universal.zip").open("ab") as f:
            f.write(b"corruption")
        self.run_installer("update", success=False)
        self.assertTrue((self.destination / "old-marker").exists())

    def test_failed_replace_rolls_back(self):
        self.seed_old()
        self.env["FAIL_REPLACE"] = "1"
        self.run_installer("update", success=False)
        self.assertTrue((self.destination / "old-marker").exists())
        self.assertEqual(list(self.destination.parent.glob(".petduo-update.*")), [])

    def test_network_failure_leaves_old_untouched(self):
        self.seed_old()
        self.env["DOWNLOAD_FAIL"] = "1"
        self.run_installer("update", success=False)
        self.assertTrue((self.destination / "old-marker").exists())

    def test_untrusted_latest_redirect_is_rejected(self):
        self.seed_old()
        self.env["LATEST_URL"] = "https://example.invalid/releases/tag/v1.0.0"
        self.run_installer("update", success=False)
        self.assertTrue((self.destination / "old-marker").exists())

    def test_invalid_release_tag_is_rejected(self):
        self.env["LATEST_URL"] = "https://github.com/NataliaLiao/diandian-youyou/releases/tag/main"
        self.run_installer(success=False)
        self.assertFalse(self.destination.exists())

    def test_wrong_version_is_rejected(self):
        self.seed_old()
        self.write_info("2.0.0")
        self.pack()
        self.run_installer("update", success=False)
        self.assertTrue((self.destination / "old-marker").exists())

    def test_symlink_destination_is_rejected(self):
        self.destination.parent.mkdir(parents=True)
        self.destination.symlink_to(self.app)
        self.run_installer(success=False)
        self.assertTrue(self.destination.is_symlink())


if __name__ == "__main__":
    unittest.main(verbosity=2)
