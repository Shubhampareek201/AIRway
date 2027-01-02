from datetime import timedelta
import re
from decimal import Decimal, ROUND_HALF_UP

from django.db import transaction
from django.db.models import Q
from django.core.exceptions import ValidationError
from django.utils import timezone

from apps.bookings.models import (
    Booking,
    BookingAssignment,
    BookingExtraWork,
    OrderItem,
)
from apps.payments.models import Payment, PaymentRefund, RefundFinanceReview
from .models import WorkerEarning, WorkerPayoutSettlement, WorkerProfile, WorkerWithdrawalRequest, WorkerWithdrawalRequestItem


REFUND_HOLD_STATUSES = (
    PaymentRefund.Status.PENDING,
    PaymentRefund.Status.PROCESSING,
    PaymentRefund.Status.PROCESSED,
)

OPEN_REFUND_FINANCE_REVIEW_STATUSES = (
    RefundFinanceReview.Status.OPEN,
    RefundFinanceReview.Status.IN_REVIEW,
)


def _refund_review_earning_ids(earnings):
    earning_ids = [earning.pk for earning in earnings]
    if not earning_ids:
        return set()
    reviews = RefundFinanceReview.objects.filter(
        status__in=OPEN_REFUND_FINANCE_REVIEW_STATUSES
    )
    booking_ids = set(
        reviews.filter(
            refund__booking__worker_earnings__id__in=earning_ids
        ).values_list("refund__booking__worker_earnings__id", flat=True)
    )
    extra_work_ids = set(
        reviews.filter(
            refund__extra_work__worker_earnings__id__in=earning_ids
        ).values_list("refund__extra_work__worker_earnings__id", flat=True)
    )
    return booking_ids | extra_work_ids


def _worker_has_open_refund_finance_review(worker_id):
    return RefundFinanceReview.objects.filter(
        status__in=OPEN_REFUND_FINANCE_REVIEW_STATUSES
    ).filter(
        Q(refund__booking__worker_earnings__worker_id=worker_id)
        | Q(refund__extra_work__worker_earnings__worker_id=worker_id)
    ).exists()


