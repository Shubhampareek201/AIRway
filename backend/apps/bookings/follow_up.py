"""Durable exceptions. Keep gateway calls outside the queue claim transaction."""
import logging
from datetime import timedelta

from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.notifications.models import Notification
from apps.payments.models import Payment, PaymentRefund
from .models import Booking, BookingAssignment, BookingFollowUp as Case, Order, OrderItem

logger = logging.getLogger(__name__)
WAITING = (Booking.Status.PENDING, Booking.Status.CONFIRMED)
PROVIDER_REVIEW = "Check the refund record and gateway reference before any adjustment."


def _notify_staff(case, title, text):
    for staff_id in get_user_model().objects.filter(is_staff=True, is_active=True).values_list("pk", flat=True):
        Notification.objects.create(
            user_id=staff_id, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title=title, body=text, channel=Notification.Channel.IN_APP,
            data={"booking_id": case.booking_id, "follow_up_id": case.pk,
                  "dispatch_exhausted": case.kind == Case.Kind.DISPATCH},
        )


def close_dispatch(booking_ids):
    Case.objects.filter(booking_id__in=booking_ids, kind=Case.Kind.DISPATCH).exclude(
        state=Case.State.DONE,
    ).update(state=Case.State.DONE, updated_at=timezone.now())


def customer_notice(booking, order, kind, title, body):
    from apps.notifications.service import send_push_notification

    data = {"booking_id": booking.pk, "order_id": order.pk if order else None,
            "notification_kind": kind}
    Notification.objects.create(
        user=booking.customer, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
        title=title, body=body, channel=Notification.Channel.IN_APP, data=data,
    )
    transaction.on_commit(
        lambda: send_push_notification(booking.customer, title, body, data=data),
        robust=True,
    )


def record_dispatch_gap(booking, order=None, *, first_offer=None):
    """Stay quiet during matching. Keep one fee waiver until accepted or moved."""
    from .models import WorkerOffer
    from .offer_alerts import availability_notice_at

    now = timezone.now()
    if booking.status not in WAITING or booking.scheduled_at <= now or hasattr(booking, "assignment"):
        return
    if first_offer is None:
        offers = (WorkerOffer.objects.filter(appointment_group_id=booking.appointment_group_id)
                  if booking.appointment_group_id else booking.worker_offers.all())
        first_offer = offers.exclude(status=WorkerOffer.Status.WITHDRAWN).order_by(
            "offered_at").values_list("offered_at", flat=True).first()
    if now < availability_notice_at(first_offer or booking.updated_at, booking.scheduled_at):
        return
    case, created = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.DISPATCH, defaults={"reason": "no_match"},
    )
    if not created and case.state != Case.State.DONE and case.reason == "no_match":
        return
    if not created:
        case.customer_requested_at = None
        case.waiting_confirmed_at = None
        case.state, case.reason = Case.State.OPEN, "no_match"
        case.save(update_fields=["state", "reason", "customer_requested_at", "waiting_confirmed_at", "updated_at"])
    if booking.appointment_group_id and Case.objects.filter(
        booking__appointment_group_id=booking.appointment_group_id,
        kind=Case.Kind.DISPATCH, reason="no_match",
    ).exclude(booking=booking).exclude(state=Case.State.DONE).exists():
        return
    _notify_staff(case, "Worker dispatch needs attention",
                  f"No professional assigned to booking #{booking.pk}. Review coverage and the service time.")
    visit = getattr(booking, "recurring_wash_visit", None)
    customer_notice(
        booking, visit.plan.order if visit else order, "booking_availability",
        "Limited availability for this time",
        f"No professional has confirmed your {timezone.localtime(booking.scheduled_at):%d %b, %I:%M %p} "
        "visit yet. We’ll keep looking. " + (
            "Choose another time in your plan or contact support." if visit else
            "Reschedule for free, cancel for a full refund of this visit’s advance, or keep waiting while unassigned."
        ),
    )


def request_visit_review(booking, reason, note):
    case, created = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.DISPATCH,
        defaults={"reason": reason, "state": Case.State.REVIEW, "note": note},
    )
    if not created:
        if case.reason == reason:
            return False
        case.state, case.reason, case.note = Case.State.REVIEW, reason, note
        case.save(update_fields=["state", "reason", "note", "updated_at"])
    _notify_staff(case, "Appointment needs review", f"Booking #{booking.pk}. {note}")
    return True


