"""Customer-only visit state shared by Home and order details."""
import re
from decimal import Decimal

from django.db import transaction
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.notifications.models import Notification
from .models import Booking, Order


def visit_changed(booking, kind, title, body):
    """Push is just a refresh hint. A code never travels in a push payload."""
    from apps.notifications.service import send_push_notification

    data = {
        "notification_kind": kind, "booking_id": booking.pk,
        "order_id": getattr(getattr(booking, "order_item", None), "order_id", ""),
    }
    transaction.on_commit(
        lambda: send_push_notification(booking.customer, title, body, data=data),
        robust=True,
    )


def retire_codes(bookings, purpose):
    """Keep inbox history, but remove the secret when it is no longer valid."""
    ids = [booking.pk for booking in bookings]
    rows = Notification.objects.select_for_update().filter(
        data__purpose=purpose, data__booking_id__in=ids,
    ).order_by("pk")
    for notice in rows:
        notice.data.pop("completion_code", None)
        notice.data.pop("service_start_code", None)
        notice.data["retired"] = True
        notice.body = "See your booking for the latest visit status."
        notice.save(update_fields=["data", "body"])


def notices_for(user, bookings):
    ids = [b.pk for b in bookings if b.customer_id == user.pk and b.status in (
        Booking.Status.ASSIGNED, Booking.Status.CONFIRMED, Booking.Status.IN_PROGRESS,
    )]
    if not ids:
        return {}
    notices = Notification.objects.filter(
        user=user, data__booking_id__in=ids,
        data__purpose__in=["service_start_otp", "service_completion_otp"],
    ).order_by("-created_at", "-pk").values_list("data", flat=True)
    latest = {}
    for data in notices:
        latest.setdefault((data["booking_id"], data["purpose"]), data)
    return latest


def _code(data, key, expiry_key, expires):
    code = data.get(key)
    if not isinstance(code, str) or not re.fullmatch(r"[0-9]{4}", code):
        return None
    # An older notice cannot substitute for a newer issue.
    try:
        issued_expiry = parse_datetime(data.get(expiry_key) or "")
    except (ValueError, TypeError):
        return None
    if issued_expiry != expires:
        return None
    return code


def visit_codes(user, booking, notices):
    assignment = getattr(booking, "assignment", None)
    if booking.visit_overdue or booking.customer_id != user.pk or (assignment and assignment.worker.user_id == user.pk):
        return None, None
    now = timezone.now()
    if (booking.status in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED)
            and assignment and assignment.accepted_at and assignment.arrived_at
            and not assignment.started_at and not assignment.start_otp_verified_at):
        expires = assignment.start_otp_expires_at
        active = bool(assignment.start_otp_hash and expires and expires > now and assignment.start_otp_attempts < 5)
        data = notices.get((booking.pk, "service_start_otp"), {})
        code = _code(data, "service_start_code", "service_start_code_expires_at", expires) if active else None
        return {
            "code": code, "expires_at": expires.isoformat() if expires else None,
            "expired": not active, "available": bool(assignment.start_otp_hash),
        }, None
    if booking.status == Booking.Status.IN_PROGRESS:
        otp = getattr(booking, "completion_otp", None)
        if otp and not otp.verified_at and otp.expires_at > now and otp.attempts < 5:
            data = notices.get((booking.pk, "service_completion_otp"), {})
            code = _code(data, "completion_code", "expires_at", otp.expires_at)
            if code:
                return None, {"code": code, "expires_at": otp.expires_at.isoformat()}
    return None, None


def _expired_holds(bookings):
    """Do not revive unpaid slots on Home while the expiry task is pending."""
    from apps.payments.models import Payment
    from apps.payments.recovery import UNRESOLVED, check_state
    from apps.payments.stage_rules import checkout_window

    candidates = {}
    for booking in bookings:
        item = getattr(booking, "order_item", None)
        if not item or booking.status != Booking.Status.PENDING:
            continue
        order = item.order
        allocation = (order.metadata or {}).get("payment_allocation_v1") or {}
        if any(row["order_item_id"] == item.pk and Decimal(str(row["amount"])) > 0
               for row in allocation.get("advance", [])):
            candidates[order.pk] = order
    if not candidates:
        return set()
    attempts = {}
    for payment in Payment.objects.filter(
        order_id__in=candidates, stage=Payment.Stage.ADVANCE, appointment_group_id__isnull=True,
    ).order_by("-created_at", "-pk"):
        if payment.status == Payment.Status.PAID or check_state(payment) in UNRESOLVED:
            candidates.pop(payment.order_id, None)
        elif payment.status == Payment.Status.PENDING:
            attempts.setdefault(payment.order_id, payment)
    return {pk for pk, order in candidates.items()
            if checkout_window(order, attempts.get(pk)).get("checkout_expired")}


class CustomerHomeVisitsView(APIView):
    """Small refresh payload. Avoid fetching payment ledgers or one detail per order."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        active = list(Booking.objects.filter(
            customer=request.user, status__in=[
                Booking.Status.PENDING, Booking.Status.CONFIRMED,
                Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS,
            ],
        ).exclude(order_item__order__status=Order.Status.CANCELLED).select_related(
            "service", "assignment__worker__user", "completion_otp", "order_item__order",
        ).only(
            "customer_id", "status", "appointment_group_id", "scheduled_at", "service__title",
            "assignment__worker__user__name", "assignment__accepted_at", "assignment__arrived_at",
            "assignment__started_at", "assignment__start_otp_hash", "assignment__start_otp_verified_at",
            "assignment__start_otp_expires_at", "assignment__start_otp_attempts",
            "completion_otp__expires_at", "completion_otp__attempts", "completion_otp__verified_at",
            "order_item__order__created_at", "order_item__order__metadata", "order_item__order__status",
        ).order_by("scheduled_at", "pk"))
        expired = _expired_holds(active)
        notices = notices_for(request.user, active)
        visits = []
        for booking in active:
            if booking.visit_overdue or (booking.status in (Booking.Status.PENDING, Booking.Status.CONFIRMED)
                                         and booking.scheduled_at <= timezone.now() and not hasattr(booking, "assignment")):
                continue
            if (booking.status == Booking.Status.PENDING
                    and getattr(getattr(booking, "order_item", None), "order_id", None) in expired):
                continue
            start, finish = visit_codes(request.user, booking, notices)
            assignment = getattr(booking, "assignment", None)
            visits.append({
                "booking_id": booking.pk,
                "appointment_group_id": booking.appointment_group_id,
                "order_id": getattr(getattr(booking, "order_item", None), "order_id", None),
                "service_title": booking.service.title, "status": booking.status,
                "scheduled_at": booking.scheduled_at,
                "worker": assignment.worker.user.name if assignment and assignment.accepted_at else None,
                "service_start_otp": start, "completion_otp": finish,
            })
        result = {"visits": visits}
        if request.query_params.get("recent") == "1":
            from django.db.models import Max

            result["recent"] = list(Booking.objects.filter(
                customer=request.user, status=Booking.Status.COMPLETED,
            ).values("service_id", "service__title").annotate(
                last_visit=Max("completed_at"),
            ).order_by("-last_visit", "-service_id")[:5])
        return Response(result, headers={"Cache-Control": "private, no-store"})
