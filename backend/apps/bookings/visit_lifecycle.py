"""Scheduled visit maintenance. A read of My Bookings never changes a payment."""
import logging
from datetime import timedelta

from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from apps.notifications.models import Notification
from apps.payments.models import Payment
from .dispatcher import DispatcherService
from .follow_up import (
    WAITING, customer_notice, queue_refund, record_dispatch_gap, request_visit_review, run_refund,
)
from .models import (
    AppointmentGroup, Booking, BookingAssignment, BookingFollowUp, BookingStatusHistory,
    DispatchConfiguration, Order, OrderItem, RecurringWashPlan, RecurringWashVisit, WorkerOffer,
)
from .offer_alerts import ALERT_INTERVAL, RETRYABLE, availability_notice_at, refresh_matches
from .visit_codes import retire_codes

logger = logging.getLogger(__name__)
UNSTARTED = (*WAITING, Booking.Status.ASSIGNED)


def _review_visit(rows, assignments, order, now, grace):
    """Keep the original assignment and all financial records for staff review."""
    if any(a.started_at or a.completed_at or a.start_otp_verified_at for a in assignments):
        return
    if rows[0].scheduled_at + grace > now:
        return
    if any(a.arrived_at for a in assignments) and not rows[0].visit_overdue:
        return
    opened = False
    for booking in rows:
        created = request_visit_review(
            booking, "visit_not_started",
            "Check arrival and start records with both parties. No automatic cancellation or refund.",
        )
        opened |= created
    if not opened:
        return
    customer_notice(
        rows[0], order, "booking_review", "We’re checking your appointment",
        "The service hasn’t been marked as started. AIRway will review the visit. No new payment is needed.",
    )
    for user_id in {a.worker.user_id for a in assignments}:
        Notification.objects.create(
            user_id=user_id, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Appointment needs review",
            body=f"Service #{rows[0].pk} hasn’t started. Please contact AIRway support.",
            data={"booking_id": rows[0].pk, "notification_kind": "booking_review"},
        )


def _expire_unassigned(rows, order, visit, now, paid):
    """The refund ledger treats expiry as a platform cancellation, never a customer no-show."""
    ids = [row.pk for row in rows]
    scope = Q(booking_id__in=ids)
    if rows[0].appointment_group_id:
        scope |= Q(appointment_group_id=rows[0].appointment_group_id)
    if order:
        scope |= Q(order=order)
    offers = WorkerOffer.objects.filter(scope)
    if (offers.filter(status=WorkerOffer.Status.ACCEPTED).exists()
            or any(b.work_evidence.exists() or b.disputes.exists() or hasattr(b, "rework_source")
                   for b in rows)):
        for row in rows:
            request_visit_review(row, "visit_not_started", "Check prior assignment or work records before settlement.")
        return
    offers.filter(status__in=RETRYABLE).update(
        status=WorkerOffer.Status.EXPIRED, responded_at=now, updated_at=now,
    )
    retire_codes(rows, "service_start_otp")
    for booking in rows:
        previous = booking.status
        booking.status, booking.cancelled_at = Booking.Status.CANCELLED, now
        booking.cancellation_reason, booking.cancelled_by = Booking.EXPIRED_REASON, None
        booking.save(update_fields=["status", "cancelled_at", "cancellation_reason", "cancelled_by", "updated_at"])
        BookingStatusHistory.objects.create(
            booking=booking, from_status=previous, to_status=booking.status,
            note="Slot expired without an assignment. No customer cancellation fee.",
        )
        if visit:
            # Visit one is also the payment anchor for the entire subscription.
            # Never send a plan payment through the individual service refund path.
            visit.status = RecurringWashVisit.Status.SKIPPED
            visit.save(update_fields=["status", "updated_at"])
            request_visit_review(booking, "missed_prepaid_visit",
                                 f"Review only visit #{visit.visit_number} of plan #{visit.plan_id}.")
        elif paid:
            queue_refund(booking, platform=True)
            transaction.on_commit(lambda pk=booking.pk: run_refund(pk), robust=True)
    if order and not visit:
        remaining = order.items.exclude(booking__status=Booking.Status.CANCELLED).exists()
        order.status = Order.Status.PARTIALLY_CANCELLED if remaining else Order.Status.CANCELLED
        order.save(update_fields=["status", "updated_at"])
    body = f"No professional confirmed your {timezone.localtime(rows[0].scheduled_at):%d %b, %I:%M %p} visit. "
    if visit:
        body += "AIRway will review this prepaid visit. Your other visits are unchanged."
    elif paid:
        body += "No cancellation fee applies. We’re checking your refund for this visit."
    else:
        body += "No cancellation fee applies."
    customer_notice(rows[0], visit.plan.order if visit else order, "booking_expired",
                    "Appointment expired", body)


