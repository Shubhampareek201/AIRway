import logging
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP

import razorpay
from django.conf import settings
from django.core.exceptions import PermissionDenied
from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils import timezone

from apps.bookings.cancellation import applicable_percent, booking_terms
from apps.bookings.models import Booking, BookingDispute, OrderItem
from apps.notifications.models import Notification
from apps.wallet.models import Wallet, WalletTransaction
from .models import Payment, PaymentRefund

logger = logging.getLogger(__name__)
CENT = Decimal("0.01")


def _check_legacy_wallet_credits(booking):
    if WalletTransaction.objects.filter(
        wallet__user_id=booking.customer_id, type=WalletTransaction.Type.REFUND,
        reference_id=str(booking.pk), status=WalletTransaction.Status.COMPLETED,
    ).exists():
        raise ValueError("A direct wallet refund exists for this booking. Reconcile it before another refund.")



def _line_stage_amount(payment, booking, extra_work=None, *, fetch_item=True):
    """Return the captured split for a service line or one extra-work proposal."""
    if payment.extra_work_id:
        if extra_work and payment.extra_work_id != extra_work.pk:
            return Decimal("0.00"), Decimal("0.00"), Decimal("0.00"), None
        if payment.extra_work.booking_id != booking.id:
            return Decimal("0.00"), Decimal("0.00"), Decimal("0.00"), None
        return (
            payment.extra_work.total_amount,
            payment.wallet_amount,
            payment.amount,
            None,
        )

    rows = (payment.raw_response or {}).get("service_allocation_v1", [])
    if extra_work is not None:
        matching_rows = [
            entry for entry in rows
            if entry.get("allocation_type") == "extra_work"
            and entry.get("extra_work_id") == extra_work.pk
            and entry.get("booking_id") == booking.id
        ]
    else:
        matching_rows = [
            entry for entry in rows
            if entry.get("booking_id") == booking.id
        ]
    if matching_rows:
        item_id = next(
            (entry.get("order_item_id") for entry in matching_rows if entry.get("order_item_id")),
            None,
        )
        item = OrderItem.objects.filter(pk=item_id).first() if item_id and fetch_item else None
        return (
            sum((Decimal(str(entry.get("total", "0"))) for entry in matching_rows), Decimal("0.00")),
            sum((Decimal(str(entry.get("wallet_amount", "0"))) for entry in matching_rows), Decimal("0.00")),
            sum((Decimal(str(entry.get("gateway_amount", "0"))) for entry in matching_rows), Decimal("0.00")),
            item,
        )
    if not payment.order_id and payment.booking_id == booking.id and extra_work is None:
        return (
            payment.amount + payment.wallet_amount,
            payment.wallet_amount,
            payment.amount,
            None,
        )
    return Decimal("0.00"), Decimal("0.00"), Decimal("0.00"), None


def _component_allocation(payment, line_total, stage_total):
    if stage_total <= 0 or line_total <= 0:
        return Decimal("0.00"), Decimal("0.00")
    ratio = line_total / stage_total
    wallet_part = min(
        payment.wallet_amount,
        (payment.wallet_amount * ratio).quantize(CENT, rounding=ROUND_HALF_UP),
    )
    gateway_part = (line_total - wallet_part).quantize(CENT)
    # Keep the two components bounded by the payment's captured components.
    if gateway_part > payment.amount:
        gateway_part = payment.amount
        wallet_part = line_total - gateway_part
    return wallet_part, gateway_part


def _existing_refund_components(payment, booking, extra_work=None):
    refunds = PaymentRefund.objects.filter(payment=payment, booking=booking)
    if extra_work is not None:
        refunds = refunds.filter(extra_work=extra_work)
    return (
        sum(refunds.values_list("amount", flat=True), Decimal("0.00")),
        sum(refunds.values_list("wallet_amount", flat=True), Decimal("0.00")),
        sum(refunds.values_list("gateway_amount", flat=True), Decimal("0.00")),
    )


