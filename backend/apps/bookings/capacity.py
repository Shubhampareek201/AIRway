"""Worker-backed reservation checks for new checkout.

Pending bookings reserve capacity, not a named professional. Existing
assignments, radius, skill, shift and leave rules stay in DispatcherService.
A conservative matching pass proves distinct eligible workers for concurrent
pending visits; it never allocates or sends an offer by itself.
"""
from datetime import timedelta

from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from .models import Booking, DispatchConfiguration


def lock_reservation_pool():
    # One lock before the service-row locks serializes new reservation writes
    # across categories (a worker may cover more than one service).
    DispatchConfiguration.get_solo()
    DispatchConfiguration.objects.select_for_update().get(pk=1)


def _duration(booking):
    base = (booking.variant.duration_minutes if booking.variant_id and booking.variant.duration_minutes
            else booking.service.duration_minutes) or 60
    quantity = max(int((booking.pricing_snapshot or {}).get("quantity", 1) or 1), 1)
    return base * (1 if booking.service.pricing_type == "per_unit" else quantity)


def pending_intervals(rows):
    from .services import _booking_intervals
    if len(rows) > 1:
        start = rows[0].scheduled_at
        occupied = [(start, start + timedelta(minutes=sum(
            _duration(row) + max(int(row.service.buffer_minutes or 0), 0) for row in rows
        )))]
        for row in rows:
            if row.booking_mode == Booking.BookingMode.PICKUP_DROP and row.drop_scheduled_at:
                occupied.extend(_booking_intervals(row.drop_scheduled_at, _duration(row), row.service.buffer_minutes))
        return occupied
    row = rows[0]
    return _booking_intervals(row.scheduled_at, _duration(row), row.service.buffer_minutes,
                              row.drop_scheduled_at if row.booking_mode == Booking.BookingMode.PICKUP_DROP else None)


def _candidates(rows):
    from .dispatcher import DispatcherService
    from apps.workers.eligibility import required_worker_gender_for_booking
    if len(rows) > 1:
        return set(DispatcherService.appointment_worker_ids(rows, rows[0].scheduled_at))
    row = rows[0]
    try:
        gender = required_worker_gender_for_booking(row.service, row.customer_answers or {})
    except ValueError:
        return set()
    return set(DispatcherService._get_eligible_workers(
        service=row.service, address=row.address, scheduled_at=row.scheduled_at,
        duration_minutes=_duration(row), required_gender=gender,
        required_tasks=row.variant.included_tasks if row.variant_id else [],
        drop_scheduled_at=row.drop_scheduled_at if row.booking_mode == Booking.BookingMode.PICKUP_DROP else None,
        exclude_booking_id=row.pk, exclude_customer_id=row.customer_id,
    ).values_list("pk", flat=True))


def _distinct_workers(sets):
    """Iterative augmenting paths; prevents counting one worker twice."""
    worker_to_visit = {}
    visit_to_worker = {}
    for root in sorted(range(len(sets)), key=lambda i: len(sets[i])):
        queue = [root]
        seen_visits = {root}
        via_worker = {}
        free = None
        for visit in queue:
            for worker in sorted(sets[visit]):
                if worker in via_worker:
                    continue
                via_worker[worker] = visit
                occupied = worker_to_visit.get(worker)
                if occupied is None:
                    free = worker
                    break
                if occupied not in seen_visits:
                    seen_visits.add(occupied)
                    queue.append(occupied)
            if free is not None:
                break
        if free is None:
            return False
        while free is not None:
            visit = via_worker[free]
            previous = visit_to_worker.get(visit)
            worker_to_visit[free] = visit
            visit_to_worker[visit] = free
            free = previous
    return True


def capacity_available(requested_intervals, requested_workers, *, exclude_booking_ids=()):
    """Check overlapping reservations across services, not just catalogue titles.

    Existing assignments have already been excluded by dispatcher eligibility.
    Count one pending shared appointment once. Treat simultaneous overlapping
    pending demand conservatively; leave unaffected unrelated worker pools out.
    """
    from .services import _intervals_overlap
    if not requested_workers:
        return False
    end = max(right for _, right in requested_intervals)
    existing = Booking.objects.filter(
        status__in=(Booking.Status.PENDING, Booking.Status.CONFIRMED),
        assignment__isnull=True, scheduled_at__gt=timezone.now(),
    ).filter(Q(scheduled_at__lt=end) | Q(drop_scheduled_at__lt=end)).exclude(
        pk__in=exclude_booking_ids,
    ).select_related("service", "variant", "address", "appointment_group").order_by("pk")
    groups = {}
    for booking in existing:
        key = ("group", booking.appointment_group_id) if booking.appointment_group_id else ("line", booking.pk)
        groups.setdefault(key, []).append(booking)
    pools = []
    for rows in groups.values():
        if not any(_intervals_overlap(req, occupied) for req in requested_intervals
                   for occupied in pending_intervals(rows)):
            continue
        workers = _candidates(rows)
        if workers:
            pools.append(workers)
    relevant = [set(requested_workers)]
    connected = set(requested_workers)
    # A pool with overlapping candidates can consume the same capacity even
    # when its catalogue service is different.
    while pools:
        linked = [pool for pool in pools if pool & connected]
        if not linked:
            break
        for pool in linked:
            relevant.append(pool)
            connected.update(pool)
        pools = [pool for pool in pools if pool not in linked]
    return _distinct_workers(relevant)


def validate_checkout_groups(bookings):
    """Recheck all persisted cart groups before the transaction commits."""
    from .services import SlotConflictError
    groups = {}
    for booking in bookings:
        key = booking.appointment_group_id or ("line", booking.pk)
        groups.setdefault(key, []).append(booking)
    for rows in groups.values():
        if not capacity_available(pending_intervals(rows), _candidates(rows),
                                  exclude_booking_ids=[row.pk for row in rows]):
            raise SlotConflictError("No professional can cover this appointment with the current reservations. Choose another time.")
