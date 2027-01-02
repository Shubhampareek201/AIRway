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


urlpatterns = [
    path("", RedirectView.as_view(url="/iphone/", permanent=False)),
    path("healthz/", health, name="pilot-health"),
    *app_urls,
]