class ContinueWaiting(APIView):
    """Acknowledge one visit. Keep dispatch, the original deadline and fee waiver intact."""
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, booking_id):
        from .dispatcher import DispatcherService

        try:
            slot = parse_datetime(str(request.data.get("scheduled_at", "")))
        except ValueError:
            slot = None
        if slot is None or timezone.is_naive(slot):
            return Response({"detail": "Include the original appointment time."}, status=400)
        item = OrderItem.objects.filter(booking_id=booking_id, order__customer=request.user).first()
        if not item:
            return Response({"detail": "Service not found."}, status=404)
        order = Order.objects.select_for_update().get(pk=item.order_id, customer=request.user)
        booking = Booking.objects.select_for_update().get(pk=booking_id)
        changed = Response({"detail": "This appointment changed. Refresh your booking."}, status=409)
        if (order.status == Order.Status.CANCELLED or booking.status not in WAITING
                or not DispatcherService.has_verified_worker_payment(order=order)):
            return changed
        rows = [booking]
        if booking.appointment_group_id:
            rows = list(Booking.objects.select_for_update().filter(
                appointment_group_id=booking.appointment_group_id,
            ).exclude(status=Booking.Status.CANCELLED).order_by("pk"))
        if (any(row.customer_id != request.user.pk or row.status not in WAITING
                or row.scheduled_at != slot for row in rows)
                or BookingAssignment.objects.filter(booking__in=rows).exists()):
            return changed
        cases = list(Case.objects.select_for_update().filter(
            booking__in=rows, kind=Case.Kind.DISPATCH, reason="no_match",
        ).exclude(state=Case.State.DONE))
        now = timezone.now()
        if len(cases) != len(rows) or slot <= now:
            return changed
        Case.objects.filter(pk__in=[case.pk for case in cases], waiting_confirmed_at__isnull=True).update(
            waiting_confirmed_at=now,
        )
        return Response({"waiting_confirmed": True, "scheduled_at": slot})


class RequestMatchingHelp(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, booking_id):
        from .dispatcher import DispatcherService
        item = OrderItem.objects.filter(booking_id=booking_id, order__customer=request.user).first()
        if not item:
            return Response({"detail": "Service not found."}, status=404)
        order = Order.objects.select_for_update().get(pk=item.order_id)
        booking = Booking.objects.select_for_update().get(pk=booking_id)
        if (booking.customer_id != request.user.pk or booking.status not in WAITING
                or order.status not in (Order.Status.AWAITING_ASSIGNMENT, Order.Status.PARTIALLY_CANCELLED)
                or BookingAssignment.objects.filter(booking=booking).exists()
                or not DispatcherService.has_verified_worker_payment(order=order)):
            return Response({"detail": "This service is no longer waiting for a professional."}, status=409)
        if booking.scheduled_at <= timezone.now():
            return Response({"detail": "This slot has passed. Refresh your order."}, status=409)
        case = Case.objects.select_for_update().filter(
            booking=booking, kind=Case.Kind.DISPATCH, state=Case.State.OPEN,
        ).first()
        if not case:
            return Response({"detail": "Matching has resumed. Refresh your order."}, status=409)
        if not case.customer_requested_at:
            case.customer_requested_at = timezone.now()
            case.save(update_fields=["customer_requested_at", "updated_at"])
            _notify_staff(case, "Customer requested booking assistance",
                          f"Review unassigned booking #{booking.pk} in order #{order.pk}. Confirm any change with the customer.")
        return Response({"detail": "Help requested.", "requested_at": case.customer_requested_at})


def queue_refund(booking, *, platform=False):
    """Called in the cancellation transaction, before any on-commit callback."""
    close_dispatch([booking.pk])
    reason = PaymentRefund.Reason.PLATFORM_UNFULFILLED if platform else PaymentRefund.Reason.CUSTOMER_CANCELLATION
    case, _ = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.REFUND, defaults={"reason": reason},
    )
    if case.reason != reason:
        raise ValueError("Cancellation reason conflict. Review the original refund.")


def sync_refund_review(booking_id):
    """A webhook may resolve one ambiguous component or flag a previously submitted refund."""
    with transaction.atomic():
        case = Case.objects.select_for_update().filter(
            booking_id=booking_id, kind=Case.Kind.REFUND, state__in=(Case.State.REVIEW, Case.State.DONE),
        ).first()
        if not case:
            return
        records = PaymentRefund.objects.filter(booking_id=booking_id, idempotency_key__startswith="booking-cancel:")
        if records.filter(status=PaymentRefund.Status.FAILED).exists():
            case.state, case.note = Case.State.REVIEW, PROVIDER_REVIEW
        elif (case.note == PROVIDER_REVIEW and records.exists()
              and not records.exclude(status=PaymentRefund.Status.PROCESSED).exists()):
            case.state, case.note = Case.State.DONE, "Cancellation refunds confirmed in the ledger."
        else:
            return
        case.save(update_fields=["state", "note", "updated_at"])