def issue_admin_partial_refund(
    payment,
    booking,
    amount,
    requested_by,
    admin_note,
    idempotency_key,
    reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
    extra_work=None,
    dispute=None,
):
    """Create an audited partial refund against one service, extra work or resolved dispute."""
    try:
        requested_amount = Decimal(str(amount))
    except (InvalidOperation, TypeError, ValueError):
        raise ValueError("Enter a valid refund amount.")
    if (
        not requested_amount.is_finite()
        or requested_amount <= 0
        or requested_amount.quantize(CENT) != requested_amount
    ):
        raise ValueError("Refund amount must be positive and have at most two decimal places.")
    if not idempotency_key or len(idempotency_key) > 100:
        raise ValueError("A valid refund request key is required.")
    if (
        requested_by is None
        or not requested_by.is_active
        or not requested_by.is_staff
        or not (
            requested_by.is_superuser
            or requested_by.has_perm("payments.issue_partial_paymentrefund")
        )
    ):
        raise PermissionDenied("You do not have permission to issue partial refunds.")
    if not admin_note or not admin_note.strip():
        raise ValueError("An audit note is required for an admin-issued refund.")
    if reason not in (
        PaymentRefund.Reason.ADMIN_ADJUSTMENT,
        PaymentRefund.Reason.DISPUTE_RESOLUTION,
    ):
        raise ValueError("Unsupported admin refund reason.")
    if reason == PaymentRefund.Reason.DISPUTE_RESOLUTION:
        if dispute is None:
            raise ValueError("Select the resolved dispute this refund is settling.")
        if dispute.booking_id != booking.pk:
            raise ValueError("The selected dispute does not belong to this booking.")
        if (
            dispute.status != BookingDispute.Status.RESOLVED
            or dispute.requested_outcome != BookingDispute.RequestedOutcome.REFUND_REVIEW
            or not dispute.resolution_note.strip()
            or dispute.resolved_by_id is None
            or dispute.resolved_at is None
        ):
            raise ValueError("Only a resolved dispute with a refund-review outcome, an Admin resolution note and a recorded Admin decision can be refunded.")
    elif dispute is not None:
        raise ValueError("A dispute link is only valid for a dispute-resolution refund.")
    if payment.extra_work_id:
        if extra_work is None:
            extra_work = payment.extra_work
        elif extra_work.pk != payment.extra_work_id:
            raise ValueError("The selected extra-work proposal does not match this payment.")
    if extra_work is not None and extra_work.booking_id != booking.pk:
        raise ValueError("The selected extra-work proposal does not belong to this booking.")
    if extra_work is not None and (
        extra_work.status != "approved" or extra_work.payment_status != "paid"
    ):
        raise ValueError("Only approved and paid extra-work proposals can be refunded.")

    with transaction.atomic():
        existing = PaymentRefund.objects.filter(idempotency_key=idempotency_key).first()
        if existing:
            if (
                existing.payment_id != payment.pk
                or existing.booking_id != booking.pk
                or existing.extra_work_id != (extra_work.pk if extra_work else None)
                or existing.dispute_id != (dispute.pk if dispute else None)
                or existing.amount != requested_amount
            ):
                raise ValueError("This refund request key was already used for a different request.")
            refund = existing
        else:
            locked_payment = Payment.objects.select_for_update().get(pk=payment.pk)
            locked_booking = Booking.objects.select_for_update().get(pk=booking.pk)
            _check_legacy_wallet_credits(locked_booking)
            if locked_payment.status != Payment.Status.PAID:
                raise ValueError("Only captured payments can be partially refunded.")
            if locked_payment.extra_work_id:
                locked_extra_work = locked_payment.extra_work
                if extra_work is None:
                    extra_work = locked_extra_work
                elif extra_work.pk != locked_extra_work.pk:
                    raise ValueError("The selected extra-work proposal does not match this payment.")
            if extra_work is not None:
                if extra_work.booking_id != locked_booking.pk:
                    raise ValueError("The selected extra-work proposal does not belong to this booking.")
                if PaymentRefund.objects.filter(
                    payment=locked_payment,
                    booking=locked_booking,
                    extra_work__isnull=True,
                ).exists():
                    raise ValueError(
                        "A booking-level refund already exists; this extra-work allocation cannot be isolated safely."
                    )
            line_total, wallet_captured, gateway_captured, order_item = _line_stage_amount(
                locked_payment, locked_booking, extra_work=extra_work
            )
            if line_total <= 0:
                raise ValueError("This payment has no captured allocation for the selected service or extra work.")
            _, refunded_wallet, refunded_gateway = _existing_refund_components(
                locked_payment, locked_booking, extra_work=extra_work
            )
            remaining_wallet = wallet_captured - refunded_wallet
            remaining_gateway = gateway_captured - refunded_gateway
            remaining_total = remaining_wallet + remaining_gateway
            if remaining_wallet < 0 or remaining_gateway < 0:
                raise ValueError("Existing refunds exceed the captured allocation. Reconciliation is required.")
            if requested_amount > remaining_total:
                raise ValueError(
                    f"Refund exceeds the remaining refundable amount of ₹{remaining_total:.2f}."
                )
            wallet_refund = (
                requested_amount * remaining_wallet / remaining_total
            ).quantize(CENT, rounding=ROUND_HALF_UP) if remaining_total else Decimal("0.00")
            wallet_refund = min(wallet_refund, remaining_wallet)
            gateway_refund = requested_amount - wallet_refund
            if gateway_refund > remaining_gateway:
                gateway_refund = remaining_gateway
                wallet_refund = requested_amount - gateway_refund
            if wallet_refund < 0 or gateway_refund < 0:
                raise ValueError("The requested refund cannot be allocated to the original payment sources.")

            refund = PaymentRefund.objects.create(
                payment=locked_payment,
                booking=locked_booking,
                extra_work=extra_work,
                dispute=dispute,
                order_item=order_item,
                amount=requested_amount,
                wallet_amount=wallet_refund,
                gateway_amount=gateway_refund,
                reason=reason,
                status=PaymentRefund.Status.PENDING,
                requested_by=requested_by,
                admin_note=admin_note.strip(),
                idempotency_key=idempotency_key,
            )
    if refund.status == PaymentRefund.Status.PENDING:
        return process_payment_refund(refund.pk)
    return refund

def cancellation_split(wallet_remaining, gateway_remaining, *, late_fee_percent=0):
    """Split only the unrefunded captured funds, rounded to paise."""
    if wallet_remaining < 0 or gateway_remaining < 0:
        raise ValueError("Existing refunds exceed the captured service allocation. Manual reconciliation is required.")
    remaining = wallet_remaining + gateway_remaining
    percent = Decimal(str(late_fee_percent))
    if not 0 <= percent <= 100:
        raise ValueError("Invalid cancellation fee percentage.")
    ratio = (Decimal("100") - percent) / Decimal("100")
    amount = (remaining * ratio).quantize(CENT, rounding=ROUND_HALF_UP)
    wallet = (wallet_remaining * ratio).quantize(CENT, rounding=ROUND_HALF_UP)
    gateway = min(gateway_remaining, max(Decimal("0.00"), amount - wallet))
    return amount, amount - gateway, gateway


