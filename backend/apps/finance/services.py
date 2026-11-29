from decimal import Decimal, InvalidOperation

from django.db import IntegrityError, models, transaction
from django.utils import timezone

from .models import FinanceAccount, FinanceJournal, FinanceJournalEntry


class InvalidJournal(ValueError):
    pass


class IdempotencyConflict(ValueError):
    pass


def _money(value):
    try:
        amount = Decimal(str(value)).quantize(Decimal("0.01"))
    except (InvalidOperation, TypeError, ValueError):
        raise InvalidJournal("Every debit and credit must be a valid monetary amount.")
    if not amount.is_finite() or amount < 0:
        raise InvalidJournal("Debit and credit amounts must be finite and non-negative.")
    return amount


def _normalize_lines(lines):
    if not isinstance(lines, (list, tuple)) or len(lines) < 2:
        raise InvalidJournal("A journal requires at least two entries.")
    normalized = []
    debit_total = Decimal("0.00")
    credit_total = Decimal("0.00")
    for index, line in enumerate(lines, start=1):
        if not isinstance(line, dict) or not line.get("account_code"):
            raise InvalidJournal("Every journal entry must identify an account_code.")
        debit = _money(line.get("debit", 0))
        credit = _money(line.get("credit", 0))
        if (debit > 0) == (credit > 0):
            raise InvalidJournal("Each entry must contain either a positive debit or a positive credit, never both.")
        normalized.append({
            "account_code": str(line["account_code"]),
            "debit": debit,
            "credit": credit,
            "memo": str(line.get("memo", ""))[:255],
            "line_number": index,
        })
        debit_total += debit
        credit_total += credit
    if debit_total <= 0 or debit_total != credit_total:
        raise InvalidJournal("Journal debits and credits must be equal and greater than zero.")
    return normalized


def _same_journal(journal, *, source_type, source_id, description, normalized):
    if (
        journal.source_type != source_type
        or journal.source_id != str(source_id or "")
        or journal.description != description
    ):
        return False
    existing = list(journal.entries.select_related("account").order_by("line_number").values_list(
        "account__code", "debit", "credit", "memo"
    ))
    expected = [
        (line["account_code"], line["debit"], line["credit"], line["memo"])
        for line in normalized
    ]
    return existing == expected


@transaction.atomic
def post_journal(
    *,
    idempotency_key,
    source_type,
    source_id="",
    description,
    lines,
    effective_at=None,
    metadata=None,
):
    """Post one balanced journal exactly once. Replays return the original journal."""
    if not idempotency_key or len(str(idempotency_key)) > 160:
        raise InvalidJournal("A stable idempotency_key of at most 160 characters is required.")
    if not source_type or len(str(source_type)) > 64:
        raise InvalidJournal("A source_type of at most 64 characters is required.")
    if not description:
        raise InvalidJournal("A journal description is required.")

    normalized = _normalize_lines(lines)
    account_codes = {line["account_code"] for line in normalized}
    accounts = {
        account.code: account
        for account in FinanceAccount.objects.filter(code__in=account_codes, is_active=True)
    }
    missing = account_codes - set(accounts)
    if missing:
        raise InvalidJournal(f"Unknown or inactive finance account(s): {', '.join(sorted(missing))}.")

    source_id = str(source_id or "")
    description = str(description)[:255]
    existing = FinanceJournal.objects.filter(idempotency_key=str(idempotency_key)).first()
    if existing:
        if _same_journal(
            existing, source_type=str(source_type), source_id=source_id,
            description=description, normalized=normalized,
        ):
            return existing
        raise IdempotencyConflict("This idempotency key already belongs to a different journal.")

    try:
        with transaction.atomic():
            journal = FinanceJournal.objects.create(
                idempotency_key=str(idempotency_key),
                source_type=str(source_type),
                source_id=source_id,
                description=description,
                effective_at=effective_at or timezone.now(),
                metadata=metadata or {},
            )
            FinanceJournalEntry.objects.bulk_create([
                FinanceJournalEntry(
                    journal=journal,
                    account=accounts[line["account_code"]],
                    line_number=line["line_number"],
                    debit=line["debit"],
                    credit=line["credit"],
                    memo=line["memo"],
                )
                for line in normalized
            ])
            posted_at = timezone.now()
            updated = models.QuerySet.update(
                FinanceJournal.objects.filter(pk=journal.pk, status=FinanceJournal.Status.DRAFT),
                status=FinanceJournal.Status.POSTED,
                posted_at=posted_at,
                updated_at=posted_at,
            )
            if updated != 1:
                raise InvalidJournal("Journal could not be posted from its draft state.")
            journal.status = FinanceJournal.Status.POSTED
            journal.posted_at = posted_at
    except IntegrityError:
        # A concurrent webhook/retry may have won the unique idempotency-key race.
        existing = FinanceJournal.objects.filter(idempotency_key=str(idempotency_key)).first()
        if existing and _same_journal(
            existing, source_type=str(source_type), source_id=source_id,
            description=description, normalized=normalized,
        ):
            return existing
        if existing:
            raise IdempotencyConflict("This idempotency key already belongs to a different journal.")
        raise
    return journal
