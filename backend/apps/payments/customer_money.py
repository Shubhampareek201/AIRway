"""Read-only customer money breakdown. Never expose provider payloads or admin notes."""
from collections import defaultdict
from decimal import Decimal

from apps.bookings.models import Booking, BookingExtraWork, Order
from apps.wallet.models import WalletReservation

from .cash_receipts import pending_receipt, public_receipt
from .stage_rules import balance_eligible, checkout_window, completion_verified
from .models import Payment, PaymentRefund
from .refund_tracking import online_tracking

ZERO = Decimal("0.00")


def money(value):
    return format(value, ".2f")


def customer_refund(refund):
    """A wallet credit can succeed before the online component settles."""
    component = PaymentRefund.ComponentStatus
    wallet = refund.wallet_component_status
    gateway = refund.gateway_component_status
    # Older completed refunds predate separate component tracking.
    if refund.status == PaymentRefund.Status.PROCESSED:
        if refund.wallet_amount:
            wallet = component.CREDITED
        if refund.gateway_amount:
            gateway = component.PROCESSED
    return {
        "id": refund.pk,
        "payment_id": refund.payment_id,
        "booking_id": refund.booking_id,
        "extra_work_id": refund.extra_work_id,
        "amount": money(refund.amount),
        "wallet_amount": money(refund.wallet_amount),
        "gateway_amount": money(refund.gateway_amount),
        "wallet_status": wallet,
        "gateway_status": gateway,
        "wallet_credited_at": refund.wallet_credited_at,
        **online_tracking(refund),
        "gateway_processed_at": refund.gateway_processed_at,
        "gateway_refund_id": refund.gateway_refund_id or None,
        "status": refund.status,
        "reason": refund.reason,
        "created_at": refund.created_at,
        "processed_at": refund.processed_at,
        "failure_reason": (
            "Contact AIRway support with the refund reference."
            if refund.status == PaymentRefund.Status.FAILED else ""
        ),
    }


def reversal_amount(payment):
    raw = payment.raw_response or {}
    # A mismatched callback can reverse a different amount from the expected charge.
    captured = raw.get("gateway_amount")
    if isinstance(captured, int) and captured >= 0:
        return Decimal(captured) / 100
    return payment.amount


def _payment_record(payment):
    from .recovery import can_check, check_state
    held = sum((
        hold.amount for hold in payment.wallet_reservations.all()
        if hold.status == WalletReservation.Status.RESERVED
    ), ZERO)
    # An automatically reversed callback never captured the wallet reservation.
    reversed_payment = payment.status == Payment.Status.REFUNDED
    external = reversal_amount(payment) if reversed_payment else payment.amount
    wallet = ZERO if reversed_payment else payment.wallet_amount
    fees = (payment.raw_response or {}).get("cancellation_fees_v1", {})
    cash = payment.method == Payment.Method.COD
    automatic = (payment.raw_response or {}).get("automatic_refund") if reversed_payment else None
    return {
        "id": payment.pk,
        "stage": payment.stage,
        "appointment_group_id": payment.appointment_group_id,
        "extra_work_id": payment.extra_work_id,
        "method": payment.method,
        "can_check": can_check(payment),
        "check_state": check_state(payment),
        "status": payment.status,
        "amount": money(external + wallet),
        "cancellation_fee": money(sum((Decimal(str(v)) for v in fees.values()), ZERO)),
        "wallet_amount": money(wallet),
        "wallet_held": money(held),
        "online_amount": money(ZERO if cash else external),
        "cash_amount": money(payment.amount if cash else ZERO),
        "created_at": payment.created_at,
        "paid_at": payment.paid_at,
        "failed_at": payment.failed_at,
        "transaction_id": payment.razorpay_payment_id or None,
        "previous_attempts": [
            {key: attempt[key] for key in (
                "status", "amount", "wallet_amount", "online_amount", "ended_at",
                "transaction_id", "reversal_status", "reversal_reference",
            ) if key in attempt}
            for attempt in (payment.raw_response or {}).get("previous_attempts_v1", [])
            if isinstance(attempt, dict) and attempt.get("status") in ("failed", "cancelled", "refunded")
        ],
        "reversal_status": automatic.get("status") if isinstance(automatic, dict) else None,
        "reversal_reference": automatic.get("id") if isinstance(automatic, dict) else None,
    }