def cancellation_estimate(booking, payments, *, late_fee_percent=0):
    """Read the same captured allocations used at cancellation, without reserving funds."""
    wallet = online = fee = Decimal("0.00")
    for payment in payments:
        if payment.status != Payment.Status.PAID or payment.customer_id != booking.customer_id:
            continue
        total, wallet_paid, gateway_paid, _ = _line_stage_amount(payment, booking, fetch_item=False)
        if not total:
            # Avoid promising a zero refund on a legacy payment without line evidence.
            if payment.stage == Payment.Stage.LEGACY and not (payment.raw_response or {}).get("service_allocation_v1"):
                return None
            continue
        previous = [r for r in payment.refunds.all() if r.booking_id == booking.pk]
        wallet_left = wallet_paid - sum((r.wallet_amount for r in previous), Decimal("0.00"))
        gateway_left = gateway_paid - sum((r.gateway_amount for r in previous), Decimal("0.00"))
        if wallet_left < 0 or gateway_left < 0:
            return None
        amount, wallet_part, gateway_part = cancellation_split(
            wallet_left, gateway_left,
            late_fee_percent=late_fee_percent if payment.stage == Payment.Stage.ADVANCE else 0,
        )
        wallet += wallet_part
        online += gateway_part
        fee += wallet_left + gateway_left - amount
    return {
        "wallet_amount": str(wallet), "gateway_amount": str(online),
        "amount": str(wallet + online), "fee": str(fee),
    }



def request_booking_refunds(booking, reason=PaymentRefund.Reason.CUSTOMER_CANCELLATION):
    """
    Create an idempotent refund for the remaining captured amount per payment/service.
    Existing partial refunds are deducted before a cancellation refund is created.
    """
    booking = Booking.objects.select_related("customer").get(pk=booking.pk)
    if booking.status != Booking.Status.CANCELLED:
        raise ValueError("Only cancelled bookings can be refunded.")

    if hasattr(booking, "order_item"):
        from apps.wallet.services import release_wallet_reservation

        pending_attempts = Payment.objects.filter(
            order_id=booking.order_item.order_id,
            status=Payment.Status.PENDING,
        )
        for pending_payment in pending_attempts.select_related("extra_work"):
            if pending_payment.extra_work_id and pending_payment.extra_work.booking_id != booking.pk:
                continue
            if (pending_payment.appointment_group_id
                    and pending_payment.appointment_group_id != booking.appointment_group_id):
                continue
            release_wallet_reservation(
                pending_payment,
                reason="Wallet hold released because a service in this order was cancelled.",
            )

    payments = Payment.objects.filter(status=Payment.Status.PAID).filter(
        order__items__booking=booking
    ) if hasattr(booking, "order_item") else Payment.objects.filter(
        booking=booking, status=Payment.Status.PAID
    )
    terms = booking_terms(booking)
    late_window_hours = terms["late_window_hours"]
    # A delayed callback or replay must use the customer's cancellation instant.
    late_fee_percent = applicable_percent(
        terms, booking.scheduled_at, at=booking.cancelled_at or timezone.now(),
    ) if reason == PaymentRefund.Reason.CUSTOMER_CANCELLATION else 0
    is_late_customer_cancellation = late_fee_percent > 0

    created_ids = []
    for payment in payments.distinct():
        with transaction.atomic():
            locked = Payment.objects.select_for_update().get(pk=payment.pk)
            _check_legacy_wallet_credits(booking)
            line_total, wallet_captured, gateway_captured, item = _line_stage_amount(locked, booking)
            if line_total <= 0:
                continue
            key = f"booking-cancel:{locked.pk}:{booking.pk}"
            # A replay must not apply the fee a second time to the retained amount.
            existing = PaymentRefund.objects.filter(idempotency_key=key).first()
            if existing:
                if (existing.status == PaymentRefund.Status.PENDING
                        and not existing.gateway_refund_id and not existing.failure_reason
                        and existing.gateway_component_status == PaymentRefund.ComponentStatus.NOT_APPLICABLE):
                    created_ids.append(existing.pk)
                continue
            fee_by_booking = dict((locked.raw_response or {}).get("cancellation_fees_v1", {}))
            if str(booking.pk) in fee_by_booking:
                # A full retention has no refund row to use as a replay guard.
                continue
            _, refunded_wallet, refunded_gateway = _existing_refund_components(locked, booking)
            amount, wallet_part, gateway_part = cancellation_split(
                wallet_captured - refunded_wallet,
                gateway_captured - refunded_gateway,
                late_fee_percent=late_fee_percent if (
                    is_late_customer_cancellation and locked.stage == Payment.Stage.ADVANCE
                ) else 0,
            )
            refund_audit_note = (
                f"Late cancellation policy applied: {late_fee_percent}% retained from the captured advance "
                f"within {late_window_hours} hour(s) of the scheduled service."
                if is_late_customer_cancellation and locked.stage == Payment.Stage.ADVANCE
                else ""
            )
            if refund_audit_note and terms.get("same_service_day"):
                refund_audit_note = "Scheduled-day cancellation. Retained the paid advance for this service only."
            fee = wallet_captured + gateway_captured - refunded_wallet - refunded_gateway - amount
            if fee > 0:
                fee_by_booking[str(booking.pk)] = str(fee)
                locked.raw_response = {
                    **(locked.raw_response or {}),
                    "cancellation_fees_v1": fee_by_booking,
                }
                locked.save(update_fields=["raw_response"])
                if terms.get("same_service_day"):
                    from apps.finance.services import record_retained_advance
                    record_retained_advance(locked, booking, fee)
            if amount <= 0:
                continue
            refund, was_created = PaymentRefund.objects.get_or_create(
                idempotency_key=key,
                defaults={
                    "payment": locked,
                    "booking": booking,
                    "extra_work": locked.extra_work if locked.extra_work_id else None,
                    "order_item": item,
                    "amount": amount,
                    "wallet_amount": wallet_part,
                    "gateway_amount": gateway_part,
                    "reason": reason,
                    "admin_note": refund_audit_note,
                    "status": PaymentRefund.Status.PENDING,
                },
            )
            if was_created or refund.status == PaymentRefund.Status.PENDING:
                created_ids.append(refund.pk)
            if not was_created and (
                refund.amount != amount
                or refund.wallet_amount != wallet_part
                or refund.gateway_amount != gateway_part
            ):
                raise ValueError("The cancellation refund allocation changed after it was first created. Manual reconciliation is required.")

    for refund_id in created_ids:
        process_payment_refund(refund_id)
    return PaymentRefund.objects.filter(booking=booking).order_by("created_at")


