"""Resolve only AIRway's two supported Render Secret File names."""
import json
import logging
from pathlib import Path

from firebase_admin import credentials


def firebase_file(directory=Path("/etc/secrets")):
    for name in ("firebase-admin.json", "FIREBASE_CREDENTIALS_PATH"):
        path = directory / name
        if not path.is_file():
            continue
        try:
            info = json.loads(path.read_text(encoding="utf-8-sig"))
            if (not isinstance(info, dict) or info.get("type") != "service_account"
                    or info.get("project_id") != "airway-acdaf"):
                raise ValueError
            # Validate the key locally. No account lookups and no secret values in logs.
            credentials.Certificate(info)
        except (OSError, ValueError, TypeError, KeyError, AttributeError):
            logging.getLogger(__name__).warning("Invalid AIRway Firebase Admin secret file.")
            continue
        return str(path)
    return ""