def _route_refund(case):
    from apps.payments.refunds import request_booking_refunds

    booking = case.booking
    if booking.status != Booking.Status.CANCELLED:
        return Case.State.REVIEW, "Booking state changed. Review before refunding."
    refunds = request_booking_refunds(booking, reason=case.reason)
    records = list(refunds.filter(idempotency_key__startswith="booking-cancel:"))
    if any(r.status == PaymentRefund.Status.FAILED or r.failure_reason
           or r.gateway_component_status == PaymentRefund.ComponentStatus.UNCERTAIN
           or (r.status == PaymentRefund.Status.PROCESSING and not r.gateway_refund_id)
           for r in records):
        return Case.State.REVIEW, PROVIDER_REVIEW
    item = getattr(booking, "order_item", None)
    if item:
        payments = Payment.objects.filter(
            order_id=item.order_id, status=Payment.Status.PAID, extra_work__isnull=True,
        )
        for payment in payments:
            if payment.appointment_group_id and payment.appointment_group_id != booking.appointment_group_id:
                continue
            rows = (payment.raw_response or {}).get("service_allocation_v1") or []
            if not any(row.get("booking_id") == booking.pk for row in rows):
                return Case.State.REVIEW, "Payment allocation missing. Verify the captured amount for this service."
    # A submitted refund is now owned by the existing refund ledger and webhook.
    return Case.State.DONE, "Cancellation checked. Track any remaining processing in payment refunds."


def run_refund(booking_id):
    now = timezone.now()
    with transaction.atomic():
        case = Case.objects.select_for_update().filter(booking_id=booking_id, kind=Case.Kind.REFUND).first()
        if not case or case.state not in (Case.State.OPEN, Case.State.WORKING) or case.next_attempt_at > now:
            return
        case.attempts += 1
        case.state = Case.State.WORKING
        case.next_attempt_at = now + timedelta(minutes=10)
        case.save(update_fields=["attempts", "state", "next_attempt_at", "updated_at"])

    try:
        state, note = _route_refund(case)
    except Exception:
        logger.exception("Cancellation processing failed for booking %s", booking_id)
        state = Case.State.REVIEW if case.attempts >= 3 else Case.State.OPEN
        note = "Check the cancellation allocation, ledger and provider references."
    with transaction.atomic():
        updated = Case.objects.filter(pk=case.pk, state=Case.State.WORKING, attempts=case.attempts).update(
            state=state, note=note, next_attempt_at=timezone.now() + timedelta(minutes=case.attempts),
            updated_at=timezone.now(),
        )
        if updated and state in (Case.State.REVIEW, Case.State.DONE):
            sync_refund_review(booking_id)
        if updated and state == Case.State.REVIEW and Case.objects.filter(pk=case.pk, state=state).exists():
            _notify_staff(case, "Cancellation refund needs review", f"Booking #{booking_id}. {note}")


def waiting_confirmed(booking):
    return booking.status in WAITING and any(
        case.kind == Case.Kind.DISPATCH and case.reason == "no_match"
        and case.state != Case.State.DONE and case.waiting_confirmed_at
        for case in booking.follow_ups.all()
    )


def customer_follow_up(booking, *, advance_paid):
    """Only return customer-safe states. No staff notes or provider responses."""
    active = {case.kind: case for case in booking.follow_ups.all() if case.state != Case.State.DONE}
    if booking.status == Booking.Status.CANCELLED:
        case = active.get(Case.Kind.REFUND)
        if case:
            return "refund_review" if case.state == Case.State.REVIEW else "checking_refund"
    dispatch = active.get(Case.Kind.DISPATCH)
    if dispatch and dispatch.reason == "visit_not_started":
        return "visit_review"
    if advance_paid and booking.status in WAITING and not hasattr(booking, "assignment"):
        case = active.get(Case.Kind.DISPATCH)
        if booking.scheduled_at <= timezone.now():
            return "slot_passed"
        if case and case.customer_requested_at:
            return "help_requested"
        if case:
            return "no_match"
        return "matching"
    return None