def _transactions(order):
    payments = sorted(
        (p for p in order.payments.all() if p.customer_id == order.customer_id),
        key=lambda p: (p.created_at, p.pk), reverse=True,
    )
    records = [_payment_record(p) for p in payments]
    totals = defaultdict(lambda: ZERO)
    refunds = []

    def count_reversal(row):
        status = row.get("reversal_status")
        if status in ("processed", "already_refunded"):
            key = "reversed"
        elif status == "failed":
            key = "reversal_review"
        else:
            key = "reversal_pending"
        totals[key] += Decimal(row["online_amount"])

    for payment, record in zip(payments, records):
        totals["wallet_held"] += Decimal(record["wallet_held"])
        if payment.status == Payment.Status.PAID:
            for key in ("wallet_amount", "online_amount", "cash_amount", "cancellation_fee"):
                totals[key] += Decimal(record[key])
        elif payment.status == Payment.Status.REFUNDED and payment.amount:
            # A late gateway charge reversed before settlement never paid the order.
            # Keep it separate from refunds of captured order funds.
            count_reversal(record)
        for attempt in record["previous_attempts"]:
            if attempt["status"] == Payment.Status.REFUNDED:
                count_reversal(attempt)
        for refund in payment.refunds.all():
            row = customer_refund(refund)
            refunds.append(row)
            returned = ZERO
            if row["wallet_status"] == PaymentRefund.ComponentStatus.CREDITED:
                returned += refund.wallet_amount
            if row["gateway_status"] == PaymentRefund.ComponentStatus.PROCESSED:
                returned += refund.gateway_amount
            totals["refunded"] += returned
            outstanding = max(ZERO, refund.amount - returned)
            attention = (
                refund.status == PaymentRefund.Status.FAILED
                or row["gateway_status"] in ("failed", "uncertain")
                or row["wallet_status"] in ("failed", "uncertain")
            )
            totals["refund_review" if attention else "refund_pending"] += outstanding
    totals["paid"] = totals["wallet_amount"] + totals["online_amount"] + totals["cash_amount"]
    totals["net_paid"] = totals["paid"] - totals["refunded"]
    refunds.sort(key=lambda row: (row["created_at"], row["id"]), reverse=True)
    summary = {key: money(totals[key]) for key in (
        "paid", "wallet_amount", "online_amount", "cash_amount", "wallet_held",
        "refunded", "refund_pending", "refund_review", "net_paid", "reversed", "reversal_pending",
        "reversal_review", "cancellation_fee",
    )}
    return payments, records, refunds, summary


