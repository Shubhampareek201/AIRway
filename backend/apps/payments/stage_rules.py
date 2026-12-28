"""Shared checkout and service completion rules for reads, creation and capture."""
from datetime import timedelta
from decimal import Decimal

from django.conf import settings
from django.utils import timezone

from apps.bookings.models import Booking, BookingQuote, Order
from .models import Payment


def completion_verified(booking):
    return booking.status == Booking.Status.COMPLETED and bool(
        getattr(getattr(booking, "completion_otp", None), "verified_at", None)
    )


def balance_eligible(booking):
    # Repair work can only start once the customer accepts and pays the quote.
    if booking.booking_mode == Booking.BookingMode.INSPECTION and any(
        quote.status == BookingQuote.Status.ACCEPTED for quote in booking.quotes.all()
    ):
        return True
    return completion_verified(booking)


def checkout_window(order, attempt):
    if order.status not in (Order.Status.AWAITING_ASSIGNMENT, Order.Status.PARTIALLY_CANCELLED):
        return {}
    if attempt and attempt.status == Payment.Status.PENDING:
        kind = "payment_attempt"
        start = attempt.updated_at
        minutes = getattr(settings, "PAYMENT_TIMEOUT_MINUTES", 5)
    else:
        kind = "checkout_hold"
        start = order.created_at
        minutes = getattr(settings, "UNPAID_CHECKOUT_TIMEOUT_MINUTES", 15)
    expiry = start + timedelta(minutes=max(1, int(minutes)))
    return {
        "checkout_expires_at": expiry.isoformat(),
        "checkout_expiry_kind": kind,
        "checkout_expired": timezone.now() >= expiry,
    }


def inspection_advance(item):
    """Match the captured advance to this inspection, never to the catalogue visit price."""
    zero = Decimal("0.00")
    if not item or (item.booking.pricing_snapshot or {}).get("inspection_fee_credit_model") != "visit_fee_credit_v1":
        return None, zero
    payment = next((p for p in item.order.payments.all()
                    if p.stage == Payment.Stage.ADVANCE and p.status == Payment.Status.PAID
                    and p.customer_id == item.order.customer_id and p.appointment_group_id is None), None)
    if not payment:
        return None, zero
    rows = (payment.raw_response or {}).get("service_allocation_v1") or []
    if rows:
        amount = sum((Decimal(str(row["total"])) for row in rows
                      if row.get("booking_id") == item.booking_id and not row.get("extra_work_id")), zero)
    else:
        # Earlier orders stored only the immutable order allocation.
        allocation = (item.order.metadata or {}).get("payment_allocation_v1", {})
        amount = sum((Decimal(str(row["amount"])) for row in allocation.get("advance", [])
                      if row.get("order_item_id") == item.pk), zero)
    if amount <= zero or amount > payment.amount + payment.wallet_amount:
        return None, zero
    return payment, amount


def fully_covered_inspection(item):
    """A zero balance needs a real capture covering the accepted quote exactly."""
    if not item or item.booking.booking_mode != Booking.BookingMode.INSPECTION:
        return None
    quote_id = (item.booking.pricing_snapshot or {}).get("inspection_quote_id")
    if not quote_id or not item.booking.quotes.filter(
        pk=quote_id, status=BookingQuote.Status.ACCEPTED, total_amount=item.line_total,
    ).exists():
        return None
    allocation = (item.order.metadata or {}).get("payment_allocation_v1", {})
    if not any(row.get("order_item_id") == item.pk and Decimal(str(row["amount"])) == 0
               for row in allocation.get("balance", [])):
        return None
    payment, paid = inspection_advance(item)
    if payment and paid == item.line_total and not payment.refunds.filter(booking_id=item.booking_id).exists():
        return payment
    return None


def repair_is_paid(item):
    if not item:
        return False
    return item.order.payments.filter(
        stage=Payment.Stage.BALANCE, status=Payment.Status.PAID,
        appointment_group_id=item.booking.appointment_group_id,
    ).exists() or fully_covered_inspection(item) is not None
