"""Recover a local backend/.env with pasted 'More points' notes or a leading BOM.

Run with --apply to back up the original and install the validated file.
Never load Django, start a container, change a database or print setting values.
"""
import argparse
import io
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile

from dotenv.parser import parse_stream


REQUIRED = ("DJANGO_SECRET_KEY", "POSTGRES_DB", "POSTGRES_USER", "POSTGRES_PASSWORD")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


class UnsafeFile(Exception):
    pass


def recover(raw):
    try:
        lines = raw.decode("utf-8-sig").splitlines(keepends=True)
    except UnicodeDecodeError:
        raise UnsafeFile("Expected UTF-8. Check local file history.") from None
    if not lines or b"\0" in raw:
        raise UnsafeFile("Empty or unsupported file. Check local file history.")

    # Never skip a potential assignment. Only discard a recognized notes prefix
    # before the first '='. Keep an exact byte copy in the backup.
    start = 0
    if lines[0].replace("\ufeff", "").strip() == "More points":
        while start < len(lines) and "=" not in lines[start]:
            start += 1
        if start == len(lines):
            raise UnsafeFile("No assignments found. Restore backend/.env from local history.")
        lines[start] = lines[start].lstrip("\ufeff")
    text = "".join(lines[start:])
    values = {}
    for binding in parse_stream(io.StringIO(text)):
        key = binding.key
        number = start + binding.original.line
        if binding.error or (key is not None and (
            not NAME.fullmatch(key) or binding.value is None
        )):
            raise UnsafeFile(f"Check the assignment near original line {number}.")
        if key is not None:
            if key in values:
                raise UnsafeFile(f"Duplicate assignment near original line {number}.")
            values[key] = binding.value

    missing = [name for name in REQUIRED if not values.get(name, "").strip()]
    if missing:
        raise UnsafeFile("Restore missing settings from local history: " + ", ".join(missing))
    for source in (values, os.environ):
        if source.get("AIRWAY_ENV", "").strip().lower() == "production":
            raise UnsafeFile("Local development only. Production setting detected.")
        if (source.get("DB_HOST", "127.0.0.1") not in {"127.0.0.1", "localhost"}
                or source.get("DB_PORT", "5434") != "5434"):
            raise UnsafeFile("Check local DB_HOST and DB_PORT. Expected localhost port 5434.")
    return text.encode("utf-8"), start


def repair(path, apply=False):
    if path.is_symlink() or not path.is_file():
        raise UnsafeFile("Expected a regular backend/.env. Check local history.")
    original = path.read_bytes()
    candidate, skipped = recover(original)
    # Validate against Compose before replacing anything. Suppress diagnostics
    # because Compose can include the offending line with a secret in it.
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".env.check-", delete=False) as tmp:
        target = Path(tmp.name)
    try:
        target.write_bytes(candidate)
        try:
            subprocess.run(
                ["docker", "compose", "--env-file", str(target), "-f", "docker-compose.yml",
                 "config", "--quiet"],
                cwd=path.parent, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                check=True, timeout=30,
            )
        except (OSError, subprocess.SubprocessError):
            raise UnsafeFile("Compose validation failed. Check Docker Compose and local file history.") from None
        if original == candidate:
            return "OK. Local settings already parse. No changes."
        if not apply:
            return f"Valid recovery found. Notes lines skipped: {skipped}. Use --apply to save."
        if path.is_symlink() or path.read_bytes() != original:
            raise UnsafeFile("The file changed during validation. Retry.")
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".env.before-repair-",
                                         suffix=".backup", delete=False) as backup:
            backup.write(original)
            backup.flush()
            os.fsync(backup.fileno())
        if Path(backup.name).read_bytes() != original:
            raise UnsafeFile("Could not verify the backup.")
        target.chmod(stat.S_IMODE(path.stat().st_mode) & 0o600)
        if path.is_symlink() or path.read_bytes() != original:
            raise UnsafeFile("The file changed during backup. Retry.")
        target.replace(path)
        return f"Repaired backend/.env. Notes lines skipped: {skipped}. Backup: {Path(backup.name).name}"
    finally:
        target.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    try:
        print(repair(Path(__file__).resolve().with_name(".env"), args.apply))
    except UnsafeFile as exc:
        raise SystemExit(f"STOP. No changes. {exc}") from None
    except OSError:
        raise SystemExit("STOP. Check local file permissions and free space.") from None


if __name__ == "__main__":
    main()
