"""Close one visit and settle travel compensation in the cancellation transaction."""
from decimal import Decimal
from math import ceil, isfinite

from django.db import transaction
from rest_framework.exceptions import APIException

from apps.bookings.models import Booking, BookingAssignment
from apps.bookings.visit_codes import retire_codes
from apps.core.coverage import distance_meters
from apps.notifications.models import Notification
from apps.notifications.service import send_push_notification
from .models import WorkerEarning, WorkerProfile

TRAVEL_PAY = Decimal("70.00")
ZERO = Decimal("0.00")
ARRIVAL_RADIUS_M = 100
MAX_ACCURACY_M = 100


class SettlementConflict(APIException):
    status_code = 409
    default_detail = "This visit already has a settlement. Contact AIRway support before cancelling."
    default_code = "settlement_conflict"


def post_travel_credit(earning):
    from apps.finance.services import record_worker_earning_payable, apply_worker_recovery_offsets
    record_worker_earning_payable(earning, funding_source="arrival")
    apply_worker_recovery_offsets(earning=earning)


def _close_estimate(booking, assignment, *, compensate, at):
    worker = WorkerProfile.objects.select_for_update().get(pk=assignment.worker_id)
    earning = WorkerEarning.objects.select_for_update().filter(booking=booking, extra_work=None).first()
    if earning and earning.cancelled_assignment_id == assignment.pk:
        return earning
    if earning and (earning.status != WorkerEarning.Status.PENDING or earning.payment_id
                    or earning.withdrawal_request_id or earning.settlement_batch_id):
        raise SettlementConflict()
    if not earning:
        earning = WorkerEarning(booking=booking)
    distance = distance_meters(assignment.arrival_latitude, assignment.arrival_longitude,
                               booking.address.latitude, booking.address.longitude)
    accuracy = assignment.arrival_accuracy_m
    earning.worker = worker
    earning.cancelled_assignment_id = assignment.pk
    earning.cancelled_arrival_at = assignment.arrived_at
    earning.arrival_distance_m = ceil(distance) if isfinite(distance) else None
    earning.arrival_accuracy_m = ceil(accuracy) if accuracy is not None else None
    earning.gross_amount = earning.net_amount = TRAVEL_PAY if compensate else ZERO
    earning.commission_rate = earning.commission_amount = earning.adjustment_amount = ZERO
    earning.status = WorkerEarning.Status.CANCELLED
    earning.hold_reason = ""
    earning.available_at = None
    if compensate:
        earning.compensated_group_id = booking.appointment_group_id
        # An arrival tap without reliable location must not mint a cash payout.
        if assignment.arrival_verified_at or (
            accuracy is not None and 0 <= accuracy <= MAX_ACCURACY_M and distance <= ARRIVAL_RADIUS_M
        ):
            earning.status = WorkerEarning.Status.AVAILABLE
            earning.available_at = at
        else:
            earning.status = WorkerEarning.Status.ON_HOLD
            earning.hold_reason = "Verify arrival at the customer address before releasing ₹70 travel pay."
    earning.save()
    if earning.status == WorkerEarning.Status.AVAILABLE:
        post_travel_credit(earning)
    return earning


@transaction.atomic
def close_customer_assignments(bookings, *, at):
    """The caller locks the order and bookings. Never pay twice for one shared trip."""
    ids = [b.pk for b in bookings]
    assignments = {a.booking_id: a for a in BookingAssignment.objects.select_for_update(
        of=("self",)).filter(booking_id__in=ids).select_related("worker__user").order_by("pk")}
    if not assignments:
        return
    retire_codes(bookings, "service_start_otp")
    remaining = set(Booking.objects.filter(
        appointment_group_id__in={b.appointment_group_id for b in bookings if b.appointment_group_id},
    ).exclude(pk__in=ids).exclude(status=Booking.Status.CANCELLED).values_list("appointment_group_id", flat=True))
    credited = set()
    for booking in bookings:
        assignment = assignments.get(booking.pk)
        if not assignment:
            continue
        group = booking.appointment_group_id
        compensate = bool(
            assignment.accepted_at and assignment.arrived_at and assignment.arrived_at <= at
            and not assignment.started_at and not assignment.start_otp_verified_at
            and (not group or (group not in remaining and group not in credited))
        )
        earning = _close_estimate(booking, assignment, compensate=compensate, at=at)
        suffix = ""
        if compensate:
            credited.add(group)
            suffix = (" ₹70 travel pay is under arrival review." if earning.status == WorkerEarning.Status.ON_HOLD
                      else " ₹70 travel pay added to earnings.")
        elif not assignment.arrived_at:
            suffix = " No travel pay before arrival."
        title = "Service cancelled by customer"
        body = f"Booking #{booking.pk} was cancelled. No further action needed.{suffix}"
        data = {"notification_kind": "worker_visit_cancelled", "booking_id": booking.pk,
                "assignment_id": assignment.pk, "appointment_group_id": group,
                "order_id": getattr(getattr(booking, "order_item", None), "order_id", None)}
        user = assignment.worker.user
        Notification.objects.create(user=user, type=Notification.Type.WORKER_OFFER_WITHDRAWN,
                                    title=title, body=body, data=data, channel=Notification.Channel.IN_APP)
        transaction.on_commit(lambda u=user, b=body, d=data: send_push_notification(u, title, b, data=d), robust=True)
        assignment.delete()
