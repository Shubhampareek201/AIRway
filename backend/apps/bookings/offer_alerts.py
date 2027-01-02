"""One invitation per worker and visit, including subsequent alert rounds."""
from datetime import timedelta

from django.db import transaction
from django.utils import timezone

from apps.notifications.models import Notification
from .models import WorkerOffer

ALERT_INTERVAL = timedelta(minutes=30)
MAX_ALERTS = 4
RETRYABLE = (WorkerOffer.Status.PENDING, WorkerOffer.Status.DECLINED)


def availability_notice_at(first_offer, slot):
    """Give short-notice customers time to make an alternative arrangement."""
    day = timedelta(days=1)
    if slot - first_offer <= day:
        # Normally allow 30 minutes to respond to the fourth alert.
        # For a last-minute request reserve half the remaining time to change it.
        return first_offer + min(ALERT_INTERVAL * MAX_ALERTS, (slot - first_offer) / 2)
    return slot - day


def save_alert(offer, title, body, data):
    """Refresh one inbox card. Do not send a queued alert after an acceptance or move."""
    from .serializers import WorkerOfferSerializer

    # Keep first alerts and reminders in sync with the live offer card.
    preview = WorkerOfferSerializer()
    payout = preview.get_worker_payout(offer)
    rewards = preview.get_eligible_reward_jobs(offer) if payout is not None else 0
    user = offer.worker.user
    data = {**data, "worker_payout": payout, "eligible_reward_jobs": rewards,
            "notification_kind": "worker_offer", "offer_id": offer.pk,
            "alert_count": offer.alert_count, "offered_at": offer.offered_at.isoformat()}
    previous = Notification.objects.filter(
        user=user, type=Notification.Type.WORKER_OFFER, data__offer_id=offer.pk,
    ).first()
    if previous:
        now = timezone.now()
        previous.title, previous.body = title, body
        previous.data = data if offer.alert_count == 1 else {**(previous.data or {}), **data}
        data = previous.data
        previous.created_at, previous.is_read, previous.read_at = now, False, None
        previous.save(update_fields=["title", "body", "data", "created_at", "updated_at",
                                     "is_read", "read_at"])
    else:
        Notification.objects.create(
            user=user, type=Notification.Type.WORKER_OFFER, title=title, body=body,
            channel=Notification.Channel.IN_APP, data=data,
        )

    def send_if_current():
        from apps.notifications.service import send_push_notification
        if WorkerOffer.objects.filter(
            pk=offer.pk, status=WorkerOffer.Status.PENDING, offered_at=offer.offered_at,
            alert_count=offer.alert_count, booking__scheduled_at__gt=timezone.now(),
        ).exists():
            # Keep the push small and omit customer instructions and contact details.
            push_data = {key: data[key] for key in (
                "notification_kind", "offer_id", "alert_count", "scheduled_at",
                "worker_payout", "eligible_reward_jobs",
            )}
            push_data["slot_ms"] = int(offer.booking.scheduled_at.timestamp() * 1000)
            push_title = f"₹{payout} • {title}" if payout is not None else title
            push_body = f"{body} • +{rewards} after verified completion and settlement" if rewards else body
            send_push_notification(user, push_title, push_body, data=push_data, channel_id="airway_job_alerts")

    transaction.on_commit(send_if_current, robust=True)


def refresh_matches(bookings, offers, order, visit, now):
    from apps.workers.models import WorkerProfile
    from .dispatcher import DispatcherService

    slot = bookings[0].scheduled_at
    check = [offer for offer in offers
             if (offer.last_match_check_at or offer.offered_at) + ALERT_INTERVAL <= now]
    # Short, opt-in preference window; all other eligible workers get a
    # normal offer if the preferred professional has not accepted.
    from .repeat_preferences import PREFERENCE_WINDOW, preferred_worker_for_rows
    if (len(offers) == 1 and offers[0].batch_number == 1
            and preferred_worker_for_rows(bookings) == offers[0].worker_id
            and (offers[0].last_match_check_at or offers[0].offered_at) + PREFERENCE_WINDOW <= now):
        check = [offers[0]]
    if not check:
        return
    eligible = set(DispatcherService.appointment_worker_ids(bookings, slot))
    WorkerOffer.objects.filter(pk__in=[o.pk for o in check]).update(last_match_check_at=now)
    # A worker who becomes available later can still help, even when the
    # original workers have exhausted all four rounds without answering.
    new_ids = eligible.difference(offer.worker_id for offer in offers)
    if new_ids:
        anchor = bookings[0]
        group = anchor.appointment_group
        current_slot = (WorkerOffer.objects.filter(appointment_group=group) if group
                        else WorkerOffer.objects.filter(booking=anchor))
        invited = current_slot.filter(expires_at=slot).values("worker_id")
        workers = WorkerProfile.objects.filter(pk__in=new_ids).exclude(pk__in=invited).select_related("user")
        DispatcherService._create_offers(
            booking=anchor, order=None, workers=workers,
            batch_number=max(o.batch_number for o in offers) + 1,
            expiry_minutes=None, service_titles=[b.service.title for b in bookings],
            payment_order=order, recurring_visit=visit, appointment_group=group,
        )
    due = [offer for offer in check if (
        offer.status in RETRYABLE and offer.alert_count < MAX_ALERTS
        and (offer.last_alert_at or offer.offered_at) + ALERT_INTERVAL <= now
    )]
    summary = ", ".join(row.service.title for row in bookings)
    for offer in due:
        if offer.worker_id not in eligible or slot <= timezone.now():
            continue
        # Reopen even a declined offer, without replacing its original clock or ID.
        offer.status = WorkerOffer.Status.PENDING
        offer.responded_at = None
        offer.alert_count += 1
        offer.last_alert_at = now
        offer.save(update_fields=["alert_count", "last_alert_at", "status", "responded_at", "updated_at"])
        title = "Service request still open"
        body = f"{summary} · {timezone.localtime(slot):%d %b, %I:%M %p}. "
        body += "Open to respond." if offer.worker.is_online else "Go online to accept."
        save_alert(offer, title, body, {
            "booking_id": offer.booking_id, "appointment_group_id": offer.appointment_group_id,
            "order_id": order.pk if order else None, "service_title": summary,
            "scheduled_at": slot.isoformat(),
        })
