"""Dual-control approval of independently obtained, masked bank verification."""
import re
from uuid import uuid4

from django.conf import settings
from django.core.exceptions import PermissionDenied, ValidationError
from django.db import transaction
from django.utils import timezone

from .models import WorkerBankReview, WorkerPayoutBank, WorkerProfile, WorkerPayoutSettlement, WorkerWithdrawalRequest, WorkerRewardWithdrawal


def enabled():
    return (getattr(settings, "AIRWAY_MANUAL_BANK_VERIFICATION", False)
            and not getattr(settings, "AIRWAY_PILOT", False)
            and not settings.WORKER_BANK_DEMO)


def allowed(user):
    from .live_bank_provider import configured
    return ((enabled() or configured()) and user.is_active and user.is_staff
            and (user.is_superuser or user.has_perm("workers.manage_worker_payouts")))


def validate_evidence(review):
    if not re.fullmatch(r"[A-Z]{4}0[A-Z0-9]{6}", review.ifsc or ""):
        raise ValidationError("Enter a verified IFSC.")
    if not re.fullmatch(r"[0-9]{4}", review.last4 or ""):
        raise ValidationError("Enter only the last four digits.")
    if (not review.reference.strip() or review.reference.strip().isdigit()
            or not review.holder_name.strip() or not review.bank_name.strip() or not review.evidence_note.strip()):
        raise ValidationError("External verification reference, verified holder, bank and evidence note are required.")
    if re.search(r"\b\d{9,18}\b", review.evidence_note):
        raise ValidationError("Do not store full account numbers or identity numbers in the review note.")


def decide(review_id, reviewer, *, approve):
    from .live_bank_provider import verify_review
    if not allowed(reviewer):
        raise PermissionDenied("Finance payout permission required.")
    review = WorkerBankReview.objects.get(pk=review_id)
    if review.state != WorkerBankReview.State.PENDING or review.submitted_by_id == reviewer.pk:
        raise ValidationError("A different finance reviewer must decide a pending record.")
    proof = None
    if approve:
        if review.provider_fund_account:
            proof = verify_review(review)  # Network outside the decision transaction.
        elif not enabled():
            raise ValidationError("Manual verification is disabled; use provider proof.")
    return _decide(review_id, reviewer, approve=approve, proof=proof)


@transaction.atomic
def _decide(review_id, reviewer, *, approve, proof):
    from .live_bank_provider import configured, source_fingerprint
    if not allowed(reviewer):
        raise PermissionDenied("Finance payout permission required.")
    worker_id = WorkerBankReview.objects.filter(pk=review_id).values_list("worker_id", flat=True).get()
    worker = WorkerProfile.objects.select_for_update().get(pk=worker_id)
    review = WorkerBankReview.objects.select_for_update().get(pk=review_id)
    if review.state != WorkerBankReview.State.PENDING:
        raise ValidationError("This review was already decided.")
    if review.submitted_by_id == reviewer.pk:
        raise ValidationError("A different authorized finance reviewer must decide this record.")
    if approve:
        validate_evidence(review)
        if worker.status != WorkerProfile.Status.APPROVED:
            raise ValidationError("Only approved workers may receive a verified payout destination.")
        current = WorkerPayoutBank.objects.filter(worker=worker).first()
        if (current.version if current else None) != review.previous_version:
            raise ValidationError("Bank details changed after submission. Create a fresh review.")
        if (WorkerWithdrawalRequest.objects.filter(worker=worker, status=WorkerWithdrawalRequest.Status.PENDING).exists()
                or WorkerPayoutSettlement.objects.filter(worker=worker, status=WorkerPayoutSettlement.Status.PENDING).exists()
                or WorkerRewardWithdrawal.objects.filter(worker=worker, status__in=(
                    WorkerRewardWithdrawal.Status.PENDING, WorkerRewardWithdrawal.Status.APPROVED,
                )).exists()):
            raise ValidationError("Resolve pending payouts before changing the beneficiary.")
        provider = "manual_verified"
        reference = review.reference
        if review.provider_fund_account:
            if not configured() or proof != (review.worker_id, review.reference, review.provider_fund_account,
                    review.holder_name, review.bank_name, review.ifsc, review.last4, source_fingerprint()):
                raise ValidationError("Provider evidence changed after verification.")
            if WorkerPayoutBank.objects.filter(provider="razorpayx", reference=review.provider_fund_account).exclude(worker=worker).exists():
                raise ValidationError("This fund account is already assigned to another worker.")
            provider, reference = "razorpayx", review.provider_fund_account
            review.provider_account_fingerprint = source_fingerprint()
        elif not enabled():
            raise ValidationError("Manual verification is disabled.")
        version = uuid4()
        WorkerPayoutBank.objects.update_or_create(worker=worker, defaults={
            "provider": provider, "reference": reference, "version": version,
            "holder_name": review.holder_name, "bank_name": review.bank_name, "ifsc": review.ifsc, "last4": review.last4,
        })
        review.state, review.bank_version = WorkerBankReview.State.APPROVED, version
        from apps.notifications.models import Notification
        Notification.objects.create(user=worker.user, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Payout bank reviewed", body="Review your masked payout bank in AIRway before requesting a withdrawal.")
    else:
        review.state = WorkerBankReview.State.REJECTED
    review.reviewed_by, review.reviewed_at = reviewer, timezone.now()
    review.save(update_fields=["state", "bank_version", "reviewed_by", "reviewed_at", "provider_account_fingerprint", "updated_at"])