def process_payment_refund(refund_id):
    """Idempotently credit wallet funds and submit the gateway portion."""
    with transaction.atomic():
        refund = PaymentRefund.objects.select_for_update().select_related(
            "payment", "booking", "payment__customer"
        ).get(pk=refund_id)
        if refund.status in (PaymentRefund.Status.PROCESSED, PaymentRefund.Status.PROCESSING):
            return refund
        # A previous network submission may still succeed. Only reconciliation
        # may advance a component once the provider outcome is ambiguous.
        if refund.gateway_component_status in (
            PaymentRefund.ComponentStatus.UNCERTAIN, PaymentRefund.ComponentStatus.SUBMITTED,
            PaymentRefund.ComponentStatus.PROCESSED, PaymentRefund.ComponentStatus.PENDING,
        ):
            return refund
        if refund.status == PaymentRefund.Status.PENDING and refund.gateway_refund_id:
            return refund
        if refund.status == PaymentRefund.Status.FAILED and refund.gateway_refund_id:
            # A failed gateway refund must be reconciled before another request
            # is issued; blindly retrying could double-refund a late success.
            return refund
        refund.status = PaymentRefund.Status.PROCESSING
        refund.save(update_fields=["status", "updated_at"])
        from apps.workers.models import WorkerEarning
        earning_rows = WorkerEarning.objects.filter(booking_id=refund.booking_id)
        if refund.extra_work_id:
            earning_rows = earning_rows.filter(extra_work=refund.extra_work)

        # A refund must never silently claw back money already paid/reserved to a
        # worker, COD cash already retained, or future earnings already offset
        # against a COD receivable. Those flows need a dedicated, audited finance
        # adjustment before customer money can leave AIRway.
        # Use the same worker -> earning lock order as withdrawal creation and
        # payout. This closes the race where a withdrawal could reserve/pay an
        # earning while a refund was creating its finance-review hold.
        worker_ids = list(
            earning_rows.order_by("worker_id").values_list("worker_id", flat=True).distinct()
        )
        if worker_ids:
            from apps.workers.models import WorkerProfile
            list(
                WorkerProfile.objects.select_for_update()
                .filter(pk__in=worker_ids).order_by("pk").values_list("pk", flat=True)
            )
        locked_earnings = list(
            earning_rows.select_for_update().order_by("pk")
        )
        earning_ids = [row.pk for row in locked_earnings]
        requires_finance_review = any(
            row.partial_paid_amount > 0 or row.status in (
                WorkerEarning.Status.RESERVED,
                WorkerEarning.Status.PAID,
                WorkerEarning.Status.RECOVERED,
            )
            for row in locked_earnings
        )
        if earning_ids and not requires_finance_review:
            from apps.finance.models import (
                CODCashAllocationItem, CODCashRemittanceOffset, WorkerRecoveryOffset,
            )
            requires_finance_review = (
                CODCashAllocationItem.objects.filter(earning_id__in=earning_ids).exists()
                or CODCashRemittanceOffset.objects.filter(earning_id__in=earning_ids).exists()
                or WorkerRecoveryOffset.objects.filter(earning_id__in=earning_ids).exists()
            )
        if requires_finance_review:
            from apps.finance.models import (
                CODCashAllocationItem, CODCashRemittanceOffset, WorkerRecoveryOffset,
            )
            from .models import RefundFinanceReview

            cod_items = list(
                CODCashAllocationItem.objects.filter(earning_id__in=earning_ids)
                .values(
                    "allocation_id", "earning_id", "worker_payout",
                    "worker_cash_retained", "additional_worker_payout_due",
                )
                .order_by("allocation_id", "earning_id")
            ) if earning_ids else []
            cod_offsets = list(
                CODCashRemittanceOffset.objects.filter(earning_id__in=earning_ids)
                .values("allocation_id", "earning_id", "amount", "journal_id")
                .order_by("allocation_id", "earning_id")
            ) if earning_ids else []
            recovery_offsets = list(
                WorkerRecoveryOffset.objects.filter(earning_id__in=earning_ids)
                .values("recovery_item_id", "earning_id", "amount", "journal_id")
                .order_by("recovery_item_id", "earning_id")
            ) if earning_ids else []
            context_snapshot = {
                "earnings": [
                    {
                        "earning_id": row.pk,
                        "worker_id": row.worker_id,
                        "status": row.status,
                        "net_amount": str(row.net_amount),
                        "partial_paid_amount": str(row.partial_paid_amount),
                        "reservation_remainder": str(row.reservation_remainder),
                        "gross_amount": str(row.gross_amount),
                        "payment_id": row.payment_id,
                    }
                    for row in locked_earnings
                ],
                "cod_allocation_items": [
                    {key: str(value) if hasattr(value, "as_tuple") else value for key, value in item.items()}
                    for item in cod_items
                ],
                "cod_remittance_offsets": [
                    {key: str(value) if hasattr(value, "as_tuple") else value for key, value in item.items()}
                    for item in cod_offsets
                ],
                "worker_recovery_offsets": [
                    {key: str(value) if hasattr(value, "as_tuple") else value for key, value in item.items()}
                    for item in recovery_offsets
                ],
            }
            # Freeze any still-unpaid portion while finance reviews the exposure.
            # Row locks above serialize this with withdrawal reservation; paid/reserved
            # earnings are never mutated or clawed back here.
            earning_rows.filter(
                status__in=(WorkerEarning.Status.PENDING, WorkerEarning.Status.AVAILABLE)
            ).update(
                status=WorkerEarning.Status.ON_HOLD,
                hold_reason=(
                    "Refund is under finance review; worker-side settlement must be "
                    "reconciled before this earning can be released."
                ),
                updated_at=timezone.now(),
            )
            reason = (
                "Related worker earnings are reserved, paid, recovery-offset or have COD cash/offset history. "
                "Customer credit and gateway refund are blocked until an audited worker-side adjustment "
                "is posted and verified."
            )
            RefundFinanceReview.objects.get_or_create(
                refund=refund,
                defaults={
                    "reason": reason,
                    "context_snapshot": context_snapshot,
                },
            )
            refund.failure_reason = (
                "Paused before any customer credit or gateway refund: related worker earnings "
                "are already reserved/paid, have recovery-offset or COD cash/offset history. Finance must post "
                "and verify an audited adjustment before this refund can proceed."
            )
            refund.status = PaymentRefund.Status.PENDING
            refund.save(update_fields=["status", "failure_reason", "updated_at"])
            _notify_finance_review_required(refund)
            return refund

        earning_rows.filter(
            status__in=(WorkerEarning.Status.PENDING, WorkerEarning.Status.AVAILABLE)
        ).update(
            status=WorkerEarning.Status.ON_HOLD,
            hold_reason="A refund is being processed; finance reconciliation is required.",
            updated_at=timezone.now(),
        )
        payment = Payment.objects.select_for_update().get(pk=refund.payment_id)

        if refund.wallet_amount > 0:
            wallet, _ = Wallet.objects.get_or_create(user=payment.customer)
            wallet = Wallet.objects.select_for_update().get(pk=wallet.pk)
            reference = f"payment-refund:{refund.pk}:wallet"
            existing = WalletTransaction.objects.filter(
                reference_id=reference,
                type=WalletTransaction.Type.REFUND,
                status=WalletTransaction.Status.COMPLETED,
            ).first()
            if not existing:
                wallet.balance += refund.wallet_amount
                wallet.save(update_fields=["balance", "updated_at"])
                WalletTransaction.objects.create(
                    wallet=wallet,
                    type=WalletTransaction.Type.REFUND,
                    amount=refund.wallet_amount,
                    description=f"AIRway refund #{refund.pk} for booking #{refund.booking_id}",
                    status=WalletTransaction.Status.COMPLETED,
                    reference_id=reference,
                )
            refund.wallet_component_status = PaymentRefund.ComponentStatus.CREDITED
            if not refund.wallet_credited_at:
                refund.wallet_credited_at = timezone.now()
        else:
            refund.wallet_component_status = PaymentRefund.ComponentStatus.NOT_APPLICABLE

        if refund.gateway_amount <= 0:
            refund.gateway_component_status = PaymentRefund.ComponentStatus.NOT_APPLICABLE
            refund.status = PaymentRefund.Status.PROCESSED
            refund.processed_at = timezone.now()
            refund.save(update_fields=[
                "wallet_component_status", "wallet_credited_at",
                "gateway_component_status", "status", "processed_at", "updated_at",
            ])
            from apps.finance.services import record_payment_refund_component
            record_payment_refund_component(refund, component="wallet")
            _notify_refund(refund)
            return refund

        if not payment.razorpay_payment_id:
            refund.gateway_component_status = PaymentRefund.ComponentStatus.FAILED
            refund.status = PaymentRefund.Status.FAILED
            refund.failure_reason = "Captured Razorpay payment ID is unavailable."
            refund.save(update_fields=[
                "wallet_component_status", "wallet_credited_at",
                "gateway_component_status", "status", "failure_reason", "updated_at",
            ])
            from apps.finance.services import record_payment_refund_component
            record_payment_refund_component(refund, component="wallet")
            return refund

        refund.gateway_component_status = PaymentRefund.ComponentStatus.PENDING
        refund.save(update_fields=[
            "wallet_component_status", "wallet_credited_at",
            "gateway_component_status", "updated_at",
        ])
        from apps.finance.services import record_payment_refund_component
        record_payment_refund_component(refund, component="wallet")

    try:
        gateway = razorpay.Client(
            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
        )
        response = gateway.payment.refund(
            payment.razorpay_payment_id,
            {
                "amount": int(refund.gateway_amount * 100),
                "notes": {
                    "airway_refund_id": str(refund.pk),
                    "airway_booking_id": str(refund.booking_id),
                    "reason": refund.reason,
                },
            },
        )
        with transaction.atomic():
            locked = PaymentRefund.objects.select_for_update().get(pk=refund_id)
            # A signed webhook can finish while the gateway request is in flight.
            if locked.gateway_component_status in (
                PaymentRefund.ComponentStatus.PROCESSED, PaymentRefund.ComponentStatus.FAILED,
            ):
                return locked
            locked.gateway_refund_id = response.get("id", "")
            gateway_status = response.get("status", "").lower()
            if not locked.gateway_refund_id:
                locked.gateway_component_status = PaymentRefund.ComponentStatus.UNCERTAIN
                locked.status = PaymentRefund.Status.PROCESSING
                locked.failure_reason = (
                    "Razorpay returned no refund reference. Verify the gateway result "
                    "before any retry."
                )
                locked.save(update_fields=[
                    "gateway_component_status", "status", "failure_reason", "updated_at",
                ])
                _notify_refund_attention(
                    locked,
                    "Razorpay returned no refund reference. AIRway support must reconcile the gateway result before retrying.",
                )
                return locked
            locked.gateway_submitted_at = timezone.now()
            if gateway_status == "processed":
                locked.gateway_component_status = PaymentRefund.ComponentStatus.PROCESSED
                locked.gateway_processed_at = timezone.now()
                locked.status = PaymentRefund.Status.PROCESSED
                locked.processed_at = timezone.now()
            elif gateway_status in ("failed", "rejected"):
                locked.gateway_component_status = PaymentRefund.ComponentStatus.FAILED
                locked.status = PaymentRefund.Status.FAILED
                locked.failure_reason = "Razorpay reported that the gateway refund failed."
            else:
                locked.gateway_component_status = PaymentRefund.ComponentStatus.SUBMITTED
                locked.status = PaymentRefund.Status.PENDING
            locked.save(update_fields=[
                "gateway_refund_id", "gateway_component_status", "gateway_submitted_at",
                "gateway_processed_at", "status", "processed_at",
                "failure_reason", "updated_at",
            ])
            if locked.gateway_component_status == PaymentRefund.ComponentStatus.PROCESSED:
                from apps.finance.services import record_payment_refund_component
                record_payment_refund_component(locked, component="gateway")
            if locked.status == PaymentRefund.Status.PROCESSED:
                _notify_refund(locked)
            return locked
    except Exception as exc:
        logger.exception("Razorpay refund request outcome is uncertain for refund %s", refund_id)
        # A timeout can occur after Razorpay accepted the refund but before AIRway
        # received its response. Keep the ledger non-retryable until reconciliation;
        # blindly issuing another refund could pay the customer twice.
        failure_reason = (
            "Gateway outcome is unconfirmed. Manual reconciliation is required "
            "before retrying. " + str(exc)
        )[:500]
        PaymentRefund.objects.filter(
            pk=refund_id, gateway_component_status=PaymentRefund.ComponentStatus.PENDING,
        ).update(
            status=PaymentRefund.Status.PROCESSING,
            gateway_component_status=PaymentRefund.ComponentStatus.UNCERTAIN,
            failure_reason=failure_reason,
            updated_at=timezone.now(),
        )
        refund = PaymentRefund.objects.select_related(
            "payment", "booking", "payment__customer"
        ).get(pk=refund_id)
        if refund.gateway_component_status != PaymentRefund.ComponentStatus.UNCERTAIN:
            return refund
        _notify_refund_attention(
            refund,
            "Razorpay did not return a conclusive refund result. AIRway support must reconcile it before another refund attempt.",
        )
        return refund


