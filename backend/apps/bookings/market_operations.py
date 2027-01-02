"""Operational follow-ups; never debit a customer or promise an unapproved payout.

All notices are persisted under the order/booking lock and use the existing
notification/follow-up queues. Reward records retain their original references.
"""
import logging
from datetime import timedelta
from decimal import Decimal

from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from apps.bookings.models import Booking, BookingAssignment, BookingDispute, BookingFollowUp as Case, Order, OrderItem
from apps.payments.models import Payment, PaymentRefund

logger = logging.getLogger(__name__)


def active_dispute(booking):
    return booking.disputes.filter(status__in=(BookingDispute.Status.OPEN, BookingDispute.Status.IN_REVIEW)).exists()


def settled_for_reward(booking):
    """Require verified completion plus this service's captured base payment."""
    from apps.payments.stage_rules import completion_verified
    from apps.workers.earnings import _get_paid_base_payment

    if not completion_verified(booking) or active_dispute(booking):
        return False
    if booking.cancelled_at or booking.payment_refunds.exclude(status=PaymentRefund.Status.FAILED).exists():
        return False
    if getattr(booking, "rework_source", None) is not None:
        return False
    paid, item = _get_paid_base_payment(booking)
    if paid is None:
        # A prepaid recurring visit does not create a new payment.
        visit = getattr(booking, "recurring_wash_visit", None)
        if visit and visit.status == visit.Status.COMPLETED and visit.prepaid_amount > 0:
            paid = visit.plan.order.payments.filter(
                stage__in=(Payment.Stage.BALANCE, Payment.Stage.LEGACY), status=Payment.Status.PAID,
            ).order_by("-paid_at", "-pk").first()
    if not paid:
        return False
    if paid.refunds.filter(booking=booking).exclude(status=PaymentRefund.Status.FAILED).exists():
        return False
    if paid.method == Payment.Method.COD:
        # A customer acknowledgement is not a remittance to AIRway.
        from apps.finance.models import CODCashAllocation
        if not CODCashAllocation.objects.filter(
            payment=paid, status__in=(CODCashAllocation.Status.REMITTED, CODCashAllocation.Status.RECONCILED),
        ).exists():
            return False
    return True


def enqueue_rewards(booking):
    # Enqueue only newly completed bookings; no retrospective award migration.
    Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.REWARDS,
        defaults={"reason": "awaiting_settlement"},
    )
    transaction.on_commit(lambda: process_reward(booking.pk), robust=True)


def retry_rewards_after_capture(booking_ids):
    ids = list(Case.objects.filter(
        booking_id__in=booking_ids, kind=Case.Kind.REWARDS,
    ).exclude(state=Case.State.DONE).values_list("booking_id", flat=True))
    for booking_id in ids:
        transaction.on_commit(lambda pk=booking_id: process_reward(pk), robust=True)


@transaction.atomic
def process_reward(booking_id):
    order_id = OrderItem.objects.filter(booking_id=booking_id).values_list("order_id", flat=True).first()
    if not order_id:
        from .models import RecurringWashVisit
        order_id = RecurringWashVisit.objects.filter(booking_id=booking_id).values_list("plan__order_id", flat=True).first()
    if order_id:
        Order.objects.select_for_update().get(pk=order_id)
    booking = Booking.objects.select_for_update().get(pk=booking_id)
    case = Case.objects.select_for_update().filter(booking=booking, kind=Case.Kind.REWARDS).first()
    if not case or case.state == Case.State.DONE:
        return False
    if booking.status == Booking.Status.CANCELLED or getattr(booking, "rework_source", None) is not None:
        case.state, case.reason = Case.State.DONE, "not_eligible"
        case.save(update_fields=["state", "reason", "updated_at"])
        return False
    if not settled_for_reward(booking):
        case.state = Case.State.REVIEW if active_dispute(booking) or booking.payment_refunds.exists() else Case.State.OPEN
        case.reason = "settlement_review" if case.state == Case.State.REVIEW else "awaiting_settlement"
        case.next_attempt_at = timezone.now() + timedelta(hours=1)
        case.save(update_fields=["state", "reason", "next_attempt_at", "updated_at"])
        return False

    from apps.accounts.referrals import reward_referral_for_first_completed_booking
    from apps.workers.missions import award_mission_reward_for_completed_booking

    # Existing reference keys and transaction guards are retained.
    reward_referral_for_first_completed_booking(booking)
    award_mission_reward_for_completed_booking(booking)
    case.state, case.reason = Case.State.DONE, "settled"
    case.save(update_fields=["state", "reason", "updated_at"])
    return True


def _open_collection_groups(order):
    """Only completed, undisputed staged balances that can be paid now."""
    from apps.payments.customer_money import order_money
    from apps.payments.stage_rules import completion_verified

    if order.status == Order.Status.CANCELLED:
        return
    _, group_money = order_money(order)
    for group_id, money in group_money.items():
        if not money.get("ready_for_balance") or Decimal(money["balance_due"]) <= 0:
            continue
        members = list(order.items.filter(booking__appointment_group_id=group_id)
                       .exclude(booking__status=Booking.Status.CANCELLED)
                       .select_related("booking__completion_otp").order_by("booking_id"))
        if not members or any(not completion_verified(item.booking) or active_dispute(item.booking)
                              for item in members):
            continue
        completed_at = max((item.booking.completed_at for item in members if item.booking.completed_at), default=None)
        if completed_at:
            yield members[0].booking, completed_at, money["balance_due"]


