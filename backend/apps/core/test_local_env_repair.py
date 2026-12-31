"""Only use temporary files, with a stub for Docker Compose validation."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from repair_local_env import UnsafeFile, repair


SETTINGS = (
    b"DJANGO_SECRET_KEY='local=fake'\r\nPOSTGRES_DB=example\r\n"
    b"POSTGRES_USER=example\r\nPOSTGRES_PASSWORD=fake-password\r\n"
    b'OTHER="multi\r\nline"\r\n'
)
NOTES = "More points\ufeff\r\n".encode() + b"unrelated text\r\n" * 14


@patch.dict(os.environ, {}, clear=True)
@patch("repair_local_env.subprocess.run")
class LocalRecoveryTest(TestCase):
    def setUp(self):
        root = TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = Path(root.name) / ".env"

    def test_recovery_and_repeat(self, compose):
        raw = NOTES + b"\xef\xbb\xbf" + SETTINGS
        self.path.write_bytes(raw)
        self.assertIn("15", repair(self.path))
        self.assertEqual(self.path.read_bytes(), raw)
        message = repair(self.path, apply=True)
        self.assertNotIn("fake-password", message)
        self.assertEqual(self.path.read_bytes(), SETTINGS)
        self.assertIn("No changes", repair(self.path, apply=True))
        self.assertEqual([p.read_bytes() for p in self.path.parent.glob("*.backup")], [raw])
        self.assertIn("--env-file", compose.call_args.args[0])
        self.assertEqual(compose.call_args.args[0][-2:], ["config", "--quiet"])

    def test_incomplete_or_ambiguous_files_remain_intact(self, compose):
        for raw in (NOTES, NOTES + b"POSTGRES_DB=demo", b"random text\r\n" + SETTINGS,
                    SETTINGS + b"POSTGRES_USER=second", NOTES + SETTINGS + b"DB_HOST=remote",
                    SETTINGS + b"AIRWAY_ENV=production", SETTINGS + b"broken text\r\n"):
            self.path.write_bytes(raw)
            with self.assertRaises(UnsafeFile) as caught:
                repair(self.path, apply=True)
            self.assertNotIn("fake-password", str(caught.exception))
            self.assertEqual(self.path.read_bytes(), raw)
        compose.assert_not_called()

    def test_compose_failure_cannot_replace_or_print_original(self, compose):
        raw = NOTES + SETTINGS
        self.path.write_bytes(raw)
        compose.side_effect = subprocess.CalledProcessError(1, "fake-password")
        with self.assertRaises(UnsafeFile) as caught:
            repair(self.path, apply=True)
        self.assertNotIn("fake-password", str(caught.exception))
        self.assertEqual(self.path.read_bytes(), raw)
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])

    def test_edits_during_check_are_preserved(self, compose):
        self.path.write_bytes(NOTES + SETTINGS)
        compose.side_effect = lambda *args, **kwargs: self.path.write_bytes(b"new file")
        with self.assertRaises(UnsafeFile):
            repair(self.path, apply=True)
        self.assertEqual(self.path.read_bytes(), b"new file")
