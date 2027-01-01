"""Isolated, internet-facing test deployment. Never load for local or live data."""
import json
import os
import re

from django.core.exceptions import ImproperlyConfigured

from .settings import *  # noqa: F403

if (os.environ.get("AIRWAY_ENV") != "pilot" or DEBUG or
        DATABASES["default"]["NAME"] != "airway_pilot" or
        DATABASES["default"]["USER"] != "airway_pilot" or
        not os.environ.get("DB_HOST")):
    raise ImproperlyConfigured("Cloud tests require a dedicated airway_pilot database and DEBUG off.")

host = os.environ.get("RENDER_EXTERNAL_HOSTNAME", "")
if not re.fullmatch(r"[a-z0-9][a-z0-9-]*\.onrender\.com", host):
    raise ImproperlyConfigured("Expected the Render service hostname.")
if len(SECRET_KEY) < 40:
    raise ImproperlyConfigured("Generate a fresh Django secret for cloud testing.")

AIRWAY_PILOT = True
ALLOWED_HOSTS = [host]
CSRF_TRUSTED_ORIGINS = [f"https://{host}"]
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
SECURE_SSL_REDIRECT = True
SECURE_REDIRECT_EXEMPT = [r"^healthz/$"]
SESSION_COOKIE_SECURE = CSRF_COOKIE_SECURE = True
SECURE_HSTS_SECONDS = 3600
ROOT_URLCONF = "config.pilot_urls"
MIDDLEWARE = [MIDDLEWARE[0], "whitenoise.middleware.WhiteNoiseMiddleware", *MIDDLEWARE[1:],
              "config.pilot_access.PilotAccess"]
DATABASES["default"]["OPTIONS"] = {"connect_timeout": 6}
REST_FRAMEWORK = {**REST_FRAMEWORK, "DEFAULT_RENDERER_CLASSES": ["rest_framework.renderers.JSONRenderer"]}

# The normal settings include local dummy keys. Never accept those on the internet.
WORKER_BANK_DEMO = False
RAZORPAY_KEY_ID = os.environ.get("RAZORPAY_KEY_ID", "")
RAZORPAY_KEY_SECRET = os.environ.get("RAZORPAY_KEY_SECRET", "")
RAZORPAY_WEBHOOK_SECRET = ""
if (RAZORPAY_KEY_ID or RAZORPAY_KEY_SECRET) and (
        not RAZORPAY_KEY_ID.startswith("rzp_test_") or RAZORPAY_KEY_ID == "rzp_test_dummy"
        or RAZORPAY_KEY_SECRET in ("", "dummy_secret")):
    raise ImproperlyConfigured("Only a complete Razorpay test key pair is permitted.")

# Keep revoked-token checks. Load the private key only at runtime from Render.

credential_path = Path(os.environ.get("FIREBASE_CREDENTIALS_PATH", ""))
if credential_path.is_file():
    try:
        firebase_project = json.loads(credential_path.read_text(encoding="utf-8")).get("project_id")
        if firebase_project != "airway-acdaf":
            raise ValueError
    except (OSError, ValueError, AttributeError):
        raise ImproperlyConfigured("Check the AIRway Firebase secret file and project.") from None
