"""Two-person finance approval and provider-backed payout reconciliation.

No worker API initiates a transfer. Provider I/O never runs under row locks.
An ambiguous POST is never replayed; staff may attach an exact provider ID.
Manual settlement stays available for requests without a live attempt.
"""
import logging
from datetime import timedelta
from decimal import Decimal

from django.conf import settings
from django.core.exceptions import ValidationError
from django.db import transaction
from django.utils import timezone

from . import live_bank_provider as provider, payout_banks
from .models import (
    LivePayoutAttempt as Attempt, WorkerProfile, WorkerWithdrawalRequest as Withdrawal,
    WorkerWithdrawalRequestItem, WorkerEarning, WorkerRewardWithdrawal as Reward,
    WorkerRewardWallet, WorkerPayoutSettlement as Batch,
)

logger = logging.getLogger(__name__)
TARGETS = {Attempt.Kind.EARNINGS: Withdrawal, Attempt.Kind.REWARD: Reward, Attempt.Kind.WEEKLY: Batch}


def _finance(user):
    if not (user and user.is_active and user.is_staff and user.has_perm("workers.manage_worker_payouts")):
        raise ValidationError("Finance payout permission required.")


def has_attempt(kind, target_id):
    return Attempt.objects.filter(kind=kind, target_id=target_id).exclude(state=Attempt.State.CANCELLED).exists()


def guard_manual(kind, target_id, *, provider_attempt_id=None, reference=None):
    attempt = Attempt.objects.filter(kind=kind, target_id=target_id).exclude(state=Attempt.State.CANCELLED).first()
    if attempt and not ((provider_attempt_id == attempt.pk or attempt.state == Attempt.State.PAID)
                        and attempt.provider_status == "processed" and attempt.utr and reference == attempt.utr):
        raise ValidationError("A live transfer is reserved or submitted. Reconcile it before recording a manual payout or rejection.")


def _target_lock(kind, target_id):
    Model = TARGETS.get(kind)
    if Model is None:
        raise ValidationError("Unknown payout category.")
    worker_id = Model.objects.filter(pk=target_id).values_list("worker_id", flat=True).get()
    worker = WorkerProfile.objects.select_for_update().get(pk=worker_id)
    target = Model.objects.select_for_update().get(pk=target_id)
    return worker, target


def _amount(kind, target):
    return target.total_amount if kind == Attempt.Kind.WEEKLY else target.amount


def _validate_target(kind, worker, target, bank):
    from .earnings import _refund_review_earning_ids
    if worker.status != WorkerProfile.Status.APPROVED or not bank or bank.provider != "razorpayx":
        raise ValidationError("Approved worker and verified RazorpayX beneficiary required.")
    if _amount(kind, target) <= 0:
        raise ValidationError("Payout amount must be positive.")
    if kind != Attempt.Kind.WEEKLY and target.payout_destination != payout_banks.payout_destination(worker, str(bank.version)):
        raise ValidationError("Withdrawal destination does not match the reviewed bank version.")
    if kind == Attempt.Kind.REWARD:
        if target.status != Reward.Status.APPROVED:
            raise ValidationError("Reward withdrawal must first be approved for payout.")
        return
    if kind == Attempt.Kind.EARNINGS:
        if target.status != Withdrawal.Status.PENDING:
            raise ValidationError("Withdrawal is no longer pending.")
        items = list(WorkerWithdrawalRequestItem.objects.select_for_update().select_related("earning")
                     .filter(withdrawal_request=target).order_by("pk"))
        earnings = [item.earning for item in items]
        if not items or any(e.status != WorkerEarning.Status.RESERVED or e.withdrawal_request_id != target.pk
                            or e.worker_id != worker.pk or e.settlement_batch_id or
                            e.net_amount != i.amount + e.reservation_remainder for e, i in zip(earnings, items)):
            raise ValidationError("Reserved earnings changed or are held.")
        if sum((i.amount for i in items), Decimal("0")) != target.amount:
            raise ValidationError("Withdrawal amount no longer matches its snapshots.")
    else:
        if target.status != Batch.Status.PENDING:
            raise ValidationError("Weekly batch is no longer pending.")
        earnings = list(WorkerEarning.objects.select_for_update().filter(settlement_batch=target).order_by("pk"))
        if not earnings or any(e.status != WorkerEarning.Status.AVAILABLE or e.worker_id != worker.pk
                               or not e.net_amount or e.net_amount <= 0 for e in earnings):
            raise ValidationError("Weekly batch earnings changed or are held.")
        if sum((e.net_amount for e in earnings), Decimal("0")) != target.total_amount:
            raise ValidationError("Weekly batch total changed.")
    if _refund_review_earning_ids(earnings):
        raise ValidationError("A refund finance review must be resolved before transfer.")


