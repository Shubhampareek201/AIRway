"""Server-owned beneficiary lookup and confirmation. No live transfers or bank lookups."""
import re
import uuid

from django.conf import settings
from django.core import signing
from django.core.exceptions import ValidationError
from rest_framework import serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.throttling import UserRateThrottle
from rest_framework.views import APIView

from .models import WorkerPayoutBank, WorkerProfile


# Live readiness is explicit, not inferred from ordinary payment gateway keys.
def live_verification_configured():
    from .live_bank_provider import configured
    return configured()


LIVE_VERIFICATION_AVAILABLE = False  # Historical default; live checks use the function.

# Synthetic test records only. Never infer a holder from the worker's profile.
_DEMO_ACCOUNTS = {
    ("DEMO0000001", "000000002411"): ("demo-01", "Aarav Sharma"),
    ("DEMO0000001", "000000007302"): ("demo-02", "Meera Rao"),
}
_SALT = "workers.bank-confirmation.v1"


def demo_enabled():
    return (not getattr(settings, "AIRWAY_PRODUCTION", False)
            and settings.WORKER_BANK_DEMO and settings.RAZORPAY_KEY_ID.startswith("rzp_test_"))


def current_bank(worker):
    if worker is None:
        return None
    if demo_enabled():
        return WorkerPayoutBank.objects.filter(worker=worker, provider="demo").first()
    from .models import WorkerBankReview
    from .live_bank_provider import configured, source_fingerprint
    if configured():
        bank = WorkerPayoutBank.objects.filter(worker=worker, provider="razorpayx").first()
        if bank and WorkerBankReview.objects.filter(
            worker=worker, bank_version=bank.version, provider_fund_account=bank.reference,
            provider_account_fingerprint=source_fingerprint(), state=WorkerBankReview.State.APPROVED,
        ).exists():
            return bank
    from .manual_bank_review import enabled
    if enabled():
        bank = WorkerPayoutBank.objects.filter(worker=worker, provider="manual_verified").first()
        if bank and WorkerBankReview.objects.filter(
            worker=worker, bank_version=bank.version, reference=bank.reference,
            state=WorkerBankReview.State.APPROVED,
        ).exists():
            return bank
    return None


def display(bank):
    if not bank:
        return None
    return {
        "version": str(bank.version), "demo": bank.provider == "demo",
        "holder_name": bank.holder_name, "bank_name": bank.bank_name,
        "ifsc": bank.ifsc, "last4": bank.last4,
    }


class BankLookupThrottle(UserRateThrottle):
    scope = "worker_bank_lookup"
    rate = "12/min"


class WorkerBankVerificationView(APIView):
    permission_classes = [IsAuthenticated]
    throttle_classes = [BankLookupThrottle]

    def post(self, request):
        if not demo_enabled():
            from .manual_bank_review import enabled
            detail = ("Contact AIRway support for independent beneficiary verification."
                      if enabled() or live_verification_configured() else "Bank verification is unavailable.")
            return Response({"detail": detail}, status=503)
        if not isinstance(request.data, dict):
            return Response({"detail": "Enter the demo account details."}, status=400)
        number = request.data.get("account_number")
        ifsc = str(request.data.get("ifsc", "")).strip().upper()
        if (not isinstance(number, str) or not re.fullmatch(r"[0-9]{9,18}", number)
                or number != request.data.get("confirm_account_number")
                or not re.fullmatch(r"[A-Z]{4}0[A-Z0-9]{6}", ifsc)):
            return Response({"detail": "Check both account numbers and IFSC."}, status=400)
        record = _DEMO_ACCOUNTS.get((ifsc, number))
        if not record:
            return Response({"detail": "No matching demo account."}, status=422)
        worker = WorkerProfile.objects.filter(user=request.user).first()
        previous = current_bank(worker)
        reference, holder = record
        # The signed preview contains no account number. The client cannot set
        # the holder, change the destination or reuse another user's preview.
        token = signing.dumps({
            "user": str(request.user.pk), "reference": reference,
            "previous": str(previous.version) if previous else None,
        }, salt=_SALT)
        return Response({
            "verification": token, "demo": True, "bank_name": "AIRway Demo Bank",
            "holder_name": holder, "last4": number[-4:], "ifsc": ifsc,
        }, headers={"Cache-Control": "no-store"})


def confirmation(user, token, worker=None):
    """Called under the worker row lock, or before creating a new application."""
    invalid = serializers.ValidationError({"bank_verification": ["Verify this bank account again."]})
    if not demo_enabled() or not isinstance(token, str) or not 0 < len(token) < 1024:
        raise invalid
    try:
        proof = signing.loads(token, salt=_SALT, max_age=1800)
    except signing.BadSignature:
        raise invalid
    previous = current_bank(worker)
    if proof["user"] != str(user.pk) or proof["previous"] != (str(previous.version) if previous else None):
        raise invalid
    for (ifsc, number), (reference, holder) in _DEMO_ACCOUNTS.items():
        if proof["reference"] == reference:
            return {
                "provider": "demo", "reference": reference, "version": uuid.uuid4(),
                "holder_name": holder, "bank_name": "AIRway Demo Bank",
                "ifsc": ifsc, "last4": number[-4:],
            }
    raise invalid


def payout_destination(worker, version):
    """Resolve only the bank the worker actually reviewed, under the withdrawal lock."""
    bank = current_bank(worker)
    if not bank or worker.status != WorkerProfile.Status.APPROVED:
        raise ValidationError("An approved worker and a confirmed bank account are required.")
    if str(bank.version) != version:
        raise ValidationError("Bank details changed. Refresh and review the payout again.")
    return f"{bank} · {bank.reference}"
