"""Optional, customer-owned repeat-professional preference. Never overrides eligibility."""
from datetime import timedelta

from django.utils import timezone

from .models import Booking, BookingAssignment

KEY = "_airway_repeat_booking_id"
PREFERENCE_WINDOW = timedelta(minutes=5)


def validate_repeat_preference(customer, service, answers):
    if KEY not in answers:
        return
    source = answers[KEY]
    if isinstance(source, bool) or not str(source).isdigit():
        raise ValueError("Choose a valid previous AIRway booking.")
    try:
        source = int(source)
    except (TypeError, ValueError):
        raise ValueError("Choose a valid previous AIRway booking.") from None
    if not BookingAssignment.objects.filter(
        booking_id=source, booking__customer=customer, booking__service=service,
        booking__status=Booking.Status.COMPLETED,
        booking__completion_otp__verified_at__isnull=False,
    ).exists():
        raise ValueError("The preferred professional must be from your own completed service.")


def preferred_worker_for_rows(rows):
    ids = set()
    for row in rows:
        source = (row.customer_answers or {}).get(KEY)
        if not source or isinstance(source, bool) or not str(source).isdigit():
            return None
        worker = BookingAssignment.objects.filter(
            booking_id=source, booking__customer_id=row.customer_id,
            booking__service_id=row.service_id, booking__status=Booking.Status.COMPLETED,
            booking__completion_otp__verified_at__isnull=False,
        ).values_list("worker_id", flat=True).first()
        if not worker:
            return None
        ids.add(worker)
    return ids.pop() if len(ids) == 1 else None


def initial_preferred_candidates(rows, candidates, *, first_offer):
    # Only give preference to an eligible online worker on a first invitation.
    # For short-notice appointments, immediately invite everyone as before.
    if not first_offer or rows[0].scheduled_at <= timezone.now() + 2 * PREFERENCE_WINDOW:
        return candidates
    preferred = preferred_worker_for_rows(rows)
    if preferred is None:
        return candidates
    match = [worker for worker in candidates if worker.pk == preferred and worker.is_online]
    return match or candidates
