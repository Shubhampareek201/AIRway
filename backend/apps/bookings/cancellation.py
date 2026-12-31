"""Pricing terms shown at checkout and reused when a cancellation is processed."""
from datetime import timedelta

from django.utils import timezone
from django.utils.dateparse import parse_datetime

from apps.bookings.models import DispatchConfiguration


def current_terms():
    # New checkouts disclose this rule. Do not retrofit it onto earlier purchases.
    return {"same_service_day": True, "late_window_hours": 0,
            "late_fee_percent": 100, "fee_basis": "captured_advance_only"}


def config_terms(config):
    return {
        "late_window_hours": config.late_cancellation_window_hours if config else 0,
        "late_fee_percent": config.late_cancellation_fee_percent if config else 0,
        "fee_basis": "captured_advance_only",
    }


def limited_availability(booking):
    from .models import Booking, BookingFollowUp as Case
    return (booking.status in (Booking.Status.PENDING, Booking.Status.CONFIRMED)
            and not hasattr(booking, "assignment")
            and any(case.kind == Case.Kind.DISPATCH and case.state != Case.State.DONE
                    and case.reason == "no_match" for case in booking.follow_ups.all()))


def availability_still_open(bookings, original_slot):
    """A fee of zero alone cannot tell us whether a worker has since accepted."""
    if original_slot is None:
        return True  # Regular cancellation/reschedule, or an earlier client.
    try:
        slot = parse_datetime(str(original_slot))
    except ValueError:
        return False
    return bool(slot and all(b.scheduled_at == slot and limited_availability(b) for b in bookings))


def booking_terms(booking, *, fallback=None):
    if limited_availability(booking):
        return {**config_terms(None), "fee_waived": True}
    snapshot = (booking.pricing_snapshot or {}).get("cancellation_policy_v1")
    if snapshot is not None:
        return snapshot
    # Orders created before terms were saved keep the original configuration lookup.
    return fallback if fallback is not None else config_terms(DispatchConfiguration.objects.filter(pk=1).first())


def applicable_percent(terms, scheduled_at, *, at):
    if terms.get("same_service_day"):
        return terms["late_fee_percent"] if scheduled_at and timezone.localdate(at) == timezone.localdate(scheduled_at) else 0
    hours = terms["late_window_hours"]
    if hours and scheduled_at and at < scheduled_at <= at + timedelta(hours=hours):
        return terms["late_fee_percent"]
    return 0