def overdue_order(customer, *, hours):
    """Return one undisputed overdue order; an uncertain gateway/cash state never blocks booking."""
    if hours <= 0:
        return None
    cutoff = timezone.now() - timedelta(hours=hours)
    orders = Order.objects.filter(
        customer=customer, items__booking__status=Booking.Status.COMPLETED,
        items__booking__completed_at__lte=cutoff,
    ).exclude(status=Order.Status.CANCELLED).distinct()
    for order in orders.iterator():
        if any(completed_at <= cutoff for _, completed_at, _ in _open_collection_groups(order)):
            return order
    return None


@transaction.atomic
def process_collection(order_id):
    from .follow_up import _notify_staff, customer_notice
    order = Order.objects.select_for_update().get(pk=order_id)
    now = timezone.now()
    active_ids = set()
    for booking, completed_at, amount in _open_collection_groups(order):
        active_ids.add(booking.pk)
        age = now - completed_at
        if age < timedelta(hours=24):
            continue
        case, _ = Case.objects.get_or_create(
            booking=booking, kind=Case.Kind.COLLECTION,
            defaults={"reason": "balance_due", "next_attempt_at": now},
        )
        if case.state == Case.State.DONE:
            # A prior review can have paused while payment was being checked.
            case.state = Case.State.OPEN
        if case.attempts == 0:
            customer_notice(booking, order, "balance_reminder", "Your final balance is due",
                            f"₹{amount} remains due for this completed appointment. Open the order to pay or contact AIRway if there is a problem.")
            case.attempts = 1
        if age >= timedelta(hours=72):
            from apps.workers.protection import open_cases
            open_cases(order, booking.appointment_group_id)
        if age >= timedelta(hours=72) and case.attempts < 2:
            _notify_staff(case, "Completed appointment awaiting balance",
                          f"Booking #{booking.pk} still has an undisputed payable balance. Review payment and worker earnings.")
            case.attempts = 2
            case.state = Case.State.REVIEW
        case.save(update_fields=["state", "attempts", "updated_at"])
    Case.objects.filter(
        booking__order_item__order=order, kind=Case.Kind.COLLECTION,
    ).exclude(booking_id__in=active_ids).exclude(state=Case.State.DONE).update(
        state=Case.State.DONE, updated_at=now,
    )


@transaction.atomic
def process_reminder(booking_id):
    from .follow_up import customer_notice
    now = timezone.now()
    booking = Booking.objects.select_for_update().filter(
        pk=booking_id, status__in=(Booking.Status.ASSIGNED, Booking.Status.CONFIRMED),
        scheduled_at__gt=now, scheduled_at__lte=now + timedelta(hours=24),
    ).first()
    if not booking:
        return
    assignment = BookingAssignment.objects.filter(booking=booking).select_related("worker__user").first()
    if not assignment or assignment.arrived_at:
        return
    if booking.appointment_group_id and Booking.objects.filter(
        appointment_group_id=booking.appointment_group_id,
        status__in=(Booking.Status.ASSIGNED, Booking.Status.CONFIRMED),
        pk__lt=booking.pk,
    ).exists():
        return
    item = getattr(booking, "order_item", None)
    if item:
        from .dispatcher import DispatcherService
        if not DispatcherService.has_verified_worker_payment(order=item.order):
            return
    else:
        visit = getattr(booking, "recurring_wash_visit", None)
        if not visit and not Payment.objects.filter(booking=booking, status=Payment.Status.PAID).exists():
            return
    slot = booking.scheduled_at.isoformat()
    case, _ = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.REMINDER,
        defaults={"reason": "scheduled_visit", "note": slot},
    )
    if case.note != slot:
        case.note, case.attempts = slot, 0
    milestone = 2 if booking.scheduled_at <= now + timedelta(hours=2) else 1
    if case.attempts < milestone:
        time_text = timezone.localtime(booking.scheduled_at).strftime("%d %b, %I:%M %p")
        customer_notice(booking, item.order if item else None, "appointment_reminder", "Upcoming AIRway visit",
                        f"Your appointment is scheduled for {time_text}. Open the booking for current details.")
        from apps.notifications.models import Notification
        Notification.objects.create(
            user=assignment.worker.user, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Upcoming AIRway assignment", body=f"Your assigned visit is scheduled for {time_text}. Check your job details.",
            data={"booking_id": booking.pk, "assignment_id": assignment.pk, "notification_kind": "appointment_reminder"},
        )
        case.attempts, case.state = milestone, Case.State.DONE if milestone == 2 else Case.State.OPEN
        case.save(update_fields=["note", "attempts", "state", "updated_at"])


