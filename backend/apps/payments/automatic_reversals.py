"""Durable reversal claims for captured attempts that cannot be applied.

A claim blocks checkout and normal capture even if the process dies. Only a
fresh queued claim can issue money. A timed-out POST is reconciled by GET or a
signed refund event, never replayed. No provider I/O under database locks.
"""
import logging
import re
from datetime import timedelta
from uuid import uuid4

import razorpay
import requests
from django.conf import settings
from django.db import transaction
from django.utils import timezone
from rest_framework.response import Response

from .models import Payment
from .provider_orders import _locked

logger = logging.getLogger(__name__)
KEY = "gateway_reversal_v1"
HELD = ("queued", "processing", "issued", "review")


def state(payment):
    if payment is None:
        return None
    return (payment.raw_response or {}).get(KEY, {}).get("state")


def _write(payment, claim, **extra):
    payment.raw_response = {**(payment.raw_response or {}), KEY: claim, **extra}
    payment.save(update_fields=["raw_response", "updated_at"])


def _pending(payment):
    return Response({
        "detail": "Payment could not be applied. AIRway is checking the reversal; do not pay again until confirmed.",
        "status": payment.status, "payment_id": payment.pk, "reversal_pending": True,
    }, status=202)


def _finalize(payment, claim, result):
    """Called only after proof of the exact reversal, under the payment lock."""
    from apps.wallet.services import release_wallet_reservation
    from apps.notifications.models import Notification

    refund_status = result["status"]
    finished = refund_status in ("processed", "already_refunded", "wallet_only")
    first = payment.status != Payment.Status.REFUNDED
    if payment.wallet_amount:
        release_wallet_reservation(payment, reason=claim["reason"])
    payment.razorpay_payment_id = claim["capture_id"]
    payment.status = Payment.Status.REFUNDED
    payment.failed_at = payment.failed_at or timezone.now()
    claim = {**claim, "state": "done" if finished else "issued",
             "refund_id": result.get("id"), "updated_at": timezone.now().isoformat()}
    payment.raw_response = {
        **(payment.raw_response or {}), KEY: claim,
        "automatic_refund": {"status": refund_status, "id": result.get("id")},
        "gateway_amount": claim["amount"], "reason": claim["reason"],
        "source": claim["source"], "refunded_at": timezone.now().isoformat(),
    }
    payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
    if first:
        Notification.objects.create(
            user=payment.customer, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Payment reversal", body="This payment could not be applied. Check your booking for the refund status.",
            channel=Notification.Channel.IN_APP,
            data={"payment_id": payment.pk, "order_id": payment.order_id, "booking_id": payment.booking_id},
        )


@transaction.atomic
def queue(payment_id, capture_id, order_id, *, amount, currency, reason, source):
    payment = _locked(payment_id)
    if payment.razorpay_order_id != (order_id or "") or (payment.razorpay_payment_id and payment.razorpay_payment_id != capture_id):
        return Response({"detail": "Payment reference changed; staff review required."}, status=409)
    if state(payment) in HELD:
        return _pending(payment)
    if payment.status in (Payment.Status.PAID, Payment.Status.REFUNDED):
        return Response({"detail": "Payment already settled.", "status": payment.status, "payment_id": payment.pk}, status=200)
    if (type(amount) is not int or amount < 0 or
            (amount and (not isinstance(capture_id, str) or not re.fullmatch(r"pay_[A-Za-z0-9]+", capture_id)))):
        return Response({"detail": "Invalid capture reference; AIRway must review this payment."}, status=409)
    claim = {
        "state": "queued", "token": uuid4().hex, "capture_id": capture_id or "",
        "order_id": order_id or "", "amount": amount, "currency": currency,
        "reason": reason, "source": source, "updated_at": timezone.now().isoformat(),
    }
    _write(payment, claim)
    if not amount:
        _finalize(payment, claim, {"status": "wallet_only"})
        return Response({"detail": "Wallet payment reversed.", "status": payment.status, "payment_id": payment.pk})
    return _pending(payment)


def queue_expected(payment, capture_id, order_id, reason, source):
    return queue(payment.pk, capture_id, order_id, amount=int(payment.amount * 100),
                 currency=payment.order.currency if payment.order_id else "INR", reason=reason, source=source)


def _claim_matches(payment, token):
    return (payment.raw_response or {}).get(KEY, {}).get("token") == token


@transaction.atomic
def _review(payment_id, token):
    payment = _locked(payment_id)
    if _claim_matches(payment, token) and state(payment) in HELD:
        claim = payment.raw_response[KEY]
        _write(payment, {**claim, "state": "review", "updated_at": timezone.now().isoformat()})


