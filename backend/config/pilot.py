"""Isolated, internet-facing test deployment. Never load for local or live data."""
import os
import re

from django.core.exceptions import ImproperlyConfigured

from .pilot_firebase import firebase_file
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
AIRWAY_MANUAL_BANK_VERIFICATION = False
AIRWAY_X_ENABLED = False
AIRWAY_X_OPERATIONAL_APPROVED = False
AIRWAY_WORKER_PROTECTION_MONTHLY_BUDGET = "0"
RAZORPAY_KEY_ID = os.environ.get("RAZORPAY_KEY_ID", "")
RAZORPAY_KEY_SECRET = os.environ.get("RAZORPAY_KEY_SECRET", "")
RAZORPAY_WEBHOOK_SECRET = ""
if (RAZORPAY_KEY_ID or RAZORPAY_KEY_SECRET) and (
        not RAZORPAY_KEY_ID.startswith("rzp_test_") or RAZORPAY_KEY_ID == "rzp_test_dummy"
        or RAZORPAY_KEY_SECRET in ("", "dummy_secret")):
    raise ImproperlyConfigured("Only a complete Razorpay test key pair is permitted.")

# The standard Firebase service reads this runtime path and checks revoked tokens.
os.environ["FIREBASE_CREDENTIALS_PATH"] = firebase_file()


def web_app_headers(headers, path, url):
    if url.startswith("/iphone/"):
        # Flutter's loader and main.dart.js have stable names across releases.
        headers["Cache-Control"] = "no-cache"
        headers["X-Frame-Options"] = "DENY"
        headers["Referrer-Policy"] = "same-origin"


# This tree contains only the public pilot build, never uploaded files.
WHITENOISE_ROOT = BASE_DIR / "pilot-public"
WHITENOISE_INDEX_FILE = True
WHITENOISE_ALLOW_ALL_ORIGINS = False
WHITENOISE_ADD_HEADERS_FUNCTION = web_app_headers