def order_money(order, *, detail=False):
    """Use the same active lines and appointment boundaries on every customer screen."""
    allocation = (order.metadata or {}).get("payment_allocation_v1") or {}
    items = list(order.items.all())
    active = [item for item in items if item.booking.status != Booking.Status.CANCELLED]
    payments, records, refunds, summary = _transactions(order)
    from .recovery import UNRESOLVED, check_state
    held = {(p.stage, p.appointment_group_id, p.extra_work_id)
            for p in payments if check_state(p) in UNRESOLVED}
    checking = ZERO
    settled = {(p.stage, p.appointment_group_id) for p in payments if p.status == Payment.Status.PAID}
    advance_paid = (Payment.Stage.ADVANCE, None) in settled
    legacy_paid = (Payment.Stage.LEGACY, None) in settled
    order_balance_paid = (Payment.Stage.BALANCE, None) in settled
    staged = bool(allocation)
    open_order = bool(active) and order.status != Order.Status.CANCELLED
    legacy_ready = (
        open_order and not staged and not legacy_paid
        and order.status == Order.Status.AWAITING_PAYMENT
        and all(item.booking.status == Booking.Status.ASSIGNED for item in items)
    )
    advance = {r["order_item_id"]: Decimal(str(r["amount"])) for r in allocation.get("advance", [])}
    balance = {r["order_item_id"]: Decimal(str(r["amount"])) for r in allocation.get("balance", [])}
    advance_due = ZERO if advance_paid or not open_order else sum(
        (advance.get(item.pk, ZERO) for item in active), ZERO
    )
    advance_ready = staged and advance_due > ZERO and order.status in (
        Order.Status.AWAITING_ASSIGNMENT, Order.Status.AWAITING_PAYMENT, Order.Status.PARTIALLY_CANCELLED,
    )
    window = {}
    if advance_ready:
        attempt = next((p for p in payments if p.stage == Payment.Stage.ADVANCE
                        and p.appointment_group_id is None and p.status == Payment.Status.PENDING), None)
        window = checkout_window(order, attempt)
        if window.get("checkout_expired"):
            advance_ready = False
    if advance_due and (Payment.Stage.ADVANCE, None, None) in held:
        checking += advance_due
        advance_ready = False
        window = {}
    groups = {group.pk: [] for group in order.appointment_groups.all()}
    if not groups:
        groups[None] = []
    extras = defaultdict(lambda: ZERO)
    separate = separate_checking = extra_total = ZERO
    for item in active:
        booking = item.booking
        groups.setdefault(booking.appointment_group_id, []).append(item)
        for extra in booking.extra_work_requests.all():
            if extra.status != BookingExtraWork.Status.APPROVED:
                continue
            extra_total += extra.total_amount
            if extra.payment_status != "pending":
                continue
            if extra.payment_choice == BookingExtraWork.PaymentChoice.ADD_TO_BALANCE:
                extras[extra.appointment_group_id] += extra.total_amount
            elif extra.payment_choice == BookingExtraWork.PaymentChoice.SEPARATE:
                separate += extra.total_amount
                if any(key[2] == extra.pk for key in held):
                    separate_checking += extra.total_amount

    balance_due = ready_balance = ZERO
    group_money = {}
    cash_reviews = []
    cash_pending = ZERO
    for group_id, members in groups.items():
        paid = order_balance_paid or (Payment.Stage.BALANCE, group_id) in settled
        due = ZERO
        if open_order and staged and members and not paid:
            due = sum((balance.get(item.pk, ZERO) for item in members), ZERO) + extras[group_id]
        receipt = pending_receipt(order, group_id)
        if receipt:
            cash_reviews.append(public_receipt(receipt))
            cash_pending += due
        under_review = bool(due and not receipt and (
            (Payment.Stage.BALANCE, group_id, None) in held
            or (Payment.Stage.BALANCE, None, None) in held
        ))
        if under_review:
            checking += due
        ready = (advance_paid and due > ZERO and not receipt and not under_review
                 and all(balance_eligible(i.booking) for i in members))
        balance_due += due
        if ready:
            ready_balance += due
        group_money[group_id] = {
            "cash_review_pending": bool(receipt), "payment_check_pending": under_review,
            "balance_due": money(due), "balance_paid": paid and bool(members), "ready_for_balance": ready,
        }

    if not open_order:
        separate = separate_checking = ZERO
    checking += separate_checking
    legacy_due = order.total_amount if legacy_ready else ZERO
    if legacy_ready and (Payment.Stage.LEGACY, None, None) in held:
        checking += legacy_due
        legacy_ready = False
    due_now = ((advance_due if advance_ready else ZERO) + (legacy_due if legacy_ready else ZERO)
               + ready_balance + separate - separate_checking)
    outstanding = advance_due + legacy_due + balance_due + separate
    paid_in_full = open_order and not outstanding and (legacy_paid or (advance_paid and staged))
    summary.update({
        "due_now": money(due_now),
        "checking": money(checking),
        "due_later": money(outstanding - due_now - cash_pending - checking - (advance_due if window.get("checkout_expired") else ZERO)),
        "cash_pending": money(cash_pending),
        "checkout_expired": window.get("checkout_expired", False),
        "outstanding": money(outstanding),
        "separate_extra_due": money(separate),
        "approved_extra_total": money(extra_total),
        "fully_paid": paid_in_full,
        "cancelled": not open_order,
        "balance_payable_now": money(ready_balance),
    })
    result = {
        **window,
        "money": summary,
        "is_staged_payment": staged,
        "advance_percentage": float(allocation.get("percentage", 30)),
        "advance_total": allocation.get("advance_total"),
        "balance_total": allocation.get("balance_total"),
        "advance_paid": advance_paid,
        "balance_paid": bool(open_order and staged and advance_paid and balance_due == ZERO),
        "legacy_paid": legacy_paid,
        "advance_due": money(advance_due),
        "balance_due": money(balance_due),
        "legacy_payment_due": money(legacy_due),
        "amount_due": money(outstanding),
        "ready_for_advance": advance_ready,
        "ready_for_balance": ready_balance > ZERO,
        "ready_for_legacy_payment": legacy_ready,
        "ready_for_payment": ready_balance > ZERO or legacy_ready or separate > separate_checking,
        "all_services_verified": bool(active) and all(
            completion_verified(item.booking) for item in active
        ),
    }
    if detail:
        result["cash_reviews"] = cash_reviews
        result["payments"] = records
        result["refunds"] = refunds
    return result, group_money
