"""Recover a local backend/.env with pasted 'More points' notes or a leading BOM.

Run with --apply to back up the original and install the validated file.
Identical literal assignments are collapsed. For different values, review the
original file locally, then pass --keep NAME:LINE for each conflict.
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


def _assignments(text, start, keep):
    """Track complete dotenv bindings, including multiline quoted values."""
    bindings = []
    groups = {}
    for binding in parse_stream(io.StringIO(text)):
        key = binding.key
        raw = binding.original.string
        # dotenv includes any preceding blank lines in the next binding.
        leading = raw[:len(raw) - len(raw.lstrip())]
        number = start + binding.original.line + len(re.findall(r"\r\n?|\n", leading))
        if binding.error or (key is not None and (
            not NAME.fullmatch(key) or binding.value is None
        )):
            raise UnsafeFile(f"Check the assignment near original line {number}.")
        if key is not None:
            if key == "AIRWAY_ENV" and binding.value.strip().lower() == "production":
                raise UnsafeFile("Local development only. Production setting detected.")
            groups.setdefault(key, {})[number] = binding.value
        bindings.append((key, number, raw))

    chosen = {}
    conflicts = []
    for key, rows in groups.items():
        if len(rows) == 1:
            continue
        if key in keep:
            if keep[key] not in rows:
                raise UnsafeFile(f"Selected line does not match {key}. Check the original file.")
            chosen[key] = keep[key]
        # Two identical expressions may resolve differently if a referenced
        # setting changes between assignments. Require an explicit choice.
        elif len(set(rows.values())) == 1 and "$" not in next(iter(rows.values())):
            chosen[key] = next(iter(rows))
        else:
            conflicts.append(f"{key} (lines {', '.join(map(str, rows))})")
    if conflicts:
        raise UnsafeFile("Review duplicate settings locally: " + ", ".join(conflicts)
                         + ". Use --keep NAME:LINE for each setting. Never share values.")
    if keep.keys() - chosen.keys():
        raise UnsafeFile("Only use --keep for a duplicate setting in the original file.")

    result = []
    values = {}
    removed = []
    for key, number, raw in bindings:
        if key in chosen and number != chosen[key]:
            removed.append(number)
            continue
        if key is not None:
            values[key] = groups[key][number]
        result.append(raw)
    return "".join(result), values, removed


def recover(raw, keep=None):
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
    text, values, removed = _assignments("".join(lines[start:]), start, keep or {})

    missing = [name for name in REQUIRED if not values.get(name, "").strip()]
    if missing:
        raise UnsafeFile("Restore missing settings from local history: " + ", ".join(missing))
    for source in (values, os.environ):
        if source.get("AIRWAY_ENV", "").strip().lower() == "production":
            raise UnsafeFile("Local development only. Production setting detected.")
        if (source.get("DB_HOST", "127.0.0.1") not in {"127.0.0.1", "localhost"}
                or source.get("DB_PORT", "5434") != "5434"):
            raise UnsafeFile("Check local DB_HOST and DB_PORT. Expected localhost port 5434.")
    return text.encode("utf-8"), start, removed


def repair(path, apply=False, keep=None):
    if path.is_symlink() or not path.is_file():
        raise UnsafeFile("Expected a regular backend/.env. Check local history.")
    original = path.read_bytes()
    candidate, skipped, removed = recover(original, keep)
    summary = f"Notes lines skipped: {skipped}."
    if removed:
        summary += " Duplicate assignment lines removed: " + ", ".join(map(str, removed)) + "."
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
            return f"Valid recovery found. {summary} Use --apply to save."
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
        return f"Repaired backend/.env. {summary} Backup: {Path(backup.name).name}"
    finally:
        target.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--keep", action="append", default=[], metavar="NAME:LINE",
                        help="Keep one specific duplicate by original line. Repeat per setting.")
    args = parser.parse_args()
    keep = {}
    for selection in args.keep:
        key, _, number = selection.partition(":")
        if not NAME.fullmatch(key) or not re.fullmatch(r"[1-9][0-9]{0,8}", number) or key in keep:
            parser.error("Use --keep NAME:LINE once per setting, with a line number only.")
        keep[key] = int(number)
    try:
        print(repair(Path(__file__).resolve().with_name(".env"), args.apply, keep))
    except UnsafeFile as exc:
        raise SystemExit(f"STOP. No changes. {exc}") from None
    except OSError:
        raise SystemExit("STOP. Check local file permissions and free space.") from None


if __name__ == "__main__":
    main()