@transaction.atomic
def prepare(kind, target_id, user):
    _finance(user)
    if not provider.configured():
        raise ValidationError("Live payout provider is disabled.")
    worker, target = _target_lock(kind, target_id)
    bank = payout_banks.current_bank(worker)
    _validate_target(kind, worker, target, bank)
    if Attempt.objects.filter(kind=kind, target_id=target_id).exists():
        raise ValidationError("A provider attempt already exists for this payout.")
    return Attempt.objects.create(
        kind=kind, target_id=target_id, worker=worker, amount=_amount(kind, target),
        bank_version=bank.version, fund_account=bank.reference,
        source_fingerprint=provider.source_fingerprint(), submitted_by=user,
    )


def _locked(pk):
    ref = Attempt.objects.get(pk=pk)
    worker, target = _target_lock(ref.kind, ref.target_id)
    return worker, target, Attempt.objects.select_for_update().get(pk=pk)


def _validate_attempt(worker, target, attempt):
    if not provider.configured() or attempt.source_fingerprint != provider.source_fingerprint():
        raise ValidationError("Payout source or configuration changed.")
    bank = payout_banks.current_bank(worker)
    _validate_target(attempt.kind, worker, target, bank)
    if (attempt.amount != _amount(attempt.kind, target) or attempt.bank_version != bank.version
            or attempt.fund_account != bank.reference):
        raise ValidationError("Payout amount or verified bank changed.")


@transaction.atomic
def approve(pk, user):
    _finance(user)
    worker, target, attempt = _locked(pk)
    if attempt.state != Attempt.State.DRAFT or attempt.submitted_by_id == user.pk:
        raise ValidationError("A different finance reviewer must approve the pending attempt.")
    _validate_attempt(worker, target, attempt)
    attempt.state, attempt.approved_by = Attempt.State.APPROVED, user
    attempt.save(update_fields=["state", "approved_by", "updated_at"])


@transaction.atomic
def cancel_before_send(pk, user):
    _finance(user)
    _, _, attempt = _locked(pk)
    if attempt.state not in (Attempt.State.DRAFT, Attempt.State.APPROVED):
        raise ValidationError("A submitted or uncertain transfer cannot be cancelled locally.")
    attempt.state = Attempt.State.CANCELLED
    attempt.save(update_fields=["state", "updated_at"])


@transaction.atomic
def _review(pk, message):
    _, _, attempt = _locked(pk)
    if attempt.state == Attempt.State.CANCELLED:
        return
    if attempt.state == Attempt.State.APPROVED:
        attempt.state, attempt.approved_by = Attempt.State.DRAFT, None
    elif attempt.state != Attempt.State.PAID:
        attempt.state = Attempt.State.REVIEW
    attempt.last_error = message[:255]
    attempt.save(update_fields=["state", "approved_by", "last_error", "updated_at"])


@transaction.atomic
def _claim(pk):
    worker, target, attempt = _locked(pk)
    if attempt.state != Attempt.State.APPROVED:
        return None
    _validate_attempt(worker, target, attempt)
    attempt.state = Attempt.State.SENDING
    attempt.save(update_fields=["state", "updated_at"])
    return attempt


def _matches(attempt, result):
    return (provider._ref(result.get("id"), "pout") and
            (not attempt.provider_id or attempt.provider_id == result["id"]) and
            result.get("reference_id") == str(attempt.reference) and
            result.get("fund_account_id") == attempt.fund_account and
            result.get("amount") == int(attempt.amount * 100) and result.get("currency") == "INR" and
            (not result.get("debit_account_number") or result["debit_account_number"] == settings.AIRWAY_X_SOURCE_ACCOUNT))


