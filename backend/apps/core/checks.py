"""Offline deployment checks. Never call a provider, mutate data or print credentials."""
import json
import os
from pathlib import Path

from django.conf import settings
from django.core.checks import Error, Tags, register


def _public_host(value):
    host = value.lower().strip()
    return (
        "." in host and host[-1].isalpha() and not host.startswith(".")
        and all(part and part.replace("-", "").isalnum() for part in host.split("."))
        and not host.endswith((".localhost", ".local", ".test", ".invalid", ".internal", ".example"))
        and host not in {"example.com", "example.net", "example.org"}
    )


def _firebase_configured():
    try:
        config = json.loads(Path(os.environ.get("FIREBASE_CREDENTIALS_PATH", "")).read_text(encoding="utf-8"))
        return (isinstance(config, dict) and config.get("type") == "service_account"
                and all(config.get(k) for k in ("client_email", "private_key", "project_id")))
    except (OSError, ValueError):
        return False


@register(Tags.security, deploy=True)
def release_checks(app_configs=None, **kwargs):
    from apps.accounts.public import policy_details
    from apps.workers.payout_banks import live_verification_configured

    issues = []

    def require(ok, number, message):
        if not ok:
            issues.append(Error(message, id=f"airway.E{number:03d}"))

    require(getattr(settings, "AIRWAY_PRODUCTION", False) and not settings.DEBUG,
            1, "Set AIRWAY_ENV=production and DJANGO_DEBUG=False.")
    require(settings.ALLOWED_HOSTS and all(map(_public_host, settings.ALLOWED_HOSTS)),
            2, "Set DJANGO_ALLOWED_HOSTS to explicit public DNS names.")
    require(settings.SECURE_SSL_REDIRECT and settings.SESSION_COOKIE_SECURE and settings.CSRF_COOKIE_SECURE,
            3, "Require HTTPS and secure session and CSRF cookies.")
    require(settings.DATABASES["default"]["ENGINE"].endswith("postgresql"),
            4, "Use PostgreSQL for booking and payout row locks.")
    require(settings.RAZORPAY_KEY_ID.startswith("rzp_live_") and
            all(v and "dummy" not in v.lower() for v in (
                settings.RAZORPAY_KEY_SECRET, getattr(settings, "RAZORPAY_WEBHOOK_SECRET", ""),
            )), 5, "Configure live Razorpay client credentials and a webhook secret.")
    require(_firebase_configured(), 6, "Provide a private Firebase service account via FIREBASE_CREDENTIALS_PATH.")
    require(os.environ.get("GEOAPIFY_API_KEY", "").strip(), 7, "Configure address search and reverse lookup.")
    require(policy_details()["approved"], 8, "Review the privacy and deletion pages, contact, operator and retention notice.")
    require(not settings.WORKER_BANK_DEMO and live_verification_configured(),
            9, "Connect a live beneficiary verification provider and disable demo banks before public launch.")
    cache_url = os.environ.get("AIRWAY_CACHE_URL", "")
    require(settings.CACHES["default"]["BACKEND"].endswith("RedisCache")
            and cache_url.startswith(("redis://", "rediss://"))
            and cache_url not in (getattr(settings, "CELERY_BROKER_URL", ""),
                                  getattr(settings, "CELERY_RESULT_BACKEND", "")),
            10, "Use a separate Redis database for shared API throttling via AIRWAY_CACHE_URL.")
    require(getattr(settings, "ORDER_ADVANCE_PERCENTAGE", None) == 30,
            11, "Expected the approved 30% advance policy.")
    return issues