@transaction.atomic
def process_dispute_sla(dispute_id):
    from .follow_up import _notify_staff
    dispute = BookingDispute.objects.select_for_update().get(pk=dispute_id)
    reason = f"dispute_{dispute.pk}"
    case, _ = Case.objects.get_or_create(
        booking_id=dispute.booking_id, kind=Case.Kind.DISPUTE,
        defaults={"reason": reason},
    )
    if case.reason != reason:
        case.reason, case.attempts, case.state = reason, 0, Case.State.OPEN
    if dispute.status not in (BookingDispute.Status.OPEN, BookingDispute.Status.IN_REVIEW):
        case.state = Case.State.DONE
    else:
        safety = dispute.category == BookingDispute.Category.SAFETY
        due = dispute.created_at + timedelta(hours=settings.AIRWAY_COMPLAINT_REVIEW_HOURS)
        case.next_attempt_at = due
        if safety and case.attempts == 0:
            _notify_staff(case, "Urgent safety concern", f"Dispute #{dispute.pk} requires immediate review.")
            case.attempts = 1
            case.state = Case.State.REVIEW
        if timezone.now() >= due and case.attempts < 2:
            _notify_staff(case, "Complaint review overdue", f"Dispute #{dispute.pk} is unresolved. Review the case and provide an update.")
            case.attempts = 2
            case.state = Case.State.REVIEW
    case.save(update_fields=["reason", "attempts", "state", "next_attempt_at", "updated_at"])


@transaction.atomic
def review_reward_after_refund(booking_id):
    from .follow_up import _notify_staff
    booking = Booking.objects.select_for_update().get(pk=booking_id)
    if not booking.payment_refunds.exclude(status=PaymentRefund.Status.FAILED).exists():
        return
    case, created = Case.objects.get_or_create(
        booking=booking, kind=Case.Kind.REWARD_REVIEW,
        defaults={"reason": "refund_after_reward", "state": Case.State.REVIEW},
    )
    if created:
        _notify_staff(case, "Refund after reward settlement",
                      f"Booking #{booking.pk} needs reward reconciliation. Check existing credits before any adjustment; no automatic clawback was made.")


def run_market_follow_ups():
    """A failed reward/notice never blocks other jobs."""
    now = timezone.now()
    reward_ids = Case.objects.filter(
        kind=Case.Kind.REWARDS, next_attempt_at__lte=now,
    ).exclude(state=Case.State.DONE).order_by("next_attempt_at", "pk").values_list("booking_id", flat=True)[:100]
    order_ids = Order.objects.filter(
        Q(items__booking__status=Booking.Status.COMPLETED,
          items__booking__completed_at__lte=now - timedelta(hours=24),
          payments__stage=Payment.Stage.ADVANCE, payments__status=Payment.Status.PAID)
        & ~Q(status__in=(Order.Status.CANCELLED, Order.Status.PAID))
        | Q(items__booking__follow_ups__kind=Case.Kind.COLLECTION,
            items__booking__follow_ups__state__in=(Case.State.OPEN, Case.State.REVIEW)),
    ).order_by("pk").distinct().values_list("pk", flat=True)
    Case.objects.filter(kind=Case.Kind.REMINDER, state=Case.State.OPEN).exclude(
        booking__status__in=(Booking.Status.ASSIGNED, Booking.Status.CONFIRMED),
        booking__scheduled_at__gt=now,
    ).update(state=Case.State.DONE, updated_at=now)
    reminder_ids = Booking.objects.filter(
        status__in=(Booking.Status.ASSIGNED, Booking.Status.CONFIRMED), assignment__isnull=False,
        scheduled_at__gt=now, scheduled_at__lte=now + timedelta(hours=24),
    ).order_by("scheduled_at", "pk").values_list("pk", flat=True)
    dispute_ids = BookingDispute.objects.filter(
        status__in=(BookingDispute.Status.OPEN, BookingDispute.Status.IN_REVIEW),
    ).values_list("pk", flat=True)
    Case.objects.filter(kind=Case.Kind.DISPUTE).exclude(state=Case.State.DONE).exclude(
        booking__disputes__status__in=(BookingDispute.Status.OPEN, BookingDispute.Status.IN_REVIEW),
    ).update(state=Case.State.DONE, updated_at=now)
    refund_review_ids = Case.objects.filter(
        kind=Case.Kind.REWARDS, state=Case.State.DONE, reason="settled",
        booking__payment_refunds__isnull=False,
    ).filter(booking_id__in=PaymentRefund.objects.exclude(status=PaymentRefund.Status.FAILED).values("booking_id")).exclude(
        booking__follow_ups__kind=Case.Kind.REWARD_REVIEW,
    ).distinct().values_list("booking_id", flat=True)
    for handler, ids in ((process_reward, reward_ids), (process_collection, order_ids),
                         (process_reminder, reminder_ids), (process_dispute_sla, dispute_ids),
                         (review_reward_after_refund, refund_review_ids)):
        for pk in ids.iterator():
            try:
                handler(pk)
            except Exception:
                logger.exception("Marketplace follow-up %s failed for local record %s", handler.__name__, pk)
