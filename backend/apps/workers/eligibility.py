"""
Shared worker eligibility filters used by the catalogue and booking dispatcher.

This module deliberately contains the registered-pin and service
eligibility gates. Booking-time checks (weekday hours, leave, blocked slots,
and overlapping assignments) remain in the dispatcher.
"""
import re

from apps.core.coverage import (
    WORKER_RADIUS_METERS, resolve_address_zone, services_in_zone, valid_pin, worker_in_range,
)
from apps.workers.models import WorkerProfile, WorkerService


_CONTACT_PHONE_RE = re.compile(r"(?<!\d)(?:\+?91[\s.-]?)?[6-9]\d{4}[\s.-]?\d{5}(?!\d)")
_CONTACT_EMAIL_RE = re.compile(r"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b", re.IGNORECASE)


def mask_personal_contact_details(value):
    """Mask phone numbers and email addresses embedded in customer-provided text."""
    if isinstance(value, str):
        value = _CONTACT_EMAIL_RE.sub("[contact hidden]", value)
        return _CONTACT_PHONE_RE.sub("[contact hidden]", value)
    if isinstance(value, dict):
        return {key: mask_personal_contact_details(item) for key, item in value.items()}
    if isinstance(value, list):
        return [mask_personal_contact_details(item) for item in value]
    if isinstance(value, tuple):
        return tuple(mask_personal_contact_details(item) for item in value)
    return value


def required_worker_gender_for_booking(service, category_answers=None):
    """Resolve the required worker gender from service policy and customer choice.

    The customer preference is optional and currently supported only for the
    Beauty launch category. A service-level female-worker requirement always
    takes precedence over a customer's 'any professional' preference.
    """
    answers = category_answers if isinstance(category_answers, dict) else {}
    preference = answers.get("professional_preference", "any")
    if preference not in ("any", "female"):
        raise ValueError("Choose a valid professional preference.")

    category = service.category
    while category.parent_id:
        category = category.parent

    is_beauty = (
        "beauty" in (category.slug or "").lower()
        or "beauty" in (category.title or "").lower()
    )
    if preference == "female" and not is_beauty:
        raise ValueError("Female professional preference is only available for Beauty services.")

    if service.requires_female_worker or preference == "female":
        return WorkerProfile.Gender.FEMALE
    return None


def registered_pool(address, zone, *, online_only=False):
    """Only registered coordinates count. Apply the same range before and after booking."""
    if (not address or address.deleted_at or not zone or not zone.is_active
            or not zone.city.is_active or not zone.city.booking_enabled
            or not valid_pin(address.latitude, address.longitude)):
        return WorkerProfile.objects.none()
    # Latitude provides a conservative prefilter. Longitude degrees vary with latitude.
    span = WORKER_RADIUS_METERS / 110_000
    lat = float(address.latitude)
    workers = WorkerProfile.objects.filter(
        status=WorkerProfile.Status.APPROVED, user__is_active=True,
        latitude__range=(lat - span, lat + span), longitude__isnull=False,
        schedules__is_active=True,
    ).exclude(user_id=address.user_id).distinct()
    if online_only:
        workers = workers.filter(is_online=True)
    ids = [worker.pk for worker in workers.only("id", "latitude", "longitude")
           if worker_in_range(worker, address)]
    return WorkerProfile.objects.filter(pk__in=ids)


def coverage_matrix(address, zone):
    """Return services and packages with approved coverage, irrespective of today's shift."""
    from apps.catalog.models import Service, ServiceVariant

    services = services_in_zone(Service.objects.all(), zone)
    from django.db.models import Q
    from .quality import valid_certificates
    links = WorkerService.objects.filter(
        service__in=services, worker__in=registered_pool(address, zone),
    ).filter(
        Q(service__quality_policy__isnull=True) | Q(service__quality_policy__requires_training_certificate=False)
        | Q(pk__in=valid_certificates().values("worker_service_id")),
    ).values_list("service_id", "service__requires_female_worker", "worker__gender",
                  "capabilities_verified", "capabilities", "service__quality_policy__requires_verified_capabilities")
    skills = {}
    for service_id, female, gender, verified, tasks, trained in links:
        if trained and not verified:
            continue
        if female and gender != WorkerProfile.Gender.FEMALE:
            continue
        skills.setdefault(service_id, []).append({t for t in (tasks or []) if isinstance(t, str)} if verified else set())

    with_packages, supported, variants = set(), set(), set()
    packages = ServiceVariant.objects.filter(
        service_id__in=list(skills), is_active=True,
    ).values_list("pk", "service_id", "included_tasks")
    for pk, service_id, tasks in packages:
        with_packages.add(service_id)
        required = {str(task).strip() for task in (tasks or []) if str(task).strip()}
        if any(required <= claim for claim in skills[service_id]):
            supported.add(service_id)
            variants.add(pk)
    return (set(skills) - with_packages) | supported, variants


def eligible_workers_for_service(service, *, address, required_tasks=None, online_only=True):
    """Return a pool for the current pin, never a stale saved zone."""
    from apps.catalog.models import Service

    zone = resolve_address_zone(address)
    if not services_in_zone(Service.objects.filter(pk=service.pk), zone).exists():
        return WorkerProfile.objects.none()
    queryset = registered_pool(address, zone, online_only=online_only).filter(
        worker_services__service=service,
    )
    if service.requires_female_worker:
        queryset = queryset.filter(gender=WorkerProfile.Gender.FEMALE)
    required = [str(task).strip() for task in (required_tasks or []) if str(task).strip()]
    policy = getattr(service, "quality_policy", None)
    if policy and policy.requires_training_certificate:
        from .quality import valid_certificates
        queryset = queryset.filter(pk__in=valid_certificates().filter(worker_service__service=service).values("worker_service__worker_id"))
    if required or (policy and policy.requires_verified_capabilities):
        # Filter one exact worker/service link, rather than independent reverse joins.
        links = WorkerService.objects.filter(service=service, capabilities_verified=True)
        if required:
            links = links.filter(capabilities__contains=required)
        queryset = queryset.filter(pk__in=links.values("worker_id"))
    # Backward compatibility: approved workers enrolled before capability
    # capture may still receive task-neutral service variants. Empty task lists
    # never qualify for a variant that declares required tasks.
    return queryset.distinct().select_related("user")


def worker_contact_access(assignment, *, at=None):
    """Return the server-enforced privacy window for an assigned worker.

    Exact address is available only after the worker accepts the assignment.
    Customer phone access additionally opens one hour before the current
    scheduled start. Re-reading the booking time on every request makes
    reschedules and timezone-aware datetimes apply immediately.
    """
    from datetime import timedelta
    from django.utils import timezone
    from apps.bookings.models import Booking

    booking = assignment.booking
    now = at or timezone.now()
    accepted = bool(assignment.accepted_at)
    active = booking.status in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS)
    worker_approved = assignment.worker.status == WorkerProfile.Status.APPROVED
    contact_available_at = (
        booking.scheduled_at - timedelta(hours=1)
        if accepted and active and worker_approved and booking.scheduled_at else None
    )
    address_available = accepted and active and worker_approved
    phone_available = bool(
        address_available
        and contact_available_at
        and now >= contact_available_at
    )
    return {
        "address_available": address_available,
        "contact_available_at": contact_available_at,
        "phone_available": phone_available,
    }