def reconcile_gateway_refund(refund_id, event_type, gateway_status, gateway_amount=None, refund_pk=None):
    """Apply signed Razorpay refund webhook events idempotently."""
    with transaction.atomic():
        refund_query = PaymentRefund.objects.select_for_update().select_related(
            "payment", "booking"
        )
        refund = (
            refund_query.filter(gateway_refund_id=refund_id).first()
            if refund_id else None
        )
        if refund is None and refund_pk and str(refund_pk).isdecimal():
            refund = refund_query.filter(pk=refund_pk).first()
        if refund and refund.gateway_refund_id and refund.gateway_refund_id != refund_id:
            return None
        if refund is None:
            return None
        if gateway_amount is not None and int(gateway_amount) != int(refund.gateway_amount * 100):
            logger.error(
                "Razorpay refund amount mismatch for refund %s: expected %s, received %s",
                refund.pk, int(refund.gateway_amount * 100), gateway_amount,
            )
            return None
        if refund.status == PaymentRefund.Status.PROCESSED:
            from apps.finance.services import record_payment_refund_component
            record_payment_refund_component(refund, component="gateway")
            return refund
        if refund_id and not refund.gateway_refund_id:
            refund.gateway_refund_id = refund_id
        if event_type == "refund.processed" or gateway_status == "processed":
            refund.gateway_component_status = PaymentRefund.ComponentStatus.PROCESSED
            refund.gateway_processed_at = timezone.now()
            refund.status = PaymentRefund.Status.PROCESSED
            refund.processed_at = timezone.now()
            refund.failure_reason = ""
        elif event_type == "refund.failed" or gateway_status == "failed":
            refund.gateway_component_status = PaymentRefund.ComponentStatus.FAILED
            refund.status = PaymentRefund.Status.FAILED
            refund.failure_reason = "Razorpay reported that this refund failed."
        refund.save(update_fields=[
            "gateway_refund_id", "gateway_component_status",
            "gateway_processed_at", "status", "processed_at",
            "failure_reason", "updated_at",
        ])
        if refund.gateway_component_status == PaymentRefund.ComponentStatus.PROCESSED:
            from apps.finance.services import record_payment_refund_component
            record_payment_refund_component(refund, component="gateway")
        if refund.idempotency_key.startswith("booking-cancel:"):
            from apps.bookings.follow_up import sync_refund_review
            transaction.on_commit(lambda booking_id=refund.booking_id: sync_refund_review(booking_id), robust=True)
        if refund.status == PaymentRefund.Status.PROCESSED:
            _notify_refund(refund)
        else:
            if refund.status == PaymentRefund.Status.FAILED:
                from apps.workers.earnings import sync_worker_earning
                transaction.on_commit(
                    lambda booking_id=refund.booking_id, payment_id=refund.payment_id: sync_worker_earning(booking_id, payment_id)
                )
            _notify_refund_attention(
                refund,
                "Razorpay could not complete a refund. AIRway support has been alerted to reconcile it.",
            )
        return refund


