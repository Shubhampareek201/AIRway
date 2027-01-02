"""
Booking availability and slot management services.
Ensures no overlapping bookings and handles hold logic.
"""
from django.db import transaction
from django.utils import timezone
from datetime import timedelta

from apps.bookings.models import Booking
from apps.catalog.models import Service


class SlotConflictError(Exception):
    """Raised when a slot conflicts with existing bookings."""
    pass


class ServiceUnavailableError(Exception):
    """Raised when service is not available for booking."""
    pass


def _booking_intervals(
    start_at,
    duration_minutes: int,
    buffer_minutes: int,
    drop_at=None,
):
    """Return the service's occupied intervals, including configured buffer time."""
    duration = timedelta(minutes=max(int(duration_minutes or 0), 1))
    buffer = timedelta(minutes=max(int(buffer_minutes or 0), 0))
    intervals = [(start_at, start_at + duration + buffer)]
    if drop_at is not None:
        intervals.append((drop_at, drop_at + duration + buffer))
    return intervals


def _intervals_overlap(first, second) -> bool:
    """Half-open interval overlap: adjacent jobs are allowed when buffers permit."""
    return first[0] < second[1] and second[0] < first[1]


@transaction.atomic
def check_slot_availability(
    service: Service,
    scheduled_at: timezone.datetime,
    duration_minutes: int,
    booking_mode: str,
    drop_scheduled_at: timezone.datetime = None,
    exclude_booking_id: int = None,
    exclude_booking_ids=None,
    address=None,
    recurring_variant=None,
    recurring=False,
    worker_capacity=False,
    required_tasks=None,
    required_gender=None,
) -> bool:
    """
    Check whether a service slot overlaps an active booking.

    The current data model has service-level capacity (not per-worker slot
    inventory). Keep this limit local to the current service area.
    Both start and end bounds are checked, and each existing booking uses its
    own variant duration plus the service buffer.
    """
    from django.conf import settings
    use_worker_capacity = address is not None and worker_capacity and getattr(settings, "AIRWAY_WORKER_SLOT_CAPACITY", True)
    if use_worker_capacity:
        from .capacity import lock_reservation_pool
        lock_reservation_pool()

    # Serialize competing reservations for this service. When called inside
    # a booking/reschedule transaction, this lock remains held through commit.
    service = Service.objects.select_for_update().get(pk=service.pk)

    active_statuses = [
        Booking.Status.PENDING,
        Booking.Status.CONFIRMED,
        Booking.Status.ASSIGNED,
        Booking.Status.IN_PROGRESS,
    ]
    requested = _booking_intervals(
        scheduled_at,
        duration_minutes or service.duration_minutes or 60,
        service.buffer_minutes,
        drop_scheduled_at if booking_mode == Booking.BookingMode.PICKUP_DROP else None,
    )

    excluded_ids = set(exclude_booking_ids or [])
    if exclude_booking_id is not None:
        excluded_ids.add(exclude_booking_id)
    if use_worker_capacity:
        from .capacity import capacity_available
        from .dispatcher import DispatcherService
        workers = set(DispatcherService._get_eligible_workers(
            service=service, address=address, scheduled_at=scheduled_at,
            duration_minutes=duration_minutes, required_tasks=required_tasks,
            required_gender=required_gender, drop_scheduled_at=drop_scheduled_at,
            exclude_customer_id=address.user_id, exclude_booking_id=exclude_booking_id,
        ).values_list("pk", flat=True))
        if workers and not capacity_available(requested, workers, exclude_booking_ids=excluded_ids):
            raise SlotConflictError("No professional is available for this time and current reservations. Choose another slot.")
        return True

    existing_bookings = Booking.objects.filter(
        service=service, status__in=active_statuses
    )
    if excluded_ids:
        existing_bookings = existing_bookings.exclude(pk__in=excluded_ids)
    existing_bookings = (
        existing_bookings.select_related("variant", "service", "address")
        .only(
            "id", "scheduled_at", "drop_scheduled_at", "booking_mode",
            "service__duration_minutes", "service__buffer_minutes", "service__pricing_type",
            "pricing_snapshot",
            "variant__duration_minutes", "address__latitude", "address__longitude",
            "address__deleted_at",
        )
    )

    if address:
        from apps.core.coverage import active_zones, resolve_address_zone
        areas = list(active_zones())
        requested_area = resolve_address_zone(address, zones=areas)
        if not requested_area:
            raise SlotConflictError("Select an address in an active service area.")

    for existing in existing_bookings:
        existing_duration = (
            existing.variant.duration_minutes
            if existing.variant_id and existing.variant.duration_minutes
            else existing.service.duration_minutes
        ) or 60
        if existing.service.pricing_type != "per_unit":
            existing_duration *= max(int((existing.pricing_snapshot or {}).get("quantity", 1) or 1), 1)
        existing_intervals = _booking_intervals(
            existing.scheduled_at,
            existing_duration,
            existing.service.buffer_minutes,
            existing.drop_scheduled_at
            if existing.booking_mode == Booking.BookingMode.PICKUP_DROP
            else None,
        )
        if any(
            _intervals_overlap(candidate, occupied)
            for candidate in requested
            for occupied in existing_intervals
        ):
            if address and resolve_address_zone(existing.address, zones=areas) != requested_area:
                continue
            raise SlotConflictError("Slot is already booked. Please choose another time.")

    if recurring and not has_eligible_worker_for_slot(
        service, address, scheduled_at, duration_minutes, drop_scheduled_at=drop_scheduled_at,
        exclude_booking_id=exclude_booking_id, exclude_customer_id=address.user_id,
        required_tasks=recurring_variant.included_tasks if recurring_variant else [],
    ):
        raise SlotConflictError("No professional within 40 km can cover this visit. Choose another time.")
    return True


