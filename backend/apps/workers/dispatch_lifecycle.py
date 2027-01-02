"""Use the same appointment-scoped emergency replacement for suspensions."""
import logging

from django.core.exceptions import ValidationError

logger = logging.getLogger(__name__)


def handle_worker_suspension(worker_id):
    from apps.bookings.emergency_replacement import request_replacement, reopen
    from apps.bookings.models import Booking, BookingAssignment, EmergencyReplacement
    from .models import WorkerProfile

    if not WorkerProfile.objects.filter(pk=worker_id).exclude(status=WorkerProfile.Status.APPROVED).exists():
        return {"reassigned": 0, "escalated": 0}
    rows = BookingAssignment.objects.filter(
        worker_id=worker_id, booking__status__in=(Booking.Status.ASSIGNED, Booking.Status.CONFIRMED, Booking.Status.IN_PROGRESS),
    ).order_by("booking_id").values_list("booking_id", "booking__appointment_group_id")
    seen, result = set(), {"reassigned": 0, "escalated": 0}
    for pk, group_id in list(rows):
        key = ("group", group_id) if group_id else ("line", pk)
        if key in seen:
            continue
        seen.add(key)
        try:
            record = request_replacement(pk, None, "worker_suspension", suspended_worker_id=worker_id)
            record = reopen(record.pk, suspension=True)
            count = len(record.assignment_snapshot) or 1
            result["reassigned" if record.state == EmergencyReplacement.State.REOPENED else "escalated"] += count
        except ValidationError:
            logger.warning("Suspension replacement for booking #%s changed or needs manual review.", pk)
            result["escalated"] += 1
    return result