def _notify_finance_review_required(refund):
    """Alert customer and staff when a refund is paused to protect settled worker funds."""
    payload = {"refund_id": refund.pk, "booking_id": refund.booking_id, "order_id": refund.payment.order_id}
    Notification.objects.get_or_create(
        user=refund.payment.customer,
        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
        title="Refund under finance review",
        data__refund_id=refund.pk,
        defaults={
            "body": (
                "Your refund request is recorded but temporarily paused while AIRway "
                "checks the related worker settlement. No duplicate payment or refund "
                "will be issued during this review."
            ),
            "channel": Notification.Channel.IN_APP,
            "data": payload,
        },
    )
    User = get_user_model()
    staff_message = (
        f"Refund #{refund.pk} for booking #{refund.booking_id} is paused before customer "
        "credit/gateway refund because worker payout or COD settlement history exists. "
        "Finance must reconcile the worker-side amount before processing it."
    )
    for staff_user in User.objects.filter(is_staff=True, is_active=True).only("id"):
        Notification.objects.get_or_create(
            user=staff_user,
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Refund requires finance review",
            data__refund_id=refund.pk,
            defaults={
                "body": staff_message,
                "channel": Notification.Channel.IN_APP,
                "data": payload,
            },
        )


def _notify_refund(refund):
    Notification.objects.get_or_create(
        user=refund.payment.customer,
        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
        title="Refund processed",
        data__refund_id=refund.pk,
        defaults={
            "body": (f"₹{refund.gateway_amount} processed to your original payment method. "
                     "Bank credit may take time. Open the refund tracker."
                     if refund.gateway_amount else f"₹{refund.wallet_amount} credited to your AIRway wallet."),
            "channel": Notification.Channel.IN_APP,
            "data": {"refund_id": refund.pk, "booking_id": refund.booking_id, "order_id": refund.payment.order_id},
        },
    )


