"""Small dependency probes; never reveal credentials or exception details."""
from django.core.cache import cache
from django.db import connection
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe


@require_safe
@never_cache
def liveness(request):
    return JsonResponse({"status": "ok"})


@require_safe
@never_cache
def readiness(request):
    try:
        with connection.cursor() as cursor:
            cursor.execute("SELECT 1")
            cursor.fetchone()
        # Read and write exercise the shared API cache independently of queue health.
        from uuid import uuid4
        key = "ready:" + uuid4().hex
        cache.set(key, "ok", timeout=15)
        if cache.get(key) != "ok":
            raise RuntimeError("Cache unavailable")
        cache.delete(key)
    except Exception:
        return JsonResponse({"status": "unavailable"}, status=503)
    return JsonResponse({"status": "ready"})


@require_safe
@never_cache
def queue_health(request):
    try:
        last_seen = cache.get("market_worker_heartbeat")
        if not last_seen or not 0 <= timezone.now().timestamp() - last_seen <= 180:
            raise RuntimeError("Heartbeat stale")
    except Exception:
        return JsonResponse({"status": "unavailable"}, status=503)
    return JsonResponse({"status": "ready"})
