"""Transparent quality metrics and staff-reviewed training; no automatic ranking."""
from datetime import timedelta

from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Avg, Count
from django.utils import timezone

from .models import WorkerServiceCertification as Certificate


def valid_certificates():
    return Certificate.objects.filter(state=Certificate.State.VERIFIED, valid_until__gte=timezone.localdate())


def certification_summary(link):
    cert = valid_certificates().filter(worker_service=link).order_by("-valid_until", "-pk").first()
    policy = getattr(link.service, "quality_policy", None)
    return {
        "required": bool(policy and policy.requires_training_certificate),
        "verified": bool(cert),
        "course": cert.course if cert else None,
        "valid_until": cert.valid_until if cert else None,
    }


@transaction.atomic
def review_certificate(pk, user, *, revoke=False):
    from .models import WorkerService
    if not (user.is_staff and user.is_active and user.has_perm("workers.change_workerservice")):
        raise ValidationError("Service qualification review permission is required.")
    link_id = Certificate.objects.filter(pk=pk).values_list("worker_service_id", flat=True).get()
    if link_id is None:
        raise ValidationError("This service link has been removed.")
    WorkerService.objects.select_for_update().get(pk=link_id)
    cert = Certificate.objects.select_for_update().get(pk=pk)
    if revoke:
        if cert.state != Certificate.State.VERIFIED:
            raise ValidationError("Only a verified certificate can be revoked.")
        cert.state = Certificate.State.REVOKED
    else:
        if (cert.state != Certificate.State.PENDING or cert.valid_until < timezone.localdate()
                or not cert.course.strip() or not cert.assessment_reference.strip()
                or cert.submitted_by_id == user.pk):
            raise ValidationError("Use an independent reviewer and current assessment evidence.")
        cert.state = Certificate.State.VERIFIED
    cert.reviewed_by, cert.reviewed_at = user, timezone.now()
    cert.save(update_fields=["state", "reviewed_by", "reviewed_at", "updated_at"])


def performance(worker):
    """90 days, verified arrivals and customer ratings; missing data is not a failure.

    Count a shared appointment once. Score is 50% on-time arrival percentage
    and 50% average customer rating out of five, only after five of each.
    """
    from apps.bookings.models import Booking, BookingAssignment
    from apps.ratings.models import BookingRating
    start = timezone.now() - timedelta(days=90)
    rows = BookingAssignment.objects.filter(
        worker=worker, booking__status=Booking.Status.COMPLETED, booking__completed_at__gte=start,
        booking__completion_otp__verified_at__isnull=False, arrived_at__isnull=False,
        arrival_verified_at__isnull=False,
    ).order_by("arrived_at", "pk").values_list("booking_id", "booking__appointment_group_id",
                                             "booking__scheduled_at", "arrived_at")
    seen, ontime = set(), 0
    for booking_id, group_id, scheduled, arrived in rows:
        key = ("group", group_id) if group_id else ("booking", booking_id)
        if key in seen or not scheduled:
            continue
        seen.add(key)
        ontime += int(arrived <= scheduled + timedelta(minutes=15))
    ratings = BookingRating.objects.filter(
        rated=worker.user, rating_type="customer", created_at__gte=start,
        booking__assignment__worker=worker, booking__status=Booking.Status.COMPLETED,
        booking__completion_otp__verified_at__isnull=False,
    ).aggregate(mean=Avg("rating"), count=Count("id"))
    rate = round(100 * ontime / len(seen), 1) if seen else None
    mean = round(float(ratings["mean"]), 2) if ratings["mean"] is not None else None
    score = round((rate + 20 * mean) / 2, 1) if len(seen) >= 5 and ratings["count"] >= 5 else None
    return {"score": score, "on_time_percent": rate, "verified_visits": len(seen),
            "average_rating": mean, "rating_count": ratings["count"], "days": 90}