@transaction.atomic
def process_visit(booking_id, config):
    """Serialize with acceptance, cancellation and rescheduling. Recheck state after locking."""
    parent_id = OrderItem.objects.filter(booking_id=booking_id).values_list("order_id", flat=True).first()
    order = Order.objects.select_for_update().get(pk=parent_id) if parent_id else None
    if order and order.status == Order.Status.CANCELLED:
        return
    group_id = Booking.objects.filter(pk=booking_id).values_list("appointment_group_id", flat=True).first()
    group = AppointmentGroup.objects.select_for_update().get(pk=group_id) if group_id else None
    visit = RecurringWashVisit.objects.select_for_update().filter(booking_id=booking_id).first()
    if visit and (visit.status != RecurringWashVisit.Status.BOOKED or visit.plan.status not in (
        RecurringWashPlan.Status.PAID_PENDING_SETUP, RecurringWashPlan.Status.ACTIVE,
    )):
        return
    query = Booking.objects.select_for_update(of=("self",)).select_related(
        "service__category", "variant", "address__zone__city",
    ).exclude(status=Booking.Status.CANCELLED)
    rows = list((query.filter(appointment_group=group) if group else query.filter(pk=booking_id)).order_by("pk"))
    if not rows or any(b.status not in UNSTARTED or b.completed_at for b in rows):
        return
    slot = group.scheduled_at if group else rows[0].scheduled_at
    if any(b.scheduled_at != slot for b in rows) or (group and group.order_id != parent_id):
        return
    if not visit and hasattr(rows[0], "recurring_wash_plan"):
        return
    assignments = list(BookingAssignment.objects.select_for_update(of=("self",)).filter(
        booking__in=rows).select_related("worker"))
    now = timezone.now()
    if assignments or any(row.status == Booking.Status.ASSIGNED for row in rows):
        _review_visit(rows, assignments, order, now, timedelta(minutes=config.no_show_grace_minutes))
        return
    paid = DispatcherService.has_verified_worker_payment(order=order, booking=rows[0])
    if not paid and not visit:
        # Unpaid parent checkouts have their own hold/timeout and late-capture guard.
        if order or slot > now or Payment.objects.filter(
            booking=rows[0], status__in=(Payment.Status.PENDING, Payment.Status.PAID),
        ).exists():
            return
    if slot <= now:
        _expire_unassigned(rows, order, visit, now, paid)
        return
    scope = Q(appointment_group=group) if group else Q(booking=rows[0], appointment_group__isnull=True)
    offers = list(WorkerOffer.objects.select_for_update(of=("self",)).filter(
        scope, order__isnull=True, status__in=RETRYABLE,
    ).select_related("worker__user").order_by("offered_at", "pk"))
    if offers and config.is_enabled:
        refresh_matches(rows, offers, order, visit, now)
    # No eligible worker may have existed when the customer paid. The visit
    # still needs an availability notice, even without a single invitation.
    first_offer = offers[0].offered_at if offers else max(row.updated_at for row in rows)
    if now >= availability_notice_at(first_offer, slot):
        for row in rows:
            record_dispatch_gap(row, order, first_offer=first_offer)


def process_booking_requests():
    """One pass, safe to repeat after a missed tick. Never burst-send missed rounds."""
    config = DispatchConfiguration.get_solo()
    now = timezone.now()
    assigned = Q(status=Booking.Status.ASSIGNED) | Q(assignment__isnull=False)
    overdue = Q(scheduled_at__lte=now) & ~assigned
    review = BookingFollowUp.objects.filter(
        kind=BookingFollowUp.Kind.DISPATCH, reason="visit_not_started",
    ).values("booking_id")
    late = (assigned & Q(scheduled_at__lte=now - timedelta(minutes=config.no_show_grace_minutes))
            & ~Q(pk__in=review))
    notified = BookingFollowUp.objects.filter(
        kind=BookingFollowUp.Kind.DISPATCH, reason="no_match",
    ).exclude(state=BookingFollowUp.State.DONE).values("booking_id")
    captured = Payment.objects.filter(
        status=Payment.Status.PAID, stage__in=(Payment.Stage.ADVANCE, Payment.Stage.LEGACY),
    )
    upcoming = (
        Q(scheduled_at__gt=now, scheduled_at__lte=now + timedelta(days=1))
        & ~assigned & ~Q(pk__in=notified)
        & (Q(order_item__order_id__in=captured.values("order_id"))
           | Q(pk__in=captured.values("booking_id")))
    )
    due = WorkerOffer.objects.filter(
        status__in=RETRYABLE, order__isnull=True, booking__scheduled_at__gt=now,
    ).filter(
        Q(last_match_check_at__lte=now - ALERT_INTERVAL)
        | Q(last_match_check_at__isnull=True, offered_at__lte=now - ALERT_INTERVAL)
        | Q(booking__customer_answers__has_key="_airway_repeat_booking_id",
            batch_number=1, last_match_check_at__isnull=True,
            offered_at__lte=now - timedelta(minutes=5))
    ).values("booking_id")
    keys = Booking.objects.filter(status__in=UNSTARTED).filter(
        overdue | late | upcoming | Q(pk__in=due),
    ).order_by("scheduled_at", "pk").values_list("pk", "appointment_group_id")
    groups = set()
    for pk, group_id in keys.iterator(chunk_size=200):
        if group_id and group_id in groups:
            continue
        try:
            process_visit(pk, config)
            if group_id:
                groups.add(group_id)
        except Exception:
            logger.exception("Could not process booking %s. Will retry next tick.", pk)
