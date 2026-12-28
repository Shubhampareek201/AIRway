"""Durable exceptions. Keep gateway calls outside the queue claim transaction."""
import logging
from datetime import timedelta

from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils import timezone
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


def record_dispatch_gap(booking, order=None):
    """One case per affected line. A future slot stays eligible for matching."""
    if booking.status not in WAITING:
        return
    now = timezone.now()
    reason = "slot_passed" if booking.scheduled_at <= now else "no_match"
    case, created = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.DISPATCH, defaults={"reason": reason},
    )
    if not created and case.state != Case.State.DONE and case.reason == reason:
        return
    if not created:
        if case.state == Case.State.DONE:
            case.customer_requested_at = None
        case.state, case.reason = Case.State.OPEN, reason
        case.save(update_fields=["state", "reason", "customer_requested_at", "updated_at"])
    _notify_staff(case, "Worker dispatch needs attention",
                  f"No professional assigned to booking #{booking.pk}. Review coverage and the service time.")
    if reason == "slot_passed":
        Notification.objects.create(
            user=booking.customer, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Appointment needs attention",
            body=f"No professional was assigned for booking #{booking.pk}. Please open your order for help. No additional payment is needed.",
            channel=Notification.Channel.IN_APP,
            data={"booking_id": booking.pk, "order_id": order.pk if order else None,
                  "purpose": "unassigned_appointment"},
        )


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
            record_dispatch_gap(booking, order)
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


def customer_follow_up(booking, *, advance_paid):
    """Only return customer-safe states. No staff notes or provider responses."""
    active = {case.kind: case for case in booking.follow_ups.all() if case.state != Case.State.DONE}
    if booking.status == Booking.Status.CANCELLED:
        case = active.get(Case.Kind.REFUND)
        if case:
            return "refund_review" if case.state == Case.State.REVIEW else "checking_refund"
    if advance_paid and booking.status in WAITING and not hasattr(booking, "assignment"):
        case = active.get(Case.Kind.DISPATCH)
        if case and case.customer_requested_at:
            return "help_requested"
        if booking.scheduled_at <= timezone.now():
            return "slot_passed"
        if case:
            return "no_match"
        return "matching"
    return None
