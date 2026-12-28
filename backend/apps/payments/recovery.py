"""Reconcile a lost checkout callback. The customer supplies only a local payment ID."""
import logging
from uuid import uuid4

import razorpay
from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.bookings.models import Order
from .models import Payment

logger = logging.getLogger(__name__)
KEY = "gateway_check_v1"
UNRESOLVED = {"checking", "processing", "unavailable", "review"}


def _configured():
    return (settings.RAZORPAY_KEY_ID not in ("", None, "rzp_test_dummy")
            and settings.RAZORPAY_KEY_SECRET not in ("", None, "dummy_secret"))


def _online(payment):
    return bool(payment.order_id and payment.razorpay_order_id and payment.amount > 0
                and payment.method == Payment.Method.RAZORPAY
                and payment.status in (Payment.Status.PENDING, Payment.Status.FAILED))


def check_state(payment):
    return (payment.raw_response or {}).get(KEY, {}).get("state") if _online(payment) else None


def can_check(payment):
    return _online(payment) and _configured() and check_state(payment) != "review"


def require_clear_attempt(payment):
    if payment and check_state(payment) in UNRESOLVED:
        raise ValueError("This payment is being checked. Do not pay again. Refresh your order for updates.")


def _save_check(payment, state, token):
    raw = dict(payment.raw_response or {})
    raw[KEY] = {"state": state, "token": token, "at": timezone.now().timestamp()}
    # Never extend the original payment window by polling.
    Payment.objects.filter(pk=payment.pk).update(raw_response=raw)
    payment.raw_response = raw


def _lookup(payment):
    client = razorpay.Client(auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET))
    reply = client.order.payments(payment.razorpay_order_id, timeout=8)
    items = reply.get("items")
    if not isinstance(items, list) or reply.get("count") != len(items):
        return "unavailable", None
    if any(not isinstance(p, dict) or p.get("order_id") != payment.razorpay_order_id
           or not p.get("id") or p.get("amount") != int(payment.amount * 100)
           or p.get("currency") != payment.order.currency for p in items):
        return "review", None
    live = [p for p in items if p.get("status") != "failed"]
    if not live:
        if any(p.get("captured") or p.get("amount_refunded") for p in items):
            return "review", None
        return "not_captured", None
    if len(live) != 1:
        return "review", None
    entry = live[0]
    if entry.get("status") in ("authorized", "created"):
        return "processing", None
    if (entry.get("status") != "captured" or entry.get("captured") is not True
            or entry.get("amount_refunded") != 0 or entry.get("refund_status")):
        return "review", None
    return "captured", entry


def check_payment(payment_id):
    """Return (public status, version eligible for timeout or None). No lock during lookup."""
    with transaction.atomic():
        payment = Payment.objects.select_for_update().get(pk=payment_id)
        if not _online(payment):
            return payment.status, payment.updated_at if not payment.razorpay_order_id else None
        old = (payment.raw_response or {}).get(KEY, {})
        if old.get("state") == "review":
            return "review", None
        if not _configured():
            # Keep local dummy checkouts working without using mock credentials on the network.
            return "disabled", None if old.get("state") in UNRESOLVED else payment.updated_at
        cooldown = 30 if old.get("state") == "checking" else 10
        if timezone.now().timestamp() - old.get("at", 0) < cooldown:
            return old["state"], None
        token = uuid4().hex
        _save_check(payment, "checking", token)

    try:
        state, entry = _lookup(payment)
    except Exception:
        logger.warning("Provider lookup unavailable for payment %s", payment_id)
        state, entry = "unavailable", None

    with transaction.atomic():
        order = Order.objects.select_for_update().get(pk=payment.order_id)
        current = Payment.objects.select_for_update().get(pk=payment_id)
        if (not _online(current) or current.order_id != order.pk
                or current.razorpay_order_id != payment.razorpay_order_id
                or (current.raw_response or {}).get(KEY, {}).get("token") != token):
            return current.status, None
        if (current.customer_id != order.customer_id or current.customer_id != payment.customer_id
                or current.amount != payment.amount
                or current.wallet_amount != payment.wallet_amount
                or current.stage != payment.stage or current.appointment_group_id != payment.appointment_group_id
                or current.extra_work_id != payment.extra_work_id or order.currency != payment.order.currency):
            state = "review"
        if state == "captured":
            from .verify_view import _process_verified_payment
            try:
                with transaction.atomic():
                    result = _process_verified_payment(
                        current, entry["id"], current.razorpay_order_id, current.customer, "gateway_recovery",
                        gateway_fee_paise=entry.get("fee"), gateway_tax_paise=entry.get("tax"),
                    )
                    current.refresh_from_db()
                    if result.status_code >= 400 or current.status not in (Payment.Status.PAID, Payment.Status.REFUNDED):
                        raise ValueError("Capture needs manual reconciliation.")
                    return current.status, None
            except Exception:
                logger.exception("Capture requires review for payment %s", payment_id)
                current.refresh_from_db()
                state = "review"
        if state == "not_captured" and current.updated_at != payment.updated_at:
            state = "processing"
        _save_check(current, state, token)
        return state, current.updated_at if state == "not_captured" else None


class CheckPaymentView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, payment_id):
        payment = get_object_or_404(
            Payment, pk=payment_id, customer=request.user, order__customer=request.user,
            method=Payment.Method.RAZORPAY,
        )
        state, _ = check_payment(payment.pk)
        return Response({"payment_id": payment.pk, "state": state})
