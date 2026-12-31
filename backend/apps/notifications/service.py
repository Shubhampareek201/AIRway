"""
Notification service for creating and managing notifications.
"""
import logging
import time
from datetime import timedelta
from django.utils import timezone

logger = logging.getLogger(__name__)



def send_push_notification(user, title, body="", data=None, channel_id="airway_general"):
    """Send a high-priority Firebase push to registered devices, without
    allowing push delivery failures to interrupt booking or dispatch flows."""
    from apps.accounts.models import DeviceToken

    payload = data or {}
    job_card = (channel_id == "airway_job_alerts" and
                payload.get("notification_kind") == "worker_offer" and payload.get("offer_id"))
    standard, native = [], []
    for token, platform, capable in DeviceToken.objects.filter(user=user).values_list(
        "token", "platform", "native_job_alerts",
    ):
        target = native if job_card and platform == "android" and capable else standard
        target.append(token)
    if not (standard or native):
        return 0

    try:
        from apps.accounts.firebase_service import get_firebase_app
        get_firebase_app()
        from firebase_admin import messaging
        push_ttl = timedelta(minutes=10)
        if channel_id == "airway_job_alerts":
            # Never deliver a stale job alert after the service has started.
            scheduled_at = payload.get("scheduled_at")
            try:
                from datetime import datetime
                from django.utils import timezone as django_timezone
                scheduled = datetime.fromisoformat(str(scheduled_at).replace("Z", "+00:00"))
                if django_timezone.is_naive(scheduled):
                    scheduled = django_timezone.make_aware(scheduled)
                remaining = scheduled - django_timezone.now()
                if remaining <= timedelta(0):
                    return 0
                push_ttl = min(remaining, timedelta(minutes=10))
            except (TypeError, ValueError):
                push_ttl = timedelta(minutes=10)
        offer_tag = str(payload.get("offer_id") or "") or None
        fields = {str(key): str(value) for key, value in payload.items() if value is not None}
        delivered = 0
        # A notification payload would make FCM draw a second, plain Android
        # notification. Only opt-in devices can render data-only job cards.
        for tokens, custom in ((standard, False), (native, True)):
            if not tokens:
                continue
            message = messaging.MulticastMessage(
                tokens=tokens,
                data={**fields, "airway_job_card": "1", "alert_title": title, "alert_body": body}
                if custom else fields,
                notification=None if custom else messaging.Notification(title=title, body=body),
                android=messaging.AndroidConfig(
                    priority="high", ttl=push_ttl,
                    notification=None if custom else messaging.AndroidNotification(
                        channel_id=channel_id, sound="default", priority="max",
                        visibility="private", tag=offer_tag,
                    ),
                ),
                apns=None if custom else messaging.APNSConfig(
                    headers={
                        "apns-priority": "10",
                        **({"apns-expiration": str(int(time.time() + push_ttl.total_seconds()))}
                           if offer_tag else {}),
                        **({"apns-collapse-id": offer_tag} if offer_tag else {}),
                    },
                    payload=messaging.APNSPayload(aps=messaging.Aps(sound="default")),
                ),
            )
            try:
                response = messaging.send_each_for_multicast(message)
            except Exception:
                logger.exception("Firebase delivery failed for user %s (native=%s)", user.pk, custom)
                continue
            for index, result in enumerate(response.responses):
                if result.success:
                    continue
                error_code = getattr(result.exception, "code", "")
                if isinstance(result.exception, messaging.UnregisteredError) or error_code in (
                    "messaging/registration-token-not-registered",
                    "messaging/invalid-registration-token",
                ):
                    DeviceToken.objects.filter(user=user, token=tokens[index]).delete()
            delivered += response.success_count
        return delivered
    except Exception:
        logger.exception("Firebase push delivery failed for user %s", user.pk)
        return 0

def create_notification(user, type, title, body="", channel="in_app", data=None):
    """
    Create a Notification record.

    Args:
        user: The user to notify
        type: Notification.Type enum value (string)
        title: Notification title
        body: Notification body text
        channel: Notification.Channel enum value (default: in_app)
        data: JSON-serializable dict with extra payload

    Returns:
        Notification instance
    """
    from apps.notifications.models import Notification

    notification = Notification.objects.create(
        user=user,
        type=type,
        title=title,
        body=body,
        channel=channel,
        data=data or {},
    )

    if channel in ("push", "sms", "email"):
        # Stubbed: log intent, do not deliver until gateway configured
        logger.info(f"[{channel.upper()}] Notification queued for user {user.pk}: {title}")

    return notification