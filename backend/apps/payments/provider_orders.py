"""Durable gateway order claims. No automatic second creation on an unknown outcome."""
from uuid import uuid4

from django.db import transaction
from django.utils import timezone

from apps.bookings.models import Booking, Order
from .models import Payment

KEY = "gateway_order_create_v1"
ACTIVE = {"creating", "review"}


def creation_state(payment):
    if not payment or payment.razorpay_order_id or payment.status != Payment.Status.PENDING:
        return None
    return (payment.raw_response or {}).get(KEY, {}).get("state")


def claim(payment, payload):
    """Called under the existing payment lock, before releasing the transaction."""
    if creation_state(payment) in ACTIVE:
        raise ValueError("This payment order is being checked. Do not pay again. Contact AIRway support if it remains pending.")
    token = uuid4().hex
    # Gateway receipts are limited to 40 characters. A unique, persisted
    # receipt lets Finance find this exact attempt in an independent export.
    receipt = f"aw_{token}"
    payload = {**payload, "receipt": receipt}
    payment.raw_response = {
        **(payment.raw_response or {}),
        KEY: {"token": token, "state": "creating", "receipt": receipt,
              "amount": payload["amount"], "currency": payload["currency"],
              "started_at": timezone.now().isoformat()},
    }
    payment.save(update_fields=["raw_response", "updated_at"])
    return token, payload


def _locked(payment_id):
    order_id, booking_id = Payment.objects.filter(pk=payment_id).values_list("order_id", "booking_id").get()
    if order_id:
        Order.objects.select_for_update().get(pk=order_id)
    elif booking_id:
        Booking.objects.select_for_update().get(pk=booking_id)
    return Payment.objects.select_for_update().get(pk=payment_id)


@transaction.atomic
def mark_review(payment_id, token):
    payment = _locked(payment_id)
    attempt = (payment.raw_response or {}).get(KEY, {})
    if attempt.get("token") == token and not payment.razorpay_order_id:
        payment.raw_response = {**(payment.raw_response or {}), KEY: {**attempt, "state": "review"}}
        payment.save(update_fields=["raw_response", "updated_at"])


@transaction.atomic
def attach_created_order(payment_id, token, result, *, independent=False):
    payment = _locked(payment_id)
    attempt = (payment.raw_response or {}).get(KEY, {})
    if (attempt.get("token") != token or attempt.get("state") not in ACTIVE
            or payment.status != Payment.Status.PENDING or payment.razorpay_order_id
            or int(payment.amount * 100) != attempt.get("amount")):
        raise ValueError("Payment attempt changed. Finance must reconcile before retrying.")
    order_id = result.get("id") if isinstance(result, dict) else None
    if not isinstance(order_id, str) or not order_id:
        raise ValueError("Gateway order creation could not be confirmed.")
    for key in ("amount", "currency", "receipt"):
        if (independent or key in result) and result.get(key) != attempt.get(key):
            raise ValueError("Gateway order details do not match the stored attempt.")
    if Payment.objects.exclude(pk=payment.pk).filter(razorpay_order_id=order_id).exists():
        raise ValueError("Gateway order reference already belongs to another payment.")
    payment.razorpay_order_id = order_id
    payment.raw_response = {**(payment.raw_response or {}), KEY: {**attempt, "state": "created"}}
    payment.save(update_fields=["razorpay_order_id", "raw_response", "updated_at"])
    return payment


def create_claimed_order(client, payment_id, token, payload):
    """Network I/O occurs only after the claim transaction has committed."""
    try:
        result = client.order.create(data=payload)
        return attach_created_order(payment_id, token, result)
    except Exception:
        # A timeout could mean the gateway created the order. Never replay.
        mark_review(payment_id, token)
        raise ValueError("Payment order is being verified. Do not retry or pay again until AIRway confirms its status.") from None
