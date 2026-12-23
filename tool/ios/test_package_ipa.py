"""回归测试：python3 -m unittest tool.ios.test_package_ipa"""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import BadZipFile, ZipFile

from tool.ios.package_ipa import package, verify


class PackageTest(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.app = root / "build folder" / "Runner.app"
        self.app.mkdir(parents=True)
        self.runner = self.app / "Runner"
        self.runner.write_bytes(b"executable")
        self.runner.chmod(0o755)
        (self.app / "empty").mkdir()
        (self.app / "current").symlink_to("empty")
        (self.app / "asset link").symlink_to("Runner")
        self.ipa = root / "output" / "example.ipa"

    def test_round_trip_and_rebuild(self):
        extra = self.app / "old.dat"
        extra.write_bytes(b"old")
        package(self.app, self.ipa)
        extra.unlink()
        package(self.app, self.ipa)
        with ZipFile(self.ipa) as z:
            self.assertIsNone(z.testzip())
            self.assertEqual(z.getinfo("Payload/").external_attr >> 16, 0o40755)
            self.assertEqual(set(z.namelist()), {
                "Payload/", "Payload/Runner.app/", "Payload/Runner.app/Runner",
                "Payload/Runner.app/empty/", "Payload/Runner.app/current",
                "Payload/Runner.app/asset link",
            })
            self.assertEqual(z.read("Payload/Runner.app/asset link"), b"Runner")
            self.assertEqual(z.read("Payload/Runner.app/current"), b"empty")
            self.assertEqual(z.getinfo("Payload/Runner.app/Runner").external_attr >> 16, 0o100755)

    @patch("tool.ios.package_ipa.shutil.which", return_value=None)
    def test_system_zip_rejects_mismatched_files(self, _):
        package(self.app, self.ipa)
        self.runner.chmod(0o644)
        with self.assertRaises(BadZipFile):
            verify(self.app, self.ipa)
        self.runner.chmod(0o755)
        self.runner.write_bytes(b"altered")
        with self.assertRaises(BadZipFile):
            verify(self.app, self.ipa)

    def test_failed_compression_preserves_previous_ipa(self):
        self.ipa.parent.mkdir()
        self.ipa.write_bytes(b"previous")
        failure = subprocess.CalledProcessError(1, "zip")
        with patch("tool.ios.package_ipa.subprocess.run", side_effect=failure):
            with self.assertRaises(subprocess.CalledProcessError):
                package(self.app, self.ipa)
        self.assertEqual(self.ipa.read_bytes(), b"previous")


if __name__ == "__main__":
    unittest.main()