def _upsert_worker_earning(booking, worker, payment, gross_amount, extra_work=None):
    existing_query = WorkerEarning.objects.select_for_update().filter(
        booking=booking,
        extra_work=extra_work,
    )
    existing = existing_query.first()
    if existing and existing.status in (WorkerEarning.Status.PAID, WorkerEarning.Status.RECOVERED):
        return existing

    refunds = PaymentRefund.objects.filter(
        booking=booking,
        status__in=REFUND_HOLD_STATUSES,
    )
    refunds = (
        refunds.filter(Q(extra_work=extra_work) | Q(extra_work__isnull=True))
        if extra_work
        else refunds.filter(extra_work__isnull=True)
    )
    refunds_exist = refunds.exists()

    # A repeat payment callback cannot undo a reservation, retained cash or
    # a partial deduction. Only a new refund review may freeze this balance.
    if existing and (
        existing.withdrawal_request_id or existing.settlement_batch_id
        or existing.partial_paid_amount or existing.cod_allocations.exists()
        or existing.cod_remittance_offsets.exists()
        or existing.recovery_offsets.exists()
    ):
        if refunds_exist and existing.status != WorkerEarning.Status.ON_HOLD:
            existing.status = WorkerEarning.Status.ON_HOLD
            existing.hold_reason = "A refund is pending or has been processed; finance reconciliation is required."
            existing.save(update_fields=["status", "hold_reason", "updated_at"])
        return existing

    payout_snapshot = booking.worker_payout_snapshot or {}
    fixed_model = payout_snapshot.get("pricing_model") in (
        "fixed_service_payout_v1",
        "admin_approved_quote_payout_v1",
    )
    fixed_payout_raw = payout_snapshot.get("total") if fixed_model else None
    if extra_work is not None:
        if extra_work.worker_payout_amount is not None:
            fixed_model = True
            fixed_payout_raw = extra_work.worker_payout_amount
        elif fixed_model:
            # Do not reuse the base-job payout for a legacy extra-work proposal.
            if existing is not None and not refunds_exist:
                return existing
            fixed_payout_raw = None
    fixed_payout = None
    if fixed_payout_raw not in (None, ""):
        fixed_payout = Decimal(str(fixed_payout_raw))
        if not fixed_payout.is_finite() or fixed_payout < 0:
            fixed_payout = None

    rate = None if fixed_model else (
        existing.commission_rate
        if existing and existing.commission_rate is not None
        else worker.commission_rate
    )
    hold_reason = ""
    if fixed_model and fixed_payout is None:
        hold_reason = (
            "Additional-scope worker payout was not snapshotted."
            if extra_work is not None
            else "Fixed service payout is not configured by AIRway finance."
        )
    elif not fixed_model and rate is None:
        hold_reason = "Commission rate / worker earning rate has not been configured for this legacy booking."
    elif refunds_exist:
        hold_reason = "A refund is pending or has been processed; finance reconciliation is required."
    elif payment is not None and payment.method == Payment.Method.COD:
        hold_reason = "Cash was collected by the worker; AIRway cash remittance and worker payout allocation require finance reconciliation."

    commission = None
    net = None
    if fixed_payout is not None:
        commission = max(gross_amount - fixed_payout, Decimal("0.00"))
        net = fixed_payout + (existing.adjustment_amount if existing else Decimal("0.00"))
        rate = None
    elif not fixed_model and existing and existing.commission_rate is not None and existing.commission_amount is not None:
        commission = existing.commission_amount
        net = gross_amount - commission + existing.adjustment_amount
    elif not fixed_model and rate is not None:
        commission = (gross_amount * rate / Decimal("100")).quantize(
            Decimal("0.01"), rounding=ROUND_HALF_UP
        )
        net = gross_amount - commission + (
            existing.adjustment_amount if existing else Decimal("0.00")
        )

    state = (
        WorkerEarning.Status.ON_HOLD
        if hold_reason
        else (
            WorkerEarning.Status.RESERVED
            if existing is not None and existing.withdrawal_request_id
            else WorkerEarning.Status.AVAILABLE
        )
    )
    values = {
        "worker": worker,
        "payment": payment,
        "gross_amount": gross_amount,
        "commission_rate": rate,
        "commission_amount": commission,
        "net_amount": net,
        "status": state,
        "hold_reason": hold_reason,
    }
    if state == WorkerEarning.Status.AVAILABLE and (
        existing is None or existing.status != WorkerEarning.Status.AVAILABLE
    ):
        values["available_at"] = timezone.now()
    if existing:
        for field, value in values.items():
            setattr(existing, field, value)
        existing.save(update_fields=[*values.keys(), "updated_at"])
        return existing
    return WorkerEarning.objects.create(
        booking=booking,
        extra_work=extra_work,
        **values,
    )


def settled_components(earning):
    """Parts already accounted for outside the current bank-payable amount."""
    zero = Decimal("0.00")
    cash = sum((r.worker_cash_retained for r in earning.cod_allocations.all()), zero)
    offset = sum((r.amount for r in earning.cod_remittance_offsets.all()), zero)
    recovery = sum((r.amount for r in earning.recovery_offsets.all()), zero)
    return cash, offset, recovery, earning.partial_paid_amount


def calculate_worker_earning_net(earning):
    """Releasing a hold must not repay retained cash or earlier deductions."""
    amount = _calculated_service_pay(earning)
    if amount is None or not getattr(earning, "pk", None):
        return amount
    return amount - sum(settled_components(earning))


def _calculated_service_pay(earning):
    if getattr(earning, "cancelled_assignment_id", None):
        return earning.gross_amount
    extra_work = getattr(earning, "extra_work", None)
    if getattr(earning, "extra_work_id", None):
        if extra_work is not None and extra_work.worker_payout_amount is not None:
            payout = Decimal(str(extra_work.worker_payout_amount))
            if not payout.is_finite() or payout < 0:
                return None
            return payout + earning.adjustment_amount
        payout_snapshot = earning.booking.worker_payout_snapshot or {}
        if payout_snapshot.get("pricing_model") in (
            "fixed_service_payout_v1",
            "admin_approved_quote_payout_v1",
        ):
            return None
    else:
        payout_snapshot = earning.booking.worker_payout_snapshot or {}
    if payout_snapshot.get("pricing_model") in (
        "fixed_service_payout_v1",
        "admin_approved_quote_payout_v1",
    ):
        raw_payout = payout_snapshot.get("total")
        if raw_payout in (None, ""):
            return None
        payout = Decimal(str(raw_payout))
        if not payout.is_finite() or payout < 0:
            return None
        return payout + earning.adjustment_amount
    if earning.commission_amount is None:
        return None
    return earning.gross_amount - earning.commission_amount + earning.adjustment_amount


