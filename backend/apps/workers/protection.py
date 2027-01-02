"""Budgeted, opt-in finance protection for undisputed overdue fixed service pay.

Never change the amount owed by the customer. Do not advance against uncertain
cash collection, an open gateway checkout, extra work or a service dispute.
"""
from datetime import timedelta
from decimal import Decimal, InvalidOperation

from django.conf import settings
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from apps.bookings.models import Booking, BookingAssignment, Order, OrderItem
from apps.payments.models import Payment
from .models import WorkerEarning, WorkerProfile, WorkerProtectionBudget as Budget, WorkerProtectionCase as Case

ZERO = Decimal("0.00")


def limit():
    try:
        value = Decimal(str(settings.AIRWAY_WORKER_PROTECTION_MONTHLY_BUDGET))
        return value.quantize(Decimal("0.01")) if value.is_finite() and 0 < value <= Decimal("9999999999.99") else ZERO
    except (InvalidOperation, ValueError):
        return ZERO


def group_has_protection(order, group_id):
    cases = Case.objects.filter(earning__booking__order_item__order=order,
                                state__in=(Case.State.FUNDED, Case.State.RECOVERED))
    return cases.filter(earning__booking__appointment_group_id=group_id).exists()


def _eligible(order, booking, earning):
    from apps.bookings.market_operations import _open_collection_groups, active_dispute
    from apps.payments.stage_rules import completion_verified

    if (booking.status != Booking.Status.COMPLETED or not completion_verified(booking)
            or not booking.completed_at or booking.completed_at > timezone.now() - timedelta(hours=72)
            or active_dispute(booking) or booking.disputes.exists() or booking.payment_refunds.exists()
            or booking.extra_work_requests.exists() or hasattr(booking, "rework_source")
            or hasattr(booking, "recurring_wash_plan") or hasattr(booking, "recurring_wash_visit")):
        return False
    if (earning.status != WorkerEarning.Status.PENDING or earning.payment_id or earning.settlement_batch_id
            or earning.withdrawal_request_id or earning.extra_work_id or earning.adjustment_amount
            or earning.partial_paid_amount or earning.cancelled_assignment_id
            or not earning.net_amount or earning.net_amount <= 0
            or (booking.worker_payout_snapshot or {}).get("pricing_model") != "fixed_service_payout_v1"):
        return False
    assignment = getattr(booking, "assignment", None)
    if not assignment or assignment.worker_id != earning.worker_id:
        return False
    group = booking.appointment_group_id
    if not any(anchor.appointment_group_id == group for anchor, _, _ in _open_collection_groups(order)):
        return False
    # No new protection while another payment attempt or cash report may settle this group.
    pay_scope = Q(appointment_group_id=group) | Q(appointment_group__isnull=True)
    if order.payments.filter(pay_scope, stage=Payment.Stage.BALANCE).exists():
        return False
    if any(receipt.get("group_id") == group for receipt in (order.metadata or {}).get("cash_receipts_v1", [])):
        return False
    return True


def open_cases(order, group_id):
    """Called under parent lock by collection maintenance; no monetary action."""
    for earning in WorkerEarning.objects.filter(booking__order_item__order=order,
                                               booking__appointment_group_id=group_id,
                                               extra_work__isnull=True).select_related("booking"):
        if _eligible(order, earning.booking, earning):
            Case.objects.get_or_create(earning=earning, defaults={"amount": earning.net_amount})