def _notify_refund_attention(refund, customer_message):
    payload = {"refund_id": refund.pk, "booking_id": refund.booking_id, "order_id": refund.payment.order_id}
    Notification.objects.get_or_create(
        user=refund.payment.customer,
        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
        title="Refund needs attention",
        data__refund_id=refund.pk,
        defaults={
            "body": customer_message,
            "channel": Notification.Channel.IN_APP,
            "data": payload,
        },
    )

    User = get_user_model()
    staff_message = (
        f"Refund #{refund.pk} for booking #{refund.booking_id} has an unresolved "
        "gateway result. Verify the Razorpay refund status before any retry."
    )
    for staff_user in User.objects.filter(is_staff=True, is_active=True).only("id"):
        Notification.objects.get_or_create(
            user=staff_user,
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Refund requires reconciliation",
            data__refund_id=refund.pk,
            defaults={
                "body": staff_message,
                "channel": Notification.Channel.IN_APP,
                "data": payload,
            },
        )



def request_recurring_plan_refund(plan):
    """Refund unused prepaid visits with plan/payment locks and cumulative refund caps."""
    from apps.bookings.models import RecurringWashVisit, RecurringWashPlan

    to_process = []
    with transaction.atomic():
        locked_plan = RecurringWashPlan.objects.select_for_update().get(pk=plan.pk)
        unused_total = sum(
            (
                visit.prepaid_amount
                for visit in locked_plan.visits.exclude(
                    status__in=(
                        RecurringWashVisit.Status.COMPLETED,
                        RecurringWashVisit.Status.IN_PROGRESS,
                    )
                )
            ),
            Decimal("0.00"),
        )
        unused_total = min(Decimal(locked_plan.quoted_total), unused_total).quantize(CENT)
        if unused_total <= 0:
            return PaymentRefund.objects.none()

        payments = list(
            Payment.objects.select_for_update().filter(
                order_id=locked_plan.order_id,
                status=Payment.Status.PAID,
            ).order_by("created_at", "pk")
        )
        allocations = []
        already_refunded = Decimal("0.00")
        for payment in payments:
            line_total, wallet_captured, gateway_captured, item = _line_stage_amount(
                payment, locked_plan.source_booking
            )
            if line_total <= 0:
                continue
            refunded_total, refunded_wallet, refunded_gateway = _existing_refund_components(
                payment, locked_plan.source_booking
            )
            already_refunded += refunded_total
            wallet_available = wallet_captured - refunded_wallet
            gateway_available = gateway_captured - refunded_gateway
            if wallet_available < 0 or gateway_available < 0:
                raise ValueError(
                    "Existing refunds exceed the recurring payment allocation. "
                    "Manual reconciliation is required."
                )
            remaining = wallet_available + gateway_available
            if remaining > 0:
                allocations.append(
                    (payment, remaining, wallet_available, gateway_available, item)
                )

        refund_target = max(unused_total - already_refunded, Decimal("0.00")).quantize(CENT)
        if refund_target <= 0:
            to_process = list(
                PaymentRefund.objects.filter(
                    payment__order_id=locked_plan.order_id,
                    booking=locked_plan.source_booking,
                    reason=PaymentRefund.Reason.RECURRING_PLAN_CANCELLATION,
                    status=PaymentRefund.Status.PENDING,
                ).values_list("pk", flat=True)
            )
        else:
            captured_remaining = sum((row[1] for row in allocations), Decimal("0.00"))
            if captured_remaining < refund_target:
                raise ValueError(
                    "Remaining captured payment allocations are lower than the unused prepaid visit balance. "
                    "Manual payment reconciliation is required before refunding."
                )

            allocated = Decimal("0.00")
            for index, (payment, remaining, wallet_available, gateway_available, item) in enumerate(allocations):
                refund_amount = (
                    refund_target - allocated
                    if index == len(allocations) - 1
                    else (refund_target * remaining / captured_remaining).quantize(
                        CENT, rounding=ROUND_HALF_UP
                    )
                )
                refund_amount = min(refund_amount, remaining)
                wallet_refund = (
                    refund_amount * wallet_available / remaining
                ).quantize(CENT, rounding=ROUND_HALF_UP)
                wallet_refund = min(wallet_refund, wallet_available)
                gateway_refund = refund_amount - wallet_refund
                if gateway_refund > gateway_available:
                    gateway_refund = gateway_available
                    wallet_refund = refund_amount - gateway_refund
                amount = wallet_refund + gateway_refund
                if amount <= 0:
                    continue

                prior_count = PaymentRefund.objects.filter(
                    payment=payment,
                    booking=locked_plan.source_booking,
                    reason=PaymentRefund.Reason.RECURRING_PLAN_CANCELLATION,
                ).count()
                key = (
                    f"recurring-plan:{locked_plan.pk}:payment:{payment.pk}:"
                    f"part:{prior_count + 1}"
                )
                refund, was_created = PaymentRefund.objects.get_or_create(
                    idempotency_key=key,
                    defaults={
                        "payment": payment,
                        "booking": locked_plan.source_booking,
                        "order_item": item,
                        "amount": amount,
                        "wallet_amount": wallet_refund,
                        "gateway_amount": gateway_refund,
                        "reason": PaymentRefund.Reason.RECURRING_PLAN_CANCELLATION,
                        "status": PaymentRefund.Status.PENDING,
                    },
                )
                if (
                    refund.payment_id != payment.pk
                    or refund.booking_id != locked_plan.source_booking.pk
                    or refund.amount != amount
                    or refund.wallet_amount != wallet_refund
                    or refund.gateway_amount != gateway_refund
                ):
                    raise ValueError(
                        "The recurring plan refund allocation changed after it was first created. "
                        "Manual reconciliation is required."
                    )
                allocated += amount
                if refund.status == PaymentRefund.Status.PENDING:
                    to_process.append(refund.pk)

            if allocated < refund_target:
                raise ValueError("The captured recurring payment could not cover the unused visit refund.")

    for refund_id in to_process:
        process_payment_refund(refund_id)
    return PaymentRefund.objects.filter(
        payment__order_id=locked_plan.order_id,
        booking=locked_plan.source_booking,
        reason=PaymentRefund.Reason.RECURRING_PLAN_CANCELLATION,
    ).order_by("created_at")


def cancellation_review_matches(order, bookings, reviewed, *, at):
    """Reject a stale cancellation screen before changing any service or payment."""
    if not order:
        return True
    if reviewed is not None and not isinstance(reviewed, dict):
        return False
    if reviewed is not None and set(reviewed) != {str(b.pk) for b in bookings}:
        return False
    payments = list(order.payments.filter(status=Payment.Status.PAID).prefetch_related("refunds", "extra_work"))
    for booking in bookings:
        percent = applicable_percent(booking_terms(booking), booking.scheduled_at, at=at)
        estimate = cancellation_estimate(booking, payments, late_fee_percent=percent)
        if reviewed is None:
            # Older clients may still cancel for free, but never accept a new charge silently.
            if percent and (estimate is None or Decimal(estimate["fee"]) > 0):
                return False
            continue
        if reviewed.get(str(booking.pk)) != estimate or (percent and estimate is None):
            return False
    return True
