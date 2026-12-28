"""Pricing terms shown at checkout and reused when a cancellation is processed."""
from datetime import timedelta

from apps.bookings.models import DispatchConfiguration


def current_terms():
    return config_terms(DispatchConfiguration.objects.filter(pk=1).first())


def config_terms(config):
    return {
        "late_window_hours": config.late_cancellation_window_hours if config else 0,
        "late_fee_percent": config.late_cancellation_fee_percent if config else 0,
        "fee_basis": "captured_advance_only",
    }


def booking_terms(booking, *, fallback=None):
    snapshot = (booking.pricing_snapshot or {}).get("cancellation_policy_v1")
    if snapshot is not None:
        return snapshot
    # Orders created before terms were saved keep the original configuration lookup.
    return fallback if fallback is not None else current_terms()


def applicable_percent(terms, scheduled_at, *, at):
    hours = terms["late_window_hours"]
    if hours and scheduled_at and at < scheduled_at <= at + timedelta(hours=hours):
        return terms["late_fee_percent"]
    return 0
