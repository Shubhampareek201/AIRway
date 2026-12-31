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

    def test_same_literal_at_line_72_is_safe_with_notes_and_blank_lines(self, compose):
        raw = NOTES + SETTINGS + 50 * b"\r\n" + b"POSTGRES_PASSWORD='fake-password' # repeated\r\n"
        self.path.write_bytes(raw)
        self.assertIn("72", repair(self.path))
        self.assertEqual(self.path.read_bytes(), raw)
        result = repair(self.path, apply=True)
        self.assertIn("72", result)
        self.assertNotIn("fake-password", result)
        self.assertEqual(self.path.read_bytes().rstrip(), SETTINGS.rstrip())
        self.assertEqual([p.read_bytes() for p in self.path.parent.glob("*.backup")], [raw])
        self.assertIn("No changes", repair(self.path, apply=True))

    def test_conflicts_report_all_original_lines_without_values(self, compose):
        raw = NOTES + SETTINGS + 50 * b"\r\n" + b"POSTGRES_PASSWORD=other-secret\r\nPOSTGRES_USER=new-user"
        self.path.write_bytes(raw)
        with self.assertRaises(UnsafeFile) as caught:
            repair(self.path, apply=True)
        message = str(caught.exception)
        self.assertIn("POSTGRES_PASSWORD (lines 19, 72)", message)
        self.assertIn("POSTGRES_USER (lines 18, 73)", message)
        for value in ("fake-password", "other-secret", "new-user"):
            self.assertNotIn(value, message)
        self.assertEqual(self.path.read_bytes(), raw)
        compose.assert_not_called()
        result = repair(self.path, apply=True, keep={"POSTGRES_PASSWORD": 19, "POSTGRES_USER": 73})
        self.assertNotIn("other-secret", result)
        self.assertIn(b"POSTGRES_USER=new-user", self.path.read_bytes())
        self.assertIn(b"POSTGRES_PASSWORD=fake-password", self.path.read_bytes())
        self.assertNotIn(b"other-secret", self.path.read_bytes())
        self.assertNotIn(b"POSTGRES_USER=example", self.path.read_bytes())

    def test_no_guessing_or_silent_fallback_on_invalid_keep(self, compose):
        for tail, keep in [
            (b"OTHER=changed", {"OTHER": 6}),  # continuation of quoted value
            (b"OTHER=changed", {"UNKNOWN": 7, "OTHER": 7}),
            (b"OTHER=changed", {"POSTGRES_USER": 3, "OTHER": 7}),
            (b"REF=$OTHER\r\nREF=$OTHER\r\n", {}),
            (b"AIRWAY_ENV=production\r\nAIRWAY_ENV=dev", {"AIRWAY_ENV": 8}),
        ]:
            self.path.write_bytes(SETTINGS + tail)
            with self.assertRaises(UnsafeFile):
                repair(self.path, apply=True, keep=keep)
            self.assertEqual(self.path.read_bytes(), SETTINGS + tail)
        compose.assert_not_called()

    def test_multiline_original_assignment_is_removed_as_a_unit(self, compose):
        self.path.write_bytes(SETTINGS + b"# Keep this comment\r\nOTHER=revised\r\n")
        repair(self.path, apply=True, keep={"OTHER": 8})
        self.assertEqual(self.path.read_bytes(), SETTINGS.split(b"OTHER=")[0] +
                         b"# Keep this comment\r\nOTHER=revised\r\n")
