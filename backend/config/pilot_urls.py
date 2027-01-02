import json
import os
import re
from pathlib import Path

from django.db import connection
from django.http import JsonResponse
from django.urls import path
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe
from django.views.generic import RedirectView

from .urls import urlpatterns as app_urls


@require_safe
@never_cache
def health(request):
    with connection.cursor() as cursor:
        cursor.execute("SELECT 1")
        cursor.fetchone()
    return JsonResponse({"service": "airway-pilot", "ready": True})


@require_safe
@never_cache
def phone_config(request):
    """Expose only the explicitly supplied public Firebase web client config."""
    try:
        conf = json.loads(os.environ.get("AIRWAY_FIREBASE_WEB_CONFIG", "{}"))
        if not isinstance(conf, dict) or not Path(os.environ.get("FIREBASE_CREDENTIALS_PATH", "")).is_file():
            raise ValueError
        if (conf.get("projectId") != "airway-acdaf"
                or conf.get("messagingSenderId") != "480345435150"
                or conf.get("authDomain") != "airway-acdaf.firebaseapp.com"
                or not re.fullmatch(r"1:480345435150:web:[a-fA-F0-9]+", str(conf.get("appId", "")))
                or not re.fullmatch(r"AIza[A-Za-z0-9_-]{30,60}", str(conf.get("apiKey", "")))):
            raise ValueError
        public = {key: conf[key] for key in ("apiKey", "appId", "messagingSenderId", "projectId", "authDomain")}
        if isinstance(conf.get("storageBucket"), str):
            public["storageBucket"] = conf["storageBucket"]
        return JsonResponse({"enabled": True, "config": public})
    except (ValueError, KeyError, TypeError, OSError):
        return JsonResponse({"enabled": False})


urlpatterns = [
    path("", RedirectView.as_view(url="/iphone/", permanent=False)),
    path("healthz/", health, name="pilot-health"),
    path("api/v1/auth/phone-config/", phone_config, name="pilot-phone-config"),
    *app_urls,
]