def check_service_available(
    service: Service,
    address=None,
    audience: str = "all",
) -> bool:
    """
    Check if service is available for the given address.
    """
    if not service.is_active:
        raise ServiceUnavailableError(f"Service '{service.title}' is not active.")

    if not service.category.is_active:
        raise ServiceUnavailableError(
            f"Service '{service.title}' is not available."
        )

    if address:
        from apps.core.coverage import resolve_address_zone
        from apps.workers.eligibility import coverage_matrix

        zone = resolve_address_zone(address)
        if not zone:
            raise ServiceUnavailableError("Select a map pin inside an active AIRway service area.")
        supported, _ = coverage_matrix(address, zone)
        if service.pk not in supported:
            raise ServiceUnavailableError(
                f"{service.title} isn't available at this address. Check another address or service."
            )

    return True


def get_available_slots(
    service: Service,
    date,
    count: int = 5,
) -> list:
    """
    Return standard local-hour slots that pass the same interval validation
    used by booking creation and the availability endpoint.
    """
    from datetime import time

    start_of_day = timezone.make_aware(
        timezone.datetime.combine(date, time(0, 0))
    )
    available_slots = []

    for hour in range(10, 22):
        slot_time = start_of_day.replace(hour=hour)
        try:
            check_slot_availability(
                service=service,
                scheduled_at=slot_time,
                duration_minutes=service.duration_minutes or 60,
                booking_mode=Booking.BookingMode.SCHEDULED,
            )
        except SlotConflictError:
            continue
        available_slots.append(hour)
        if len(available_slots) >= count:
            break

    return available_slots


def has_eligible_worker_for_slot(
    service,
    address,
    scheduled_at,
    duration_minutes,
    required_gender=None,
    drop_scheduled_at=None,
    exclude_customer_id=None,
    required_tasks=None,
    exclude_booking_id=None,
):
    """Check whether at least one eligible worker can cover this exact slot."""
    if not address:
        return False

    from apps.bookings.dispatcher import DispatcherService

    return DispatcherService._get_eligible_workers(
        service=service,
        address=address, required_tasks=required_tasks,
        exclude_booking_id=exclude_booking_id,
        scheduled_at=scheduled_at,
        duration_minutes=duration_minutes,
        drop_scheduled_at=drop_scheduled_at,
        exclude_customer_id=exclude_customer_id,
        required_gender=required_gender,
    ).exists()


def create_worker_offers_for_booking(booking: Booking) -> list:
    """
    Create worker offers for eligible workers for a given booking.

    Delegates to DispatcherService for the actual dispatch logic.

    Eligibility criteria:
    - Worker profile is approved
    - Worker is online
    - Worker offers the required service
    - Worker is in the same zone as the booking address
    - Worker doesn't have blocking leave for the scheduled time
    - Worker schedule covers the scheduled time

    Uses DispatcherService which supports batch dispatch:
    - Max 5 workers per batch
    - Max 3 batches (15 total offers)
    - 5-minute offer expiry

    Works with PENDING and CONFIRMED booking statuses to support
    auto-dispatch on booking creation.

    Returns list of created WorkerOffer instances.
    """
    from apps.bookings.dispatcher import DispatcherService

    return DispatcherService.dispatch_offers(booking)