@transaction.atomic
def _attach(pk, result):
    _, _, attempt = _locked(pk)
    if not _matches(attempt, result):
        raise ValidationError("Provider payout reference, amount or beneficiary does not match.")
    if attempt.state in (Attempt.State.DRAFT, Attempt.State.APPROVED, Attempt.State.CANCELLED):
        raise ValidationError("Payout was not submitted.")
    if attempt.state == Attempt.State.PAID and result.get("status") == "processed":
        attempt.save(update_fields=["updated_at"])
        return attempt
    status = str(result.get("status", "unknown"))[:32]
    utr = result.get("utr")
    attempt.provider_id, attempt.provider_status = result["id"], status
    attempt.utr = utr[:100] if isinstance(utr, str) else ""
    was_paid = attempt.state == Attempt.State.PAID
    attempt.state = Attempt.State.PENDING if not was_paid and status in (
        "queued", "pending", "processing", "initiated", "processed", "scheduled",
    ) else Attempt.State.REVIEW
    attempt.last_error = "" if attempt.state == Attempt.State.PENDING else "Provider status requires finance review."
    attempt.save(update_fields=["provider_id", "provider_status", "utr", "state", "last_error", "updated_at"])
    return attempt


@transaction.atomic
def _settle(pk):
    worker, target, attempt = _locked(pk)
    if attempt.state == Attempt.State.PAID:
        return
    if attempt.provider_status != "processed" or not attempt.utr:
        return
    _finance(attempt.approved_by)
    if attempt.kind == Attempt.Kind.EARNINGS:
        from .earnings import mark_worker_withdrawal_paid
        mark_worker_withdrawal_paid(target.pk, attempt.utr, attempt.approved_by, provider_attempt_id=attempt.pk)
    elif attempt.kind == Attempt.Kind.WEEKLY:
        from .earnings import mark_worker_payout_settlement_paid
        mark_worker_payout_settlement_paid(target.pk, attempt.utr, attempt.approved_by, provider_attempt_id=attempt.pk)
    else:
        if target.status == Reward.Status.PAID and target.payout_reference == attempt.utr:
            pass  # Reconciliation of an already recorded transfer.
        elif target.status == Reward.Status.APPROVED:
            wallet = WorkerRewardWallet.objects.select_for_update().get(pk=target.wallet_id)
            wallet.total_withdrawn += target.amount
            wallet.save(update_fields=["total_withdrawn", "updated_at"])
            target.status, target.payout_reference = Reward.Status.PAID, attempt.utr
            target.processed_by, target.processed_at = attempt.approved_by, timezone.now()
            target.save(update_fields=["status", "payout_reference", "processed_by", "processed_at", "updated_at"])
        else:
            raise ValidationError("Reward withdrawal state changed after provider transfer.")
    attempt.state, attempt.last_error = Attempt.State.PAID, ""
    attempt.save(update_fields=["state", "last_error", "updated_at"])


def process(pk, *, provider_id=None):
    if not provider.configured() or transaction.get_connection().in_atomic_block:
        return
    try:
        attempt = Attempt.objects.get(pk=pk)
        if attempt.source_fingerprint != provider.source_fingerprint():
            raise ValidationError("Payout source changed; independent review required.")
        if attempt.state == Attempt.State.APPROVED and provider_id is None:
            attempt = _claim(pk)
            if attempt is None:
                return
            provider.ensure_active_fund(attempt.fund_account)
            result = provider.create_transfer(attempt)
        elif attempt.state in (Attempt.State.SENDING, Attempt.State.PENDING, Attempt.State.REVIEW, Attempt.State.PAID):
            ref = provider_id or attempt.provider_id
            if not ref:
                # No POST replay, even when the external request timed out.
                if attempt.state == Attempt.State.SENDING and attempt.updated_at < timezone.now() - timedelta(minutes=5):
                    _review(pk, "Submission outcome unknown. Attach exact provider payout ID from finance dashboard.")
                return
            result = provider.fetch_transfer(ref)
        else:
            return
        attached = _attach(pk, result)
        if attached.provider_status == "processed" and attached.utr:
            _settle(pk)
    except Exception:
        logger.warning("Live payout #%s needs reconciliation. No additional transfer was initiated.", pk)
        _review(pk, "Verify provider transfer and existing ledger; do not submit a second payout.")


def process_due():
    if not provider.configured():
        return
    from django.db.models import Q
    ids = Attempt.objects.filter(
        Q(state__in=(Attempt.State.APPROVED, Attempt.State.SENDING, Attempt.State.PENDING))
        | Q(state=Attempt.State.REVIEW, provider_id__isnull=False, updated_at__lt=timezone.now() - timedelta(minutes=15))
        | Q(state=Attempt.State.PAID, created_at__gte=timezone.now() - timedelta(days=7),
            updated_at__lt=timezone.now() - timedelta(days=1))
    ).order_by("updated_at", "pk").values_list("pk", flat=True)[:100]
    for pk in list(ids):
        process(pk)