def _get(path):
    response = requests.get("https://api.razorpay.com/v1/" + path,
                            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET), timeout=8, allow_redirects=False)
    response.raise_for_status()
    result = response.json()
    if not isinstance(result, dict):
        raise ValueError("Invalid gateway reply")
    return result


def _matches_capture(result, claim):
    return (result.get("id") == claim["capture_id"] and result.get("order_id") == claim["order_id"]
            and result.get("amount") == claim["amount"] and result.get("currency") == claim["currency"]
            and result.get("status") in ("captured", "refunded"))


def _matches_refund(result, claim):
    notes = result.get("notes") or {}
    return (isinstance(notes, dict) and notes.get("airway_reversal_token") == claim["token"]
            and result.get("payment_id") == claim["capture_id"]
            and result.get("amount") == claim["amount"] and isinstance(result.get("id"), str)
            and bool(re.fullmatch(r"rfnd_[A-Za-z0-9]+", result["id"])))


@transaction.atomic
def _apply(payment_id, token, result):
    payment = _locked(payment_id)
    if not _claim_matches(payment, token) or state(payment) not in HELD:
        return
    claim = payment.raw_response[KEY]
    if result.get("status") != "already_refunded" and not _matches_refund(result, claim):
        raise ValueError("Refund reference mismatch")
    if result.get("status") not in ("processed", "pending", "created", "already_refunded"):
        _write(payment, {**claim, "state": "review", "refund_id": result.get("id"),
                         "updated_at": timezone.now().isoformat()},
               automatic_refund={"status": "review", "id": result.get("id")})
        return
    _finalize(payment, claim, result)


def process(payment_id):
    from .recovery import _configured
    if not _configured() or transaction.get_connection().in_atomic_block:
        return
    with transaction.atomic():
        payment = _locked(payment_id)
        claim = dict((payment.raw_response or {}).get(KEY) or {})
        if claim.get("state") not in HELD:
            return
        fresh = claim["state"] == "queued"
        if fresh:
            claim.update(state="processing", updated_at=timezone.now().isoformat())
            _write(payment, claim)
        elif claim["state"] == "processing":
            from django.utils.dateparse import parse_datetime
            updated = parse_datetime(claim.get("updated_at", ""))
            if updated and updated > timezone.now() - timedelta(minutes=5):
                return  # Original request may still be in flight.
    try:
        capture = _get("payments/" + claim["capture_id"])
        if not _matches_capture(capture, claim):
            raise ValueError("Capture changed")
        if capture.get("status") == "refunded" and capture.get("amount_refunded") == claim["amount"]:
            _apply(payment_id, claim["token"], {"status": "already_refunded", "id": claim.get("refund_id")})
            return
        if fresh and capture.get("status") == "captured" and capture.get("amount_refunded") == 0:
            gateway = razorpay.Client(auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET))
            result = gateway.payment.refund(claim["capture_id"], {
                "amount": claim["amount"],
                "notes": {"airway_payment_id": str(payment_id), "airway_reversal_token": claim["token"]},
            })
            _apply(payment_id, claim["token"], result)
            return
        # Independent reconciliation: no second POST, including after a crash.
        if claim.get("refund_id"):
            result = _get("refunds/" + claim["refund_id"])
        else:
            reply = _get("payments/" + claim["capture_id"] + "/refunds")
            matches = [row for row in reply.get("items", []) if isinstance(row, dict) and _matches_refund(row, claim)]
            if len(matches) != 1:
                raise ValueError("Reversal outcome unknown; finance review")
            result = matches[0]
        _apply(payment_id, claim["token"], result)
    except Exception:
        logger.warning("Reversal #%s requires reconciliation; no repeat refund will be sent.", payment_id)
        _review(payment_id, claim["token"])


def handle_event(entity, event_type):
    notes = entity.get("notes") or {}
    token = notes.get("airway_reversal_token") if isinstance(notes, dict) else None
    pk = notes.get("airway_payment_id") if isinstance(notes, dict) else None
    if not token or not str(pk).isdecimal():
        return False
    payment = Payment.objects.filter(pk=pk).first()
    if not payment or not _claim_matches(payment, token):
        return False
    if _matches_refund(entity, payment.raw_response[KEY]):
        result = {**entity, "status": "processed" if event_type == "refund.processed" else "failed"}
        _apply(payment.pk, token, result)
    return True


def process_pending():
    # Old claims are retried by read-only reconciliation only.
    ids = Payment.objects.filter(raw_response__gateway_reversal_v1__state__in=HELD).order_by("updated_at", "pk").values_list("pk", flat=True)[:100]
    for pk in list(ids):
        try:
            process(pk)
        except Exception:
            logger.exception("Could not reconcile reversal #%s", pk)