@transaction.atomic
def snapshot_worker_earning_for_assignment(booking, worker):
    """Lock the worker's net service earning when they accept the job."""
    payout_snapshot = booking.worker_payout_snapshot or {}
    fixed_model = payout_snapshot.get("pricing_model") in (
        "fixed_service_payout_v1",
        "admin_approved_quote_payout_v1",
    )
    fixed_payout_raw = payout_snapshot.get("total") if fixed_model else None
    fixed_payout = Decimal(str(fixed_payout_raw)) if fixed_payout_raw not in (None, "") else None
    rate = None if fixed_model else worker.commission_rate
    if (fixed_model and fixed_payout is None) or (not fixed_model and rate is None):
        return None
    order_item = OrderItem.objects.filter(booking=booking).first()
    if order_item is not None:
        gross = Decimal(str(order_item.line_subtotal or "0.00"))
    else:
        snapshot = booking.pricing_snapshot or {}
        gross = Decimal(str(snapshot.get("subtotal", snapshot.get("total", "0.00"))))
    if not gross.is_finite() or gross <= 0:
        return None
    commission = (
        max(gross - fixed_payout, Decimal("0.00"))
        if fixed_payout is not None
        else (gross * rate / Decimal("100")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    )
    existing = WorkerEarning.objects.select_for_update().filter(
        booking=booking, extra_work__isnull=True
    ).first()
    # Replayed acceptance can never change an earning that reached settlement.
    if existing and (existing.status != WorkerEarning.Status.PENDING or existing.payment_id):
        return existing
    net = (
        fixed_payout if fixed_payout is not None else gross - commission
    ) + (existing.adjustment_amount if existing else Decimal("0.00"))
    if net <= 0:
        return None
    values = {
        "worker": worker,
        "gross_amount": gross,
        "commission_rate": rate,
        "commission_amount": commission,
        "net_amount": net,
        "status": WorkerEarning.Status.PENDING,
        "hold_reason": "Worker earning locked at acceptance; pending service completion and final settlement.",
    }
    if existing:
        for field, value in values.items():
            setattr(existing, field, value)
        existing.save(update_fields=[*values.keys(), "updated_at"])
        return existing
    return WorkerEarning.objects.create(
        booking=booking,
        extra_work=None,
        payment=None,
        **values,
    )



@transaction.atomic
def create_weekly_worker_settlements(earning_ids, created_by=None):
    """Group unassigned available earnings into worker-specific Monday–Sunday batches."""
    ids = sorted({int(value) for value in earning_ids})
    if not ids:
        return []

    candidates = list(
        WorkerEarning.objects.filter(
            pk__in=ids,
            status=WorkerEarning.Status.AVAILABLE,
            settlement_batch__isnull=True,
            net_amount__gt=0,
        )
        .select_related("worker")
        .order_by("worker_id", "created_at", "pk")
    )
    groups = {}
    for earning in candidates:
        settlement_date = timezone.localtime(
            earning.available_at or earning.updated_at or earning.created_at
        ).date()
        period_start = settlement_date - timedelta(days=settlement_date.weekday())
        period_end = period_start + timedelta(days=6)
        key = (earning.worker_id, period_start, period_end)
        groups.setdefault(key, []).append(earning.pk)

    batches = []
    for (worker_id, period_start, period_end), candidate_ids in groups.items():
        # Lock order is worker -> batch -> earnings in both creation and payment paths.
        WorkerProfile.objects.select_for_update().get(pk=worker_id)
        batch = WorkerPayoutSettlement.objects.select_for_update().filter(
            worker_id=worker_id,
            period_start=period_start,
            status=WorkerPayoutSettlement.Status.PENDING,
        ).first()
        rows = list(
            WorkerEarning.objects.select_for_update()
            .filter(
                pk__in=candidate_ids,
                worker_id=worker_id,
                status=WorkerEarning.Status.AVAILABLE,
                settlement_batch__isnull=True,
                net_amount__gt=0,
            )
            .order_by("pk")
        )
        if not rows:
            continue

        if batch is not None:
            from .live_payouts import has_attempt
            if has_attempt("weekly", batch.pk):
                raise ValidationError("This weekly batch is locked by a provider payout. Wait for finance reconciliation.")
        if batch is None:
            batch = WorkerPayoutSettlement.objects.create(
                worker_id=worker_id,
                period_start=period_start,
                period_end=period_end,
                total_amount=sum((row.net_amount for row in rows), Decimal("0.00")),
                created_by=created_by,
            )
        for earning in rows:
            earning.settlement_batch = batch
            earning.save(update_fields=["settlement_batch", "updated_at"])

        batch_rows = list(
            WorkerEarning.objects.filter(settlement_batch=batch).values_list("net_amount", flat=True)
        )
        if any(amount is None or amount <= 0 for amount in batch_rows):
            raise ValidationError("A weekly settlement contains an earning without a valid positive payout.")
        batch.total_amount = sum(batch_rows, Decimal("0.00"))
        batch.period_end = max(batch.period_end, period_end)
        batch.save(update_fields=["total_amount", "period_end", "updated_at"])
        batches.append(batch)

    return batches


@transaction.atomic
def mark_worker_payout_settlement_paid(settlement_id, payout_reference, paid_by, *, provider_attempt_id=None):
    """Settle every earning in a weekly batch atomically; retries with the same ref are safe."""
    reference = str(payout_reference or "").strip()
    if not reference:
        raise ValidationError("A bank/UPI payout reference is required.")

    worker_id = WorkerPayoutSettlement.objects.filter(
        pk=settlement_id
    ).values_list("worker_id", flat=True).get()
    WorkerProfile.objects.select_for_update().get(pk=worker_id)
    batch = WorkerPayoutSettlement.objects.select_for_update().get(pk=settlement_id)
    from .live_payouts import guard_manual
    guard_manual("weekly", batch.pk, provider_attempt_id=provider_attempt_id, reference=reference)
    if batch.status == WorkerPayoutSettlement.Status.PAID:
        if batch.payout_reference == reference:
            return batch
        raise ValidationError("This weekly settlement was already paid with a different reference.")
    if batch.status != WorkerPayoutSettlement.Status.PENDING:
        raise ValidationError("This weekly settlement cannot be paid from its current status.")

    earnings = list(
        WorkerEarning.objects.select_for_update()
        .filter(settlement_batch=batch)
        .order_by("pk")
    )
    if _refund_review_earning_ids(earnings):
        raise ValidationError(
            "This payout batch includes earnings under refund finance review. "
            "Resolve the linked refund case before paying the worker."
        )
    if not earnings:
        raise ValidationError("This weekly settlement has no linked job earnings.")
    if any(
        earning.status != WorkerEarning.Status.AVAILABLE
        or earning.net_amount is None
        or earning.net_amount <= 0
        for earning in earnings
    ):
        raise ValidationError("Every linked job earning must be available with a positive payout.")
    actual_total = sum((earning.net_amount for earning in earnings), Decimal("0.00"))
    if actual_total != batch.total_amount:
        raise ValidationError("The batch total no longer matches its linked worker earnings.")

    paid_at = timezone.now()
    for earning in earnings:
        earning.status = WorkerEarning.Status.PAID
        earning.payout_reference = reference[:120]
        earning.paid_at = paid_at
        earning.paid_by = paid_by
        earning.save(update_fields=[
            "status", "payout_reference", "paid_at", "paid_by", "updated_at",
        ])
        from apps.finance.services import record_worker_earning_payout
        record_worker_earning_payout(earning, payout_reference=reference, paid_at=paid_at)

    batch.status = WorkerPayoutSettlement.Status.PAID
    batch.payout_reference = reference[:120]
    batch.paid_at = paid_at
    batch.paid_by = paid_by
    batch.save(update_fields=[
        "status", "payout_reference", "paid_at", "paid_by", "updated_at",
    ])
    return batch



MINIMUM_WORKER_WITHDRAWAL = Decimal("500.00")


@transaction.atomic
def create_worker_withdrawal_request(worker_id, *, bank_version=None, expected_amount=None,
                                     instant_demo=False, reviewed_after=None,
                                     requested_amount=None, expected_balance=None):
    """Lock eligible earnings in ID order and reserve only the confirmed amount."""
    worker = WorkerProfile.objects.select_for_update().get(pk=worker_id)
    if worker.status != WorkerProfile.Status.APPROVED:
        raise ValidationError("Only approved workers can withdraw job earnings.")
    if instant_demo:
        from .payout_banks import demo_enabled
        if not demo_enabled() or not expected_amount or type(reviewed_after) is not int:
            raise ValidationError("Refresh the demo account and review your balance.")
    if instant_demo or requested_amount is not None:
        if type(reviewed_after) is not int:
            raise ValidationError("Review the latest transfer history before withdrawing.")
        # A retry must not withdraw a later, coincidentally identical balance.
        previous = WorkerWithdrawalRequest.objects.filter(worker=worker).order_by(
            "-requested_at", "-pk",
        ).values_list("pk", flat=True).first()
        if reviewed_after != (previous or 0):
            raise ValidationError("Payout history changed. Check the latest transfer first.")
    if worker.withdrawal_locked:
        raise ValidationError("Withdrawal is locked. Please wait for AIRway Admin to unlock your account.")
    if WorkerWithdrawalRequest.objects.filter(
        worker=worker,
        status=WorkerWithdrawalRequest.Status.PENDING,
    ).exists():
        raise ValidationError("A withdrawal request is already awaiting admin payment.")

    if _worker_has_open_refund_finance_review(worker.pk):
        raise ValidationError(
            "A refund involving your earnings is under finance review. "
            "Withdrawals will unlock after AIRway completes reconciliation."
        )

    from apps.finance.services import get_worker_cod_remittance_due
    cod_due = get_worker_cod_remittance_due(worker_id=worker.pk)
    if cod_due > 0:
        raise ValidationError(
            f"Your COD cash due of ₹{cod_due:.2f} must be cleared from future earnings before withdrawal."
        )

    earnings = list(
        WorkerEarning.objects.select_for_update()
        .filter(
            worker=worker,
            status=WorkerEarning.Status.AVAILABLE,
            settlement_batch__isnull=True,
            withdrawal_request__isnull=True,
            net_amount__gt=0,
        )
        .order_by("pk")
    )
    balance = sum((earning.net_amount for earning in earnings), Decimal("0.00"))
    # ₹500 unlocks the wallet. The worker may then select any positive amount.
    if balance < MINIMUM_WORKER_WITHDRAWAL:
        raise ValidationError(
            f"Minimum withdrawal balance is ₹{MINIMUM_WORKER_WITHDRAWAL:.2f}. "
            f"Your available balance is ₹{balance:.2f}."
        )
    if requested_amount is None:
        # Full-balance requests from earlier app versions.
        if expected_balance is not None:
            raise ValidationError("Enter a withdrawal amount.")
        amount = balance
    else:
        if expected_balance != format(balance, ".2f"):
            raise ValidationError("Your balance changed. Refresh and review the new amount.")
        if not re.fullmatch(r"[0-9]{1,10}(?:\.[0-9]{1,2})?", str(requested_amount)):
            raise ValidationError("Enter a positive amount with up to two decimal places.")
        amount = Decimal(str(requested_amount)).quantize(Decimal("0.01"))
        if amount <= 0 or amount > balance:
            raise ValidationError("Enter an amount within your available balance.")
    if expected_amount is not None and str(expected_amount) != format(amount, ".2f"):
        raise ValidationError("Your balance changed. Refresh and review the new amount.")

    from .payout_banks import payout_destination
    withdrawal = WorkerWithdrawalRequest.objects.create(
        worker=worker,
        amount=amount,
        payout_destination=payout_destination(worker, bank_version),
    )
    remaining = amount
    for earning in earnings:
        if not remaining:
            break
        reserved = min(earning.net_amount, remaining)
        WorkerWithdrawalRequestItem.objects.create(
            withdrawal_request=withdrawal, earning=earning, amount=reserved,
        )
        earning.status = WorkerEarning.Status.RESERVED
        earning.withdrawal_request = withdrawal
        earning.reservation_remainder = earning.net_amount - reserved
        earning.save(update_fields=["status", "withdrawal_request", "reservation_remainder", "updated_at"])
        remaining -= reserved

    if instant_demo:
        # Only a synthetic, version-checked bank can reach this branch. Reuse the
        # normal ledger and settle inside the reservation transaction, or roll back.
        return mark_worker_withdrawal_paid(withdrawal.pk, f"DEMO-JOB-{withdrawal.pk}", paid_by=None)
    worker.withdrawal_locked = True
    worker.save(update_fields=["withdrawal_locked", "updated_at"])
    return withdrawal


@transaction.atomic
def mark_worker_withdrawal_paid(withdrawal_id, payout_reference, paid_by, *, provider_attempt_id=None):
    """Record a manual bank/UPI transfer and settle the reserved earnings atomically."""
    reference = str(payout_reference or "").strip()
    if not reference:
        raise ValidationError("A bank/UPI UTR or payment reference is required.")

    worker_id = WorkerWithdrawalRequest.objects.filter(
        pk=withdrawal_id
    ).values_list("worker_id", flat=True).get()
    WorkerProfile.objects.select_for_update().get(pk=worker_id)
    withdrawal = WorkerWithdrawalRequest.objects.select_for_update().get(pk=withdrawal_id)
    from .live_payouts import guard_manual
    guard_manual("earnings", withdrawal.pk, provider_attempt_id=provider_attempt_id, reference=reference)
    if withdrawal.status == WorkerWithdrawalRequest.Status.PAID:
        if withdrawal.payout_reference == reference:
            return withdrawal
        raise ValidationError("This withdrawal was already marked paid with a different reference.")
    if withdrawal.status != WorkerWithdrawalRequest.Status.PENDING:
        raise ValidationError("Only a pending withdrawal request can be marked paid.")

    items = list(
        WorkerWithdrawalRequestItem.objects.select_for_update()
        .select_related("earning")
        .filter(withdrawal_request=withdrawal)
        .order_by("pk")
    )
    earnings = [item.earning for item in items]
    if _refund_review_earning_ids(earnings):
        raise ValidationError(
            "This withdrawal includes earnings under refund finance review. "
            "Resolve the linked refund case before paying the worker."
        )
    if not items or any(
        earning.withdrawal_request_id != withdrawal.pk
        or earning.status != WorkerEarning.Status.RESERVED
        or earning.net_amount is None
        or earning.worker_id != worker_id
        or earning.settlement_batch_id is not None
        or earning.net_amount != item.amount + earning.reservation_remainder
        for item, earning in zip(items, earnings)
    ):
        raise ValidationError("The reserved worker earnings are incomplete, held, or changed since the request.")
    actual_total = sum((item.amount for item in items), Decimal("0.00"))
    if actual_total != withdrawal.amount:
        raise ValidationError("The withdrawal amount no longer matches its earning snapshots.")

    from apps.finance.services import record_worker_earning_payout
    paid_at = timezone.now()
    for item, earning in zip(items, earnings):
        if earning.reservation_remainder:
            # Accrue the full payable before reducing the remaining balance.
            journal = record_worker_earning_payout(
                earning, payout_reference=reference, paid_at=paid_at, partial_item=item,
            )
            if journal is None:
                raise ValidationError("The earning has no verified bank payable.")
            earning.partial_paid_amount += item.amount
            earning.net_amount = earning.reservation_remainder
            earning.reservation_remainder = Decimal("0.00")
            earning.withdrawal_request = None
            earning.status = WorkerEarning.Status.AVAILABLE
            earning.save(update_fields=[
                "status", "withdrawal_request", "partial_paid_amount", "net_amount",
                "reservation_remainder", "updated_at",
            ])
            continue
        earning.status = WorkerEarning.Status.PAID
        earning.payout_reference = reference[:100]
        earning.paid_at = paid_at
        earning.paid_by = paid_by
        earning.save(update_fields=[
            "status", "payout_reference", "paid_at", "paid_by", "updated_at",
        ])
        record_worker_earning_payout(earning, payout_reference=reference, paid_at=paid_at)

    withdrawal.status = WorkerWithdrawalRequest.Status.PAID
    withdrawal.payout_reference = reference[:120]
    withdrawal.paid_at = paid_at
    withdrawal.paid_by = paid_by
    withdrawal.reviewed_at = paid_at
    withdrawal.reviewed_by = paid_by
    withdrawal.save(update_fields=[
        "status", "payout_reference", "paid_at", "paid_by",
        "reviewed_at", "reviewed_by", "updated_at",
    ])
    return withdrawal


@transaction.atomic
def reject_worker_withdrawal_request(withdrawal_id, admin_note, reviewed_by):
    """Return reserved earnings after rejection, but keep the worker locked until manual unlock."""
    note = str(admin_note or "").strip()
    if not note:
        raise ValidationError("An admin reason is required when rejecting a withdrawal.")

    worker_id = WorkerWithdrawalRequest.objects.filter(
        pk=withdrawal_id
    ).values_list("worker_id", flat=True).get()
    WorkerProfile.objects.select_for_update().get(pk=worker_id)
    withdrawal = WorkerWithdrawalRequest.objects.select_for_update().get(pk=withdrawal_id)
    from .live_payouts import guard_manual
    guard_manual("earnings", withdrawal.pk)
    if withdrawal.status == WorkerWithdrawalRequest.Status.REJECTED:
        return withdrawal
    if withdrawal.status != WorkerWithdrawalRequest.Status.PENDING:
        raise ValidationError("Only a pending withdrawal request can be rejected.")

    items = list(
        WorkerWithdrawalRequestItem.objects.select_for_update()
        .select_related("earning")
        .filter(withdrawal_request=withdrawal)
        .order_by("pk")
    )
    earnings = [item.earning for item in items]
    allowed_statuses = {
        WorkerEarning.Status.RESERVED,
        WorkerEarning.Status.ON_HOLD,
        WorkerEarning.Status.AVAILABLE,
    }
    refund_review_earning_ids = _refund_review_earning_ids(earnings)
    if not items or any(
        earning.withdrawal_request_id != withdrawal.pk
        or earning.status not in allowed_statuses
        for earning in earnings
    ):
        raise ValidationError("The withdrawal contains earnings that cannot be safely released.")

    for earning in earnings:
        if earning.pk in refund_review_earning_ids:
            earning.status = WorkerEarning.Status.ON_HOLD
            earning.hold_reason = (
                "Refund is under finance review; worker-side settlement must be "
                "reconciled before this earning can be released."
            )
        elif earning.status == WorkerEarning.Status.RESERVED:
            earning.status = WorkerEarning.Status.AVAILABLE
        earning.withdrawal_request = None
        earning.reservation_remainder = Decimal("0.00")
        earning.save(update_fields=[
            "status", "withdrawal_request", "reservation_remainder", "hold_reason", "updated_at",
        ])

    now = timezone.now()
    withdrawal.status = WorkerWithdrawalRequest.Status.REJECTED
    withdrawal.admin_note = note
    withdrawal.reviewed_at = now
    withdrawal.reviewed_by = reviewed_by
    withdrawal.save(update_fields=[
        "status", "admin_note", "reviewed_at", "reviewed_by", "updated_at",
    ])
    # Deliberately leave worker.withdrawal_locked=True. Admin must unlock it manually.
    return withdrawal


def _get_paid_base_payment(booking):
    order_item = OrderItem.objects.filter(booking=booking).select_related("order").first()
    if order_item:
        group_filter = {"appointment_group_id": booking.appointment_group_id}
        balance = Payment.objects.filter(
            order=order_item.order,
            stage=Payment.Stage.BALANCE,
            status=Payment.Status.PAID,
            **group_filter,
        ).order_by("-paid_at", "-pk").first()
        if balance:
            return balance, order_item
        from apps.payments.stage_rules import fully_covered_inspection
        covered = fully_covered_inspection(order_item)
        if covered:
            return covered, order_item
        legacy = Payment.objects.filter(
            order=order_item.order,
            stage=Payment.Stage.LEGACY,
            appointment_group__isnull=True,
            status=Payment.Status.PAID,
        ).order_by("-paid_at", "-pk").first()
        return (legacy, order_item) if legacy else (None, order_item)

    legacy = Payment.objects.filter(
        booking=booking,
        stage=Payment.Stage.LEGACY,
        status=Payment.Status.PAID,
    ).first()
    return legacy, None


def _post_available(earning):
    if (earning.status != WorkerEarning.Status.AVAILABLE
            or earning.settlement_batch_id or earning.withdrawal_request_id):
        return
    from apps.finance.services import (
        record_worker_earning_payable, apply_worker_cod_remittance_offsets,
        apply_worker_recovery_offsets,
    )
    record_worker_earning_payable(earning)
    apply_worker_cod_remittance_offsets(earning=earning)
    apply_worker_recovery_offsets(earning=earning)
    earning.refresh_from_db()


@transaction.atomic
def sync_worker_earning(booking_id, payment_id):
    """Finalize the locked worker earning after completion and final settlement."""
    booking = Booking.objects.select_for_update().filter(pk=booking_id).first()
    payment = Payment.objects.select_for_update().filter(
        pk=payment_id,
        status=Payment.Status.PAID,
    ).first()
    if booking is None or payment is None or booking.status != Booking.Status.COMPLETED:
        return None

    assignment = BookingAssignment.objects.select_related("worker").filter(
        booking=booking
    ).first()
    if assignment is None:
        return None
    worker = WorkerProfile.objects.select_for_update().get(pk=assignment.worker_id)

    base_payment, order_item = _get_paid_base_payment(booking)
    if base_payment is None:
        return None

    if payment.stage == Payment.Stage.EXTRA_WORK:
        if not payment.extra_work_id or payment.extra_work.booking_id != booking.pk:
            return None
        target_payment = payment
        target_extra_work = payment.extra_work
        if (
            target_extra_work.status != BookingExtraWork.Status.APPROVED
            or target_extra_work.payment_status != "paid"
        ):
            return None
        earning = _upsert_worker_earning(
            booking,
            worker,
            target_payment,
            Decimal(str(target_extra_work.subtotal)),
            extra_work=target_extra_work,
        )
        _post_available(earning)
        return earning

    if payment.pk != base_payment.pk:
        # The settlement webhook may be retried with an older paid stage.
        # Always use the current final base payment as the service earning source.
        if payment.stage not in (Payment.Stage.BALANCE, Payment.Stage.LEGACY):
            return None
        payment = base_payment

    if order_item is not None:
        if payment.order_id != order_item.order_id:
            return None
        if payment.stage == Payment.Stage.BALANCE and (
            booking.appointment_group_id != payment.appointment_group_id
        ):
            return None
        gross = Decimal(str(order_item.line_subtotal or "0.00"))
    else:
        snapshot = booking.pricing_snapshot or {}
        gross = Decimal(str(snapshot.get("subtotal", snapshot.get("total", "0.00"))))

    from .protection import apply_customer_settlement
    protected_earning = apply_customer_settlement(booking, payment)
    service_earning = protected_earning or _upsert_worker_earning(
        booking,
        worker,
        payment,
        gross,
        extra_work=None,
    )
    _post_available(service_earning)

    paid_extra_work = BookingExtraWork.objects.filter(
        booking=booking,
        status=BookingExtraWork.Status.APPROVED,
        payment_status="paid",
    ).order_by("created_at", "pk")
    for proposal in paid_extra_work:
        separate_payment = Payment.objects.filter(
            extra_work=proposal,
            status=Payment.Status.PAID,
        ).first()
        earning_payment = separate_payment or payment
        extra_earning = _upsert_worker_earning(
            booking,
            worker,
            earning_payment,
            Decimal(str(proposal.subtotal)),
            extra_work=proposal,
        )
        _post_available(extra_earning)

    return service_earning



@transaction.atomic
def sync_rework_worker_earning(booking_id):
    """Record AIRway-funded worker compensation for a completed no-charge recovery visit."""
    booking = Booking.objects.select_for_update(of=("self",)).select_related(
        "rework_source__dispute__booking"
    ).filter(pk=booking_id, status=Booking.Status.COMPLETED).first()
    if booking is None:
        return None
    proposal = getattr(booking, "rework_source", None)
    if proposal is None or proposal.status != "accepted":
        return None
    assignment = BookingAssignment.objects.select_related("worker").filter(
        booking=booking
    ).first()
    if assignment is None:
        return None
    original = proposal.dispute.booking
    original_item = OrderItem.objects.filter(booking=original).first()
    if original_item is not None:
        gross = Decimal(str(original_item.line_subtotal or "0.00"))
    else:
        snapshot = original.pricing_snapshot or {}
        gross = Decimal(str(snapshot.get("subtotal", snapshot.get("total", "0.00"))))
    if not gross.is_finite() or gross <= 0:
        return None
    earning = _upsert_worker_earning(
        booking,
        assignment.worker,
        None,
        gross,
        extra_work=None,
    )
    if (earning.status == WorkerEarning.Status.AVAILABLE
            and not earning.settlement_batch_id and not earning.withdrawal_request_id):
        from apps.finance.services import record_worker_earning_payable, apply_worker_recovery_offsets
        record_worker_earning_payable(earning, funding_source="rework")
        return apply_worker_recovery_offsets(earning=earning)
    return earning


def refresh_worker_earnings_for_profile(worker_id):
    """Recalculate held records after Finance configures a worker's commission."""
    rows = WorkerEarning.objects.filter(
        worker_id=worker_id,
        status=WorkerEarning.Status.ON_HOLD,
        payment__isnull=False,
    ).values_list("booking_id", "payment_id")
    for booking_id, payment_id in rows.iterator():
        sync_worker_earning(booking_id, payment_id)
    recovery_rows = WorkerEarning.objects.filter(
        worker_id=worker_id,
        status=WorkerEarning.Status.ON_HOLD,
        payment__isnull=True,
        booking__rework_source__isnull=False,
    ).values_list("booking_id", flat=True)
    for booking_id in recovery_rows.iterator():
        sync_rework_worker_earning(booking_id)
