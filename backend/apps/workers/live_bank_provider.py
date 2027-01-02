"""RazorpayX verification and payout API transport; disabled by default.

The beneficiary is provisioned in the finance dashboard, then an independent
reviewer fetches its validation and matches the exact bank and worker. We never
persist the full account number or expose provider credentials to the app.
"""
import hashlib
import re

import requests
from django.conf import settings
from django.core.exceptions import ValidationError

BASE = "https://api.razorpay.com/v1/"


def configured():
    key = getattr(settings, "AIRWAY_X_KEY_ID", "")
    secret = getattr(settings, "AIRWAY_X_KEY_SECRET", "")
    source = getattr(settings, "AIRWAY_X_SOURCE_ACCOUNT", "")
    return bool(getattr(settings, "AIRWAY_X_ENABLED", False)
                and getattr(settings, "AIRWAY_X_OPERATIONAL_APPROVED", False)
                and not getattr(settings, "AIRWAY_PILOT", False)
                and not settings.WORKER_BANK_DEMO
                and key.startswith("rzp_live_") and secret and "dummy" not in secret.lower()
                and re.fullmatch(r"[0-9]{8,40}", source))


def source_fingerprint():
    return hashlib.sha256((settings.AIRWAY_X_KEY_ID + ":" + settings.AIRWAY_X_SOURCE_ACCOUNT).encode()).hexdigest()


def request(method, path, *, payload=None, idempotency=None):
    if not configured():
        raise ValidationError("Live payout provider is not configured and approved.")
    headers = {"X-Payout-Idempotency": idempotency} if idempotency else {}
    try:
        response = requests.request(method, BASE + path,
                                    auth=(settings.AIRWAY_X_KEY_ID, settings.AIRWAY_X_KEY_SECRET),
                                    headers=headers, json=payload, timeout=(5, 15), allow_redirects=False)
        if not 200 <= response.status_code < 300:
            raise ValueError("Provider rejected or did not confirm the request.")
        result = response.json()
        if not isinstance(result, dict):
            raise ValueError("Invalid reply")
        return result
    except (requests.RequestException, ValueError):
        # The response could contain private bank details. Never log it.
        raise ValidationError("Payout provider response unavailable; finance reconciliation required.") from None


def _ref(value, prefix):
    return isinstance(value, str) and bool(re.fullmatch(prefix + r"_[A-Za-z0-9]{6,80}", value))


def _normalized(text):
    return " ".join(str(text or "").casefold().split())


def verify_review(review):
    if not _ref(review.reference, "fav") or not _ref(review.provider_fund_account, "fa"):
        raise ValidationError("Enter the provider validation ID and exact saved fund account ID.")
    validation = request("GET", "fund_accounts/validations/" + review.reference)
    fund = request("GET", "fund_accounts/" + review.provider_fund_account)
    outcome = validation.get("validation_results") or {}
    validated_fund = validation.get("fund_account") or {}
    validated_id = validated_fund.get("id") if isinstance(validated_fund, dict) else None
    validated_id = validated_id or validation.get("fund_account_id")
    bank = fund.get("bank_account") or {}
    number = bank.get("account_number")
    contact_id = fund.get("contact_id")
    if (validation.get("id") != review.reference or validation.get("status") != "completed"
            or outcome.get("account_status") != "active" or validated_id != review.provider_fund_account
            or _normalized(outcome.get("registered_name")) != _normalized(review.holder_name)
            or fund.get("id") != review.provider_fund_account or fund.get("account_type") != "bank_account"
            or fund.get("active") is not True or not _ref(contact_id, "cont")
            or not isinstance(number, str) or not number.endswith(review.last4)
            or str(bank.get("ifsc", "")).upper() != review.ifsc.upper()
            or (bank.get("bank_name") and _normalized(bank["bank_name"]) != _normalized(review.bank_name))):
        raise ValidationError("Provider validation or masked beneficiary details do not match.")
    contact = request("GET", "contacts/" + contact_id)
    if contact.get("id") != contact_id or contact.get("reference_id") != f"airway-worker-{review.worker_id}":
        raise ValidationError("Provider contact is not linked to this worker.")
    return (review.worker_id, review.reference, review.provider_fund_account, review.holder_name,
            review.bank_name, review.ifsc, review.last4, source_fingerprint())


def create_transfer(attempt):
    return request("POST", "payouts", payload={
        "account_number": settings.AIRWAY_X_SOURCE_ACCOUNT,
        "fund_account_id": attempt.fund_account, "amount": int(attempt.amount * 100),
        "currency": "INR", "mode": "NEFT", "purpose": "payout",
        "queue_if_low_balance": False, "reference_id": str(attempt.reference),
        "narration": "AIRway worker payout",
    }, idempotency=str(attempt.reference))


def fetch_transfer(provider_id):
    if not _ref(provider_id, "pout"):
        raise ValidationError("Enter an exact RazorpayX payout ID.")
    return request("GET", "payouts/" + provider_id)


def ensure_active_fund(fund_id):
    if not _ref(fund_id, "fa"):
        raise ValidationError("Invalid beneficiary ID.")
    fund = request("GET", "fund_accounts/" + fund_id)
    if fund.get("id") != fund_id or fund.get("active") is not True or fund.get("account_type") != "bank_account":
        raise ValidationError("Beneficiary is no longer active.")
