"""Additional access restrictions for the test host, independent of normal app settings."""
import os
from pathlib import Path

from django.conf import settings
from django.core.cache import cache
from django.http import JsonResponse
from django.utils.deprecation import MiddlewareMixin
from rest_framework.exceptions import AuthenticationFailed
from rest_framework_simplejwt.authentication import JWTAuthentication


class PilotAccess(MiddlewareMixin):
    def process_view(self, request, view, args, kwargs):
        path = request.path_info
        if path in ("/admin/login/", "/control/login/") and request.method == "POST":
            # One pilot web worker, with a per-minute cap including requests via the proxy.
            if not cache.add("pilot-admin-attempts", 1, timeout=60):
                if cache.incr("pilot-admin-attempts") > 15:
                    return JsonResponse({"error": "Try again in a minute."}, status=429)
        if not path.startswith("/api/"):
            return None
        if path in ("/api/v1/auth/login/", "/api/v1/auth/refresh/") or (path == "/api/v1/auth/phone-config/" and request.method in ("GET", "HEAD")):
            return None
        if path in ("/api/v1/auth/register/", "/api/v1/auth/reset-password/",
                    "/api/v1/auth/firebase-login/"):
            if not Path(os.environ.get("FIREBASE_CREDENTIALS_PATH", "")).is_file():
                return JsonResponse({"error": "Firebase verification is not configured on the test server."},
                                    status=503)
            # The normal views require verified Firebase tokens, including revocation checks.
            return None
        if path == "/api/v1/payments/webhook/":
            return JsonResponse({"error": "Webhooks are disabled for cloud tests."}, status=403)
        try:
            credentials = JWTAuthentication().authenticate(request)
        except AuthenticationFailed:
            credentials = None
        if not credentials:
            return JsonResponse({"error": "Sign in to AIRway."}, status=401)
        if not settings.RAZORPAY_KEY_ID and (
            path.startswith("/api/v1/wallet/top-up/") or
            path.startswith("/api/v1/payments/") and request.method == "POST"
        ):
            return JsonResponse({"error": "Test payments are not configured."}, status=503)
        return None
