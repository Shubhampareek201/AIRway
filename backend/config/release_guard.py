"""Reject known development-only switches before serving production traffic."""
from pathlib import Path

from django.core.exceptions import ImproperlyConfigured


def check_production_settings(*, debug, demo_banks, key_id, key_secret, webhook_secret,
                              private_root, public_roots):
    if debug or demo_banks:
        raise ImproperlyConfigured("Disable debugging and demo banks in production.")
    if key_id and not key_id.startswith("rzp_live_"):
        raise ImproperlyConfigured("A test gateway key cannot be used in production.")
    if any("dummy" in value.lower() for value in (key_secret, webhook_secret)):
        raise ImproperlyConfigured("Remove demo payment credentials in production.")
    private = Path(private_root).resolve()
    for root in public_roots:
        public = Path(root).resolve()
        if private.is_relative_to(public) or public.is_relative_to(private):
            raise ImproperlyConfigured("Private uploads must be separate from media and static files.")