@transaction.atomic
def approve(case_id, user):
    from apps.finance.services import record_worker_earning_payable, apply_worker_cod_remittance_offsets, apply_worker_recovery_offsets
    from apps.notifications.models import Notification

    if not (user.is_active and user.is_staff and user.has_perm("workers.manage_worker_payouts")):
        raise ValidationError("Finance payout permission required.")
    budget_limit = limit()
    if budget_limit <= 0:
        raise ValidationError("Worker protection funding is disabled until a monthly budget is approved.")
    ref = Case.objects.select_related("earning__booking__order_item").get(pk=case_id)
    order = Order.objects.select_for_update().get(pk=ref.earning.booking.order_item.order_id)
    booking = Booking.objects.select_for_update().get(pk=ref.earning.booking_id)
    WorkerProfile.objects.select_for_update().get(pk=ref.earning.worker_id)
    earning = WorkerEarning.objects.select_for_update().get(pk=ref.earning_id)
    case = Case.objects.select_for_update().get(pk=case_id)
    if case.state != Case.State.REVIEW or case.amount != earning.net_amount or not _eligible(order, booking, earning):
        raise ValidationError("Visit or settlement changed; no protection payout was released.")
    month = timezone.localdate().replace(day=1)
    Budget.objects.get_or_create(month=month)
    budget = Budget.objects.select_for_update().get(month=month)
    if budget.used_amount + case.amount > budget_limit:
        raise ValidationError("The approved monthly protection budget is exhausted.")
    budget.used_amount += case.amount
    budget.save(update_fields=["used_amount"])
    earning.status, earning.available_at, earning.hold_reason = WorkerEarning.Status.AVAILABLE, timezone.now(), ""
    earning.save(update_fields=["status", "available_at", "hold_reason", "updated_at"])
    record_worker_earning_payable(earning, funding_source="protection")
    case.state, case.approved_by, case.approved_at = Case.State.FUNDED, user, timezone.now()
    case.note = "Approved against AIRway funded protection budget; customer balance remains due."
    case.save(update_fields=["state", "approved_by", "approved_at", "note", "updated_at"])
    # Existing worker deductions remain authoritative.
    apply_worker_cod_remittance_offsets(earning=earning)
    apply_worker_recovery_offsets(earning=earning)
    Notification.objects.create(user=earning.worker.user, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                                title="Earning protection approved",
                                body="AIRway approved platform-funded service pay. See your earnings for the available balance and any existing deductions.",
                                data={"booking_id": booking.pk, "earning_id": earning.pk})


def apply_customer_settlement(booking, payment):
    """Called under order/booking/worker lock during existing earning sync."""
    from apps.finance.models import FinanceJournal
    from apps.finance.services import post_journal

    case = Case.objects.select_for_update().filter(earning__booking=booking, earning__extra_work__isnull=True).first()
    if not case:
        return None
    if case.state == Case.State.REVIEW:
        case.state, case.note = Case.State.CLOSED, "Customer settled before protection approval."
        case.save(update_fields=["state", "note", "updated_at"])
        return None
    if case.state not in (Case.State.FUNDED, Case.State.RECOVERED):
        return None
    earning = WorkerEarning.objects.select_for_update().get(pk=case.earning_id)
    if case.state == Case.State.RECOVERED:
        return earning
    if payment.method == Payment.Method.COD:
        # New cash is blocked for funded groups. Never duplicate retained cash.
        raise ValidationError("A protected worker earning has an unexpected cash receipt. Reconcile with finance.")
    if not FinanceJournal.objects.filter(idempotency_key=f"payment:{payment.pk}:capture",
                                        status=FinanceJournal.Status.POSTED).exists():
        raise ValidationError("Customer-funds journal has not been posted.")
    item = booking.order_item
    allocation = (item.order.metadata or {}).get("payment_allocation_v1", {})
    line_funding = sum((Decimal(str(row["amount"])) for key in ("advance", "balance")
                        for row in allocation.get(key, []) if row["order_item_id"] == item.pk), ZERO)
    amount = min(case.amount, earning.gross_amount, line_funding)
    if amount > 0:
        post_journal(
            idempotency_key=f"worker-protection:{case.pk}:customer-recovery",
            source_type="worker_protection_recovery", source_id=case.pk,
            description=f"Reclassify previously funded earning #{earning.pk} after customer settlement",
            lines=[
                {"account_code": "2030", "debit": amount, "credit": 0, "memo": "Customer funds allocated to funded service"},
                {"account_code": "5030", "debit": 0, "credit": amount, "memo": "Recover AIRway worker payout subsidy"},
            ], effective_at=payment.paid_at or timezone.now(),
            metadata={"earning_id": earning.pk, "payment_id": payment.pk, "currency": "INR"},
        )
    earning.payment = payment
    earning.save(update_fields=["payment", "updated_at"])
    case.state, case.recovered_amount = Case.State.RECOVERED, amount
    case.note = "Final payment received; existing worker payable was not recreated."
    case.save(update_fields=["state", "recovered_amount", "note", "updated_at"])
    return earning
