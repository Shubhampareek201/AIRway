from decimal import Decimal, InvalidOperation

from django.db import IntegrityError, models, transaction
from django.utils import timezone

from .models import (
    FinanceAccount, FinanceJournal, FinanceJournalEntry,
    WorkerRecoveryCase, WorkerRecoveryItem, WorkerRecoveryOffset, WorkerRecoveryRemittance,
)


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



def calculate_cod_cash_allocation(*, cash_collected, worker_payout):
    """Split worker-collected COD cash against the worker's fixed payout snapshot.

    The worker retains cash only up to the amount they have earned. Any excess
    is remittable to AIRway; any shortfall remains payable by AIRway to the
    worker. This is a pure calculation and does not mark money as settled.
    """
    cash = _money(cash_collected)
    payout = _money(worker_payout)
    retained = min(cash, payout)
    return {
        "cash_collected": cash,
        "worker_cash_retained": retained,
        "airway_remittance_due": cash - retained,
        "additional_worker_payout_due": payout - retained,
    }



def allocate_cod_cash_across_earnings(*, cash_collected, earnings):
    """Allocate one appointment's worker-collected cash across its earning snapshots.

    A COD balance payment may cover several bookings in one appointment group.
    The same assigned worker collects that shared amount, so apply cash against
    each fixed earning in stable earning-id order. Any excess is remittable to
    AIRway; any shortfall remains payable to the worker. This does not settle
    either balance or mutate earning records.
    """
    cash = _money(cash_collected)
    rows = list(earnings or [])
    if not rows:
        raise InvalidJournal("COD cash cannot be allocated without linked worker earnings.")

    normalized = []
    seen_ids = set()
    for row in rows:
        if not isinstance(row, dict) or row.get("earning_id") in (None, ""):
            raise InvalidJournal("Every COD earning allocation requires an earning_id.")
        try:
            earning_id = int(row["earning_id"])
        except (TypeError, ValueError, OverflowError):
            raise InvalidJournal("Every COD earning allocation requires a valid earning id.")
        if earning_id <= 0:
            raise InvalidJournal("COD earning ids must be positive.")
        if earning_id in seen_ids:
            raise InvalidJournal("A worker earning can appear only once in a COD allocation.")
        seen_ids.add(earning_id)
        normalized.append({
            "earning_id": earning_id,
            "worker_payout": _money(row.get("worker_payout")),
        })
    normalized.sort(key=lambda row: row["earning_id"])

    remaining_cash = cash
    allocations = []
    total_payout = Decimal("0.00")
    total_retained = Decimal("0.00")
    for row in normalized:
        payout = row["worker_payout"]
        retained = min(remaining_cash, payout)
        remaining_cash -= retained
        total_payout += payout
        total_retained += retained
        allocations.append({
            "earning_id": row["earning_id"],
            "worker_payout": payout,
            "worker_cash_retained": retained,
            "additional_worker_payout_due": payout - retained,
        })

    return {
        "cash_collected": cash,
        "worker_cash_retained": total_retained,
        "airway_remittance_due": cash - total_retained,
        "additional_worker_payout_due": total_payout - total_retained,
        "earning_allocations": allocations,
    }


@transaction.atomic
def record_cod_cash_allocation(*, payment, worker, earnings):
    """Persist one immutable COD cash split for a paid appointment balance.

    This records who holds the physical cash and the remaining worker payable;
    it deliberately does not release earnings, clear the cash receivable, or
    mark any remittance/bank payout as settled.
    """
    from apps.bookings.models import BookingAssignment
    from apps.payments.models import Payment
    from apps.workers.models import WorkerEarning, WorkerProfile

    locked_payment = Payment.objects.select_for_update().get(pk=payment.pk)
    worker = WorkerProfile.objects.select_for_update().get(pk=worker.pk)
    if (
        locked_payment.status != Payment.Status.PAID
        or locked_payment.method != Payment.Method.COD
        or locked_payment.stage != Payment.Stage.BALANCE
    ):
        raise InvalidJournal("COD allocation requires a paid COD balance payment.")

    cash = _money(locked_payment.amount)
    if cash <= 0:
        raise InvalidJournal("COD cash collected must be greater than zero.")

    earning_ids = sorted({int(row.pk) for row in (earnings or [])})
    if not earning_ids:
        raise InvalidJournal("COD allocation requires at least one linked worker earning.")
    locked_earnings = list(
        WorkerEarning.objects.select_for_update()
        .filter(pk__in=earning_ids)
        .order_by("pk")
    )
    if len(locked_earnings) != len(earning_ids):
        raise InvalidJournal("One or more COD worker earnings could not be found.")
    if any(
        row.payment_id != locked_payment.pk or row.worker_id != worker.pk
        for row in locked_earnings
    ):
        raise InvalidJournal("COD earnings must belong to this payment and its assigned worker.")

    assigned_worker_ids = set(
        BookingAssignment.objects.filter(
            booking_id__in={row.booking_id for row in locked_earnings}
        ).values_list("worker_id", flat=True)
    )
    if assigned_worker_ids != {worker.pk}:
        raise InvalidJournal("All COD earning bookings must be assigned to the same collecting worker.")

    from .models import CODCashAllocation, CODCashAllocationItem
    existing = CODCashAllocation.objects.filter(payment=locked_payment).first()
    if existing is not None:
        existing_earning_ids = list(
            existing.items.order_by("earning_id").values_list("earning_id", flat=True)
        )
        if (
            existing.worker_id != worker.pk
            or existing.cash_collected != cash
            or existing_earning_ids != earning_ids
        ):
            raise IdempotencyConflict("This COD payment already has a different immutable cash allocation.")
        return existing

    if any(row.net_amount is None or _money(row.net_amount) <= 0 for row in locked_earnings):
        raise InvalidJournal("New COD allocations require positive worker payout snapshots.")

    split = allocate_cod_cash_across_earnings(
        cash_collected=cash,
        earnings=[
            {"earning_id": row.pk, "worker_payout": row.net_amount}
            for row in locked_earnings
        ],
    )

    allocation = CODCashAllocation.objects.create(
        payment=locked_payment,
        worker=worker,
        cash_collected=split["cash_collected"],
        worker_cash_retained=split["worker_cash_retained"],
        airway_remittance_due=split["airway_remittance_due"],
        additional_worker_payout_due=split["additional_worker_payout_due"],
        cash_received_at=locked_payment.paid_at or timezone.now(),
    )
    CODCashAllocationItem.objects.bulk_create([
        CODCashAllocationItem(
            allocation=allocation,
            earning_id=row["earning_id"],
            worker_payout=row["worker_payout"],
            worker_cash_retained=row["worker_cash_retained"],
            additional_worker_payout_due=row["additional_worker_payout_due"],
        )
        for row in split["earning_allocations"]
    ])
    return allocation


@transaction.atomic
def settle_cod_cash_allocation(*, allocation):
    """Recognize a worker-collected COD payment and offset retained cash against payout.

    The immutable allocation items preserve the original fixed payout snapshots.
    WorkerEarning.net_amount becomes only the remaining AIRway-payable portion,
    so the existing withdrawal flow cannot pay the worker twice for cash already
    retained at the customer's premises.
    """
    from .models import CODCashAllocation, CODCashAllocationItem
    from apps.workers.models import WorkerEarning, WorkerProfile

    worker_id = CODCashAllocation.objects.filter(pk=allocation.pk).values_list("worker_id", flat=True).get()
    WorkerProfile.objects.select_for_update().get(pk=worker_id)
    locked = CODCashAllocation.objects.select_for_update().get(pk=allocation.pk)
    settlement_key = f"cod-allocation:{locked.pk}:settlement"
    existing_journal = FinanceJournal.objects.filter(
        idempotency_key=settlement_key,
        status=FinanceJournal.Status.POSTED,
    ).first()
    if existing_journal is not None:
        return existing_journal

    items = list(
        CODCashAllocationItem.objects.select_for_update()
        .select_related("earning")
        .filter(allocation=locked)
        .order_by("earning_id")
    )
    if not items:
        raise InvalidJournal("COD allocation has no earning snapshots.")

    total_payout = sum((row.worker_payout for row in items), Decimal("0.00"))
    total_retained = sum((row.worker_cash_retained for row in items), Decimal("0.00"))
    total_due = sum((row.additional_worker_payout_due for row in items), Decimal("0.00"))
    if (
        total_retained != locked.worker_cash_retained
        or total_due != locked.additional_worker_payout_due
        or total_payout != total_retained + total_due
        or locked.cash_collected != locked.worker_cash_retained + locked.airway_remittance_due
    ):
        raise InvalidJournal("COD allocation snapshots do not reconcile to the captured cash and worker payout.")

    journal = post_journal(
        idempotency_key=settlement_key,
        source_type="cod_cash_allocation",
        source_id=locked.pk,
        description=f"COD cash allocation settlement for payment #{locked.payment_id}",
        lines=[
            {"account_code": "2030", "debit": locked.cash_collected, "credit": 0,
             "memo": "Recognize completed COD service funds"},
            {"account_code": "5030", "debit": total_payout, "credit": 0,
             "memo": "Worker payout expense for completed COD services"},
            {"account_code": "2000", "debit": total_retained, "credit": 0,
             "memo": "Offset worker payout already retained as customer cash"},
            {"account_code": "4000", "debit": 0, "credit": locked.cash_collected,
             "memo": "Completed COD service revenue"},
            {"account_code": "2000", "debit": 0, "credit": total_payout,
             "memo": "Worker payout liability before COD cash offset"},
            {"account_code": "1020", "debit": 0, "credit": total_retained,
             "memo": "Reduce worker cash receivable by retained worker payout"},
        ],
        effective_at=locked.cash_received_at,
        metadata={
            "allocation_id": locked.pk,
            "payment_id": locked.payment_id,
            "worker_id": locked.worker_id,
            "cash_collected": str(locked.cash_collected),
            "worker_cash_retained": str(total_retained),
            "airway_remittance_due": str(locked.airway_remittance_due),
            "worker_payout": str(total_payout),
            "additional_worker_payout_due": str(total_due),
            "currency": "INR",
        },
    )

    if locked.airway_remittance_due == 0:
        locked.status = CODCashAllocation.Status.RECONCILED
        locked.save(update_fields=["status", "updated_at"])

    for item in items:
        earning = WorkerEarning.objects.select_for_update().get(pk=item.earning_id)
        if earning.payment_id != locked.payment_id or earning.worker_id != locked.worker_id:
            raise InvalidJournal("COD earning no longer matches its immutable allocation.")
        if earning.withdrawal_request_id or earning.settlement_batch_id:
            raise InvalidJournal("COD earnings already reserved in another payout flow cannot be allocated.")
        earning.net_amount = item.additional_worker_payout_due
        earning.hold_reason = ""
        if item.additional_worker_payout_due > 0:
            earning.status = WorkerEarning.Status.AVAILABLE
            earning.available_at = locked.cash_received_at
            earning.save(update_fields=[
                "net_amount", "status", "hold_reason", "available_at", "updated_at",
            ])
            apply_worker_cod_remittance_offsets(earning=earning)
            apply_worker_recovery_offsets(earning=earning)
        else:
            earning.status = WorkerEarning.Status.PAID
            earning.payout_reference = f"COD-CASH-{locked.pk}"[:100]
            earning.paid_at = locked.cash_received_at
            earning.save(update_fields=[
                "net_amount", "status", "hold_reason", "payout_reference",
                "paid_at", "updated_at",
            ])
    return journal



@transaction.atomic
def apply_worker_cod_remittance_offsets(*, earning):
    """Use a future eligible worker earning to clear older COD cash due.

    The original earning payable journal is the immutable gross liability.
    This service posts a separate Dr worker-payable / Cr worker-cash-receivable
    journal and reduces only the earning's remaining withdrawable amount.
    The service acquires the worker row lock before its earning/allocation locks.
    """
    from .models import CODCashAllocation, CODCashRemittance, CODCashRemittanceOffset
    from apps.workers.models import WorkerEarning, WorkerProfile

    WorkerProfile.objects.select_for_update().get(pk=earning.worker_id)
    earning = WorkerEarning.objects.select_for_update().get(pk=earning.pk)
    if earning.status != WorkerEarning.Status.AVAILABLE:
        return earning
    payment = getattr(earning, "payment", None)
    if payment is None:
        return earning
    if payment.method == "cod":
        from .models import CODCashAllocationItem
        original_payable = sum(
            CODCashAllocationItem.objects.filter(
                earning=earning, additional_worker_payout_due__gt=0,
            ).values_list("additional_worker_payout_due", flat=True),
            Decimal("0.00"),
        )
    else:
        payable = FinanceJournal.objects.filter(
            idempotency_key=f"worker-earning:{earning.pk}:payable",
            status=FinanceJournal.Status.POSTED,
        ).first()
        if payable is None:
            return earning
        original_payable = sum(
            FinanceJournalEntry.objects.filter(
                journal=payable, account__code="2000"
            ).values_list("credit", flat=True),
            Decimal("0.00"),
        )
    if original_payable <= 0:
        return earning

    existing_offsets = list(
        CODCashRemittanceOffset.objects.select_for_update()
        .filter(earning=earning)
        .order_by("allocation__cash_received_at", "allocation_id")
    )
    already_offset = sum((row.amount for row in existing_offsets), Decimal("0.00"))
    if already_offset > original_payable:
        raise InvalidJournal("Recorded COD offsets exceed the original worker earning payable.")
    # The journal predates any refund recovery or manual adjustment. Debit
    # only newly applied cash offsets from the current, locked balance.
    if (not earning.net_amount or earning.net_amount < 0
            or earning.withdrawal_request_id or earning.settlement_batch_id):
        return earning
    starting_payable = min(original_payable - already_offset, earning.net_amount)
    remaining_payable = starting_payable

    allocations = list(
        CODCashAllocation.objects.select_for_update()
        .filter(
            worker_id=earning.worker_id,
            airway_remittance_due__gt=0,
            cash_received_at__lte=earning.available_at or timezone.now(),
        )
        .exclude(status=CODCashAllocation.Status.RECONCILED)
        .order_by("cash_received_at", "pk")
    )
    last_allocation_id = None
    for allocation in allocations:
        if remaining_payable <= 0:
            break
        allocation_offsets = sum(
            CODCashRemittanceOffset.objects.filter(allocation=allocation)
            .values_list("amount", flat=True),
            Decimal("0.00"),
        )
        allocation_remittances = sum(
            CODCashRemittance.objects.filter(allocation=allocation)
            .values_list("amount", flat=True),
            Decimal("0.00"),
        )
        outstanding = allocation.airway_remittance_due - allocation_offsets - allocation_remittances
        if outstanding <= 0:
            if allocation_remittances >= allocation.airway_remittance_due and allocation_offsets == 0:
                allocation.status = CODCashAllocation.Status.REMITTED
            else:
                allocation.status = CODCashAllocation.Status.RECONCILED
            allocation.save(update_fields=["status", "updated_at"])
            continue

        amount = min(remaining_payable, outstanding).quantize(Decimal("0.01"))
        if amount <= 0:
            continue
        key = f"cod-remittance-offset:{allocation.pk}:earning:{earning.pk}"
        journal = post_journal(
            idempotency_key=key,
            source_type="cod_remittance_offset",
            source_id=f"{allocation.pk}:{earning.pk}",
            description=f"Offset worker COD remittance due from earning #{earning.pk}",
            lines=[
                {"account_code": "2000", "debit": amount, "credit": 0,
                 "memo": "Offset future worker earning against prior COD cash due"},
                {"account_code": "1020", "debit": 0, "credit": amount,
                 "memo": "Clear worker-held COD cash receivable"},
            ],
            effective_at=earning.available_at or timezone.now(),
            metadata={
                "allocation_id": allocation.pk,
                "earning_id": earning.pk,
                "worker_id": earning.worker_id,
                "amount": str(amount),
                "currency": "INR",
            },
        )
        CODCashRemittanceOffset.objects.create(
            allocation=allocation,
            earning=earning,
            amount=amount,
            journal=journal,
        )
        remaining_payable -= amount
        last_allocation_id = allocation.pk

        if allocation_offsets + allocation_remittances + amount >= allocation.airway_remittance_due:
            allocation.status = (
                CODCashAllocation.Status.REMITTED
                if allocation_remittances >= allocation.airway_remittance_due and allocation_offsets + amount == 0
                else CODCashAllocation.Status.RECONCILED
            )
            allocation.save(update_fields=["status", "updated_at"])
        else:
            allocation.status = CODCashAllocation.Status.PARTIALLY_REMITTED
            allocation.save(update_fields=["status", "updated_at"])

    if starting_payable == remaining_payable:
        return earning
    final_payable = earning.net_amount - (starting_payable - remaining_payable)
    if final_payable < 0:
        raise InvalidJournal("COD remittance offsets cannot make a worker earning negative.")
    earning.net_amount = final_payable
    if final_payable == 0:
        earning.status = WorkerEarning.Status.PAID
        earning.payout_reference = f"COD-OFFSET-{last_allocation_id or 'SETTLED'}"[:100]
        earning.paid_at = earning.available_at or timezone.now()
        earning.save(update_fields=[
            "net_amount", "status", "payout_reference", "paid_at", "updated_at",
        ])
    else:
        earning.save(update_fields=["net_amount", "updated_at"])
    return earning


def get_worker_cod_remittance_due(*, worker_id):
    """Return the worker's outstanding COD cash receivable after all settlements."""
    from .models import CODCashAllocation, CODCashRemittance, CODCashRemittanceOffset

    due = CODCashAllocation.objects.filter(
        worker_id=worker_id,
        airway_remittance_due__gt=0,
    ).aggregate(total=models.Sum("airway_remittance_due"))["total"] or Decimal("0.00")
    offsets = CODCashRemittanceOffset.objects.filter(
        allocation__worker_id=worker_id,
    ).aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    remittances = CODCashRemittance.objects.filter(
        allocation__worker_id=worker_id,
    ).aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    return max(due - offsets - remittances, Decimal("0.00"))


@transaction.atomic
def record_cod_cash_remittance(*, allocation, amount, reference, recorded_by, received_at=None, note=""):
    """Record a verified manual UPI/bank receipt from a worker against COD cash due."""
    from .models import CODCashAllocation, CODCashRemittance, CODCashRemittanceOffset
    from apps.workers.models import WorkerProfile

    value = _money(amount)
    normalized_reference = str(reference or "").strip().upper()
    if value <= 0:
        raise InvalidJournal("COD cash remittance amount must be greater than zero.")
    if not normalized_reference or len(normalized_reference) > 120:
        raise InvalidJournal("A UTR/bank reference of 1 to 120 characters is required.")
    if not getattr(recorded_by, "is_staff", False):
        raise InvalidJournal("Only an authorized Admin can record a COD cash remittance.")

    worker_id = CODCashAllocation.objects.filter(pk=allocation.pk).values_list("worker_id", flat=True).get()
    WorkerProfile.objects.select_for_update().get(pk=worker_id)
    locked = CODCashAllocation.objects.select_for_update().get(pk=allocation.pk)

    existing = CODCashRemittance.objects.filter(reference=normalized_reference).first()
    if existing is not None:
        if existing.allocation_id == locked.pk and existing.amount == value:
            return existing
        raise IdempotencyConflict("This UTR/reference is already recorded for a different COD remittance.")

    prior_remittances = sum(
        CODCashRemittance.objects.filter(allocation=locked).values_list("amount", flat=True),
        Decimal("0.00"),
    )
    prior_offsets = sum(
        CODCashRemittanceOffset.objects.filter(allocation=locked).values_list("amount", flat=True),
        Decimal("0.00"),
    )
    outstanding = locked.airway_remittance_due - prior_remittances - prior_offsets
    if outstanding <= 0:
        raise InvalidJournal("This COD allocation has no outstanding AIRway remittance due.")
    if value > outstanding:
        raise InvalidJournal(f"Remittance exceeds the outstanding COD due of ₹{outstanding:.2f}.")

    received_at = received_at or timezone.now()
    journal = post_journal(
        idempotency_key=f"cod-cash-remittance:{locked.pk}:{normalized_reference}",
        source_type="cod_cash_remittance",
        source_id=locked.pk,
        description=f"Worker COD cash remittance for allocation #{locked.pk}",
        lines=[
            {"account_code": "1000", "debit": value, "credit": 0,
             "memo": f"Worker COD remittance received · {normalized_reference}"},
            {"account_code": "1020", "debit": 0, "credit": value,
             "memo": "Clear worker-held COD cash receivable"},
        ],
        effective_at=received_at,
        metadata={
            "allocation_id": locked.pk,
            "worker_id": locked.worker_id,
            "reference": normalized_reference,
            "recorded_by_id": recorded_by.pk,
            "amount": str(value),
            "currency": "INR",
        },
    )
    try:
        with transaction.atomic():
            remittance = CODCashRemittance.objects.create(
                allocation=locked, amount=value, reference=normalized_reference,
                received_at=received_at, recorded_by=recorded_by,
                note=str(note or "").strip(), journal=journal,
            )
    except IntegrityError:
        existing = CODCashRemittance.objects.filter(reference=normalized_reference).first()
        if existing and existing.allocation_id == locked.pk and existing.amount == value:
            return existing
        raise IdempotencyConflict("This UTR/reference was recorded concurrently; refresh the COD allocation.")

    settled_total = prior_remittances + prior_offsets + value
    if settled_total >= locked.airway_remittance_due:
        locked.status = (
            CODCashAllocation.Status.REMITTED
            if prior_offsets == 0
            else CODCashAllocation.Status.RECONCILED
        )
    else:
        locked.status = CODCashAllocation.Status.PARTIALLY_REMITTED
    locked.save(update_fields=["status", "updated_at"])
    return remittance


def record_payment_capture(payment, *, source="payment"):
    """Record captured customer funds as a liability, not as AIRway revenue."""
    gateway_amount = _money(payment.amount)
    wallet_amount = _money(payment.wallet_amount)
    total = gateway_amount + wallet_amount
    # Legacy/free bookings can reach the paid state without transferring funds.
    # Do not manufacture a zero-value journal; wallet-only captures still post
    # because their wallet_amount keeps total positive.
    if total == 0:
        return None
    lines = []
    if gateway_amount > 0:
        if payment.method == "cod":
            lines.append({"account_code": "1020", "debit": gateway_amount, "credit": 0, "memo": "Cash collected and held by assigned worker; AIRway remittance pending"})
        else:
            lines.append({"account_code": "1010", "debit": gateway_amount, "credit": 0, "memo": "Gross Razorpay capture pending settlement"})
    if wallet_amount > 0:
        lines.append({"account_code": "2020", "debit": wallet_amount, "credit": 0, "memo": "Customer wallet liability consumed for booking payment"})
    lines.append({"account_code": "2030", "debit": 0, "credit": total, "memo": "Customer funds held pending service fulfilment and allocation"})
    capture = post_journal(
        idempotency_key=f"payment:{payment.pk}:capture",
        source_type="payment_capture", source_id=payment.pk,
        description=f"Customer payment captured for payment #{payment.pk}",
        lines=lines, effective_at=payment.paid_at,
        metadata={"payment_id": payment.pk, "order_id": payment.order_id, "booking_id": payment.booking_id, "stage": payment.stage, "method": payment.method, "source": source, "gateway_amount": str(gateway_amount), "wallet_amount": str(wallet_amount), "currency": "INR"},
    )
    if payment.gateway_fee_recorded_at is not None:
        fee = _money(payment.gateway_fee_amount or 0)
        fee_tax = _money(payment.gateway_fee_tax_amount or 0)
        fee_total = fee + fee_tax
        if fee_total > 0:
            fee_lines = []
            if fee > 0:
                fee_lines.append({"account_code": "5000", "debit": fee, "credit": 0, "memo": "Razorpay processing fee excluding GST"})
            if fee_tax > 0:
                fee_lines.append({"account_code": "1030", "debit": fee_tax, "credit": 0, "memo": "GST on Razorpay processing fee; subject to tax reconciliation"})
            fee_lines.append({"account_code": "1010", "debit": 0, "credit": fee_total, "memo": "Deduct gateway fee and GST from expected Razorpay settlement"})
            post_journal(
                idempotency_key=f"payment:{payment.pk}:gateway-fee",
                source_type="gateway_fee", source_id=payment.pk,
                description=f"Razorpay fee recorded for payment #{payment.pk}",
                lines=fee_lines, effective_at=payment.gateway_fee_recorded_at,
                metadata={"payment_id": payment.pk, "gateway_fee": str(fee), "gateway_fee_tax": str(fee_tax), "source": source, "currency": "INR"},
            )
    return capture


def record_payment_refund_component(refund, *, component):
    """Journal one refund component only after its destination is confirmed."""
    from apps.payments.models import PaymentRefund

    payment = refund.payment
    if component == "wallet":
        amount = _money(refund.wallet_amount)
        if amount <= 0 or refund.wallet_component_status != PaymentRefund.ComponentStatus.CREDITED:
            return None
        confirmed_at = refund.wallet_credited_at
        destination_code = "2020"
        memo = "Customer wallet refund credited"
    elif component == "gateway":
        amount = _money(refund.gateway_amount)
        if amount <= 0 or refund.gateway_component_status != PaymentRefund.ComponentStatus.PROCESSED:
            return None
        if payment.method == "cod" or not payment.razorpay_payment_id or not refund.gateway_refund_id:
            raise InvalidJournal("A confirmed Razorpay refund requires its original payment and refund references.")
        confirmed_at = refund.gateway_processed_at
        destination_code = "1010"
        memo = "Razorpay refund confirmed by gateway"
    else:
        raise InvalidJournal("Refund component must be wallet or gateway.")

    if confirmed_at is None:
        raise InvalidJournal("A refund component cannot be journalled without its confirmed timestamp.")

    capture_key = f"payment:{payment.pk}:capture"
    if not FinanceJournal.objects.filter(
        idempotency_key=capture_key, status=FinanceJournal.Status.POSTED
    ).exists():
        record_payment_capture(payment, source="refund_reconciliation")

    return post_journal(
        idempotency_key=f"payment-refund:{refund.pk}:{component}",
        source_type="payment_refund_component",
        source_id=f"{refund.pk}:{component}",
        description=f"{component.title()} refund component for refund #{refund.pk}",
        lines=[
            {"account_code": "2030", "debit": amount, "credit": 0,
             "memo": f"Release customer funds liability for refund #{refund.pk}"},
            {"account_code": destination_code, "debit": 0, "credit": amount,
             "memo": memo},
        ],
        effective_at=confirmed_at,
        metadata={
            "refund_id": refund.pk,
            "payment_id": payment.pk,
            "booking_id": refund.booking_id,
            "component": component,
            "amount": str(amount),
            "gateway_refund_id": refund.gateway_refund_id if component == "gateway" else "",
            "currency": "INR",
        },
    )

def record_worker_earning_payable(earning, *, funding_source="customer"):
    """Move completed-service funds into the worker liability exactly once.

    The earning's initial payable is an immutable financial snapshot. Later
    edits to its manual adjustment fields must be posted as separate finance
    adjustments, not by rewriting this original journal on an idempotent sync.
    """
    existing = FinanceJournal.objects.filter(
        idempotency_key=f"worker-earning:{earning.pk}:payable",
        status=FinanceJournal.Status.POSTED,
    ).first()
    if existing is not None:
        return existing

    amount = _money(earning.net_amount)
    if amount <= 0:
        return None
    payment = getattr(earning, "payment", None)
    if funding_source == "customer":
        if payment is None or payment.method == "cod":
            # Cash collected by a worker has a different settlement path. It
            # must never be treated as money already held by AIRway.
            return None
        capture_exists = FinanceJournal.objects.filter(
            idempotency_key=f"payment:{payment.pk}:capture",
            status=FinanceJournal.Status.POSTED,
        ).exists()
        lines = []
        if capture_exists:
            gross = _money(earning.gross_amount)
            funded_from_customer = min(amount, gross)
            if funded_from_customer > 0:
                lines.append({
                    "account_code": "2030", "debit": funded_from_customer,
                    "credit": 0, "memo": "Customer funds allocated to completed worker service",
                })
            subsidy = amount - funded_from_customer
            if subsidy > 0:
                lines.append({
                    "account_code": "5030", "debit": subsidy,
                    "credit": 0, "memo": "AIRway-funded worker payout above customer service allocation",
                })
        else:
            # Payments captured before the finance ledger existed have no
            # customer-funds journal to release. Keep their opening payable
            # traceable instead of inventing a bank or settlement balance.
            lines.append({
                "account_code": "5030", "debit": amount,
                "credit": 0, "memo": "Legacy worker payable brought into the finance ledger",
            })
        lines.append({
            "account_code": "2000", "debit": 0, "credit": amount,
            "memo": "Completed worker service payout payable",
        })
    elif funding_source == "legacy":
        lines = [
            {"account_code": "5030", "debit": amount, "credit": 0, "memo": "Legacy worker payable brought into the finance ledger"},
            {"account_code": "2000", "debit": 0, "credit": amount, "memo": "Legacy worker earning payable"},
        ]
    elif funding_source == "arrival":
        lines = [
            {"account_code": "5030", "debit": amount, "credit": 0, "memo": "Travel after customer cancellation"},
            {"account_code": "2000", "debit": 0, "credit": amount, "memo": "Worker travel pay due"},
        ]
    elif funding_source == "protection":
        lines = [
            {"account_code": "5030", "debit": amount, "credit": 0, "memo": "Approved worker payment protection subsidy"},
            {"account_code": "2000", "debit": 0, "credit": amount, "memo": "Protected worker earning payable"},
        ]
    elif funding_source == "rework":
        lines = [
            {"account_code": "5020", "debit": amount, "credit": 0, "memo": "AIRway-funded rework worker compensation"},
            {"account_code": "2000", "debit": 0, "credit": amount, "memo": "Rework worker compensation payable"},
        ]
    else:
        raise InvalidJournal("Unknown worker earning funding source.")

    return post_journal(
        idempotency_key=f"worker-earning:{earning.pk}:payable",
        source_type="worker_earning_payable",
        source_id=earning.pk,
        description=f"Worker earning payable for earning #{earning.pk}",
        lines=lines,
        effective_at=getattr(earning, "available_at", None) or earning.updated_at,
        metadata={
            "earning_id": earning.pk,
            "booking_id": earning.booking_id,
            "worker_id": earning.worker_id,
            "payment_id": getattr(earning, "payment_id", None),
            "funding_source": funding_source,
            "gross_amount": str(earning.gross_amount),
            "worker_net_amount": str(amount),
            "currency": "INR",
        },
    )


def record_worker_earning_payout(earning, *, payout_reference, paid_at=None, partial_item=None):
    """Clear an existing worker payable only after an actual UPI/bank transfer is recorded."""
    reference = str(payout_reference or "").strip()
    if not reference:
        raise InvalidJournal("A bank/UPI payout reference is required.")
    payment = getattr(earning, "payment", None)
    if payment is not None and payment.method == "cod":
        if not getattr(payment, "pk", None):
            return None
        # Only the unpaid remainder of a finalized COD allocation can be paid
        # through a later worker withdrawal. The cash-retained portion has
        # already been settled against the worker payable in the allocation journal.
        from .models import CODCashAllocationItem
        cod_payable_exists = CODCashAllocationItem.objects.filter(
            earning_id=earning.pk,
            additional_worker_payout_due__gt=0,
            allocation__payment_id=payment.pk,
        ).exists()
        if not cod_payable_exists:
            return None
    else:
        accrual_key = f"worker-earning:{earning.pk}:payable"
        if not FinanceJournal.objects.filter(idempotency_key=accrual_key, status=FinanceJournal.Status.POSTED).exists():
            record_worker_earning_payable(earning, funding_source="legacy")
    key = f"worker-earning:{earning.pk}:payout"
    amount = _money(earning.net_amount)
    if partial_item is not None:
        if (partial_item.earning_id != earning.pk
                or partial_item.withdrawal_request_id != earning.withdrawal_request_id
                or not earning.reservation_remainder
                or amount != partial_item.amount + earning.reservation_remainder):
            raise InvalidJournal("Partial payout does not match the reserved earning.")
        amount = _money(partial_item.amount)
        key += f":part:{partial_item.pk}"
    if amount <= 0:
        raise InvalidJournal("Worker payout amount must be positive.")
    return post_journal(
        idempotency_key=key,
        source_type="worker_earning_payout",
        source_id=earning.pk,
        description=f"Worker payout for earning #{earning.pk}",
        lines=[
            {"account_code": "2000", "debit": amount, "credit": 0, "memo": "Worker payable settled by manual transfer"},
            {"account_code": "1000", "debit": 0, "credit": amount, "memo": f"Bank/UPI transfer reference {reference}"},
        ],
        effective_at=paid_at or earning.paid_at,
        metadata={
            "earning_id": earning.pk,
            "worker_id": earning.worker_id,
            "payout_reference": reference,
            **({"withdrawal_item_id": partial_item.pk,
                "withdrawal_id": partial_item.withdrawal_request_id} if partial_item is not None else {}),
            "currency": "INR",
        },
    )


@transaction.atomic
def create_worker_recovery_case(*, refund_review, worker, items, created_by, note):
    """Record only verified, already-paid worker exposure; never infer COD as paid cash."""
    from apps.workers.models import WorkerEarning, WorkerProfile
    from apps.payments.models import RefundFinanceReview

    clean_note = str(note or "").strip()
    if not clean_note or not getattr(created_by, "is_staff", False):
        raise InvalidJournal("An authorized staff member and an audit note are required.")
    if refund_review.status not in (RefundFinanceReview.Status.OPEN, RefundFinanceReview.Status.IN_REVIEW):
        raise InvalidJournal("Only an open refund finance review can receive a recovery case.")
    WorkerProfile.objects.select_for_update().get(pk=worker.pk)
    review = RefundFinanceReview.objects.select_for_update().get(pk=refund_review.pk)
    if review.status not in (RefundFinanceReview.Status.OPEN, RefundFinanceReview.Status.IN_REVIEW):
        raise InvalidJournal("The locked refund review is no longer open for recovery.")
    if hasattr(review, "worker_recovery_case"):
        raise IdempotencyConflict("This refund review already has a worker recovery case.")

    normalized = {}
    for row in items or []:
        try:
            raw_earning_id = Decimal(str(row["earning_id"]))
            if not raw_earning_id.is_finite() or raw_earning_id != raw_earning_id.to_integral_value():
                raise InvalidJournal("Recovery earning IDs must be whole positive integers.")
            earning_id = int(raw_earning_id)
            raw_amount = Decimal(str(row["amount"]))
            if (
                not raw_amount.is_finite()
                or raw_amount != raw_amount.quantize(Decimal("0.01"))
            ):
                raise InvalidJournal("Recovery amounts must use exact paise precision (two decimal places).")
            amount = _money(raw_amount)
        except (KeyError, TypeError, ValueError, InvalidOperation):
            raise InvalidJournal("Each recovery item needs a valid earning ID and amount.")
        if earning_id <= 0 or amount <= 0 or earning_id in normalized:
            raise InvalidJournal("Recovery amounts must be positive and each earning may appear only once.")
        normalized[earning_id] = amount
    if not normalized:
        raise InvalidJournal("At least one paid worker earning must be included.")

    earnings = list(
        WorkerEarning.objects.select_for_update().filter(
            pk__in=sorted(normalized), worker_id=worker.pk,
        ).order_by("pk")
    )
    if len(earnings) != len(normalized):
        raise InvalidJournal("Every recovery earning must belong to the selected worker.")
    from .models import CODCashAllocationItem, CODCashRemittanceOffset
    from apps.payments.models import Payment
    snapshot_rows = {
        int(row.get("earning_id")): row
        for row in (review.context_snapshot or {}).get("earnings", [])
        if row.get("earning_id") is not None
    }
    if not set(normalized).issubset(snapshot_rows):
        raise InvalidJournal("Every recovery earning must be present in the worker earnings frozen in this refund review.")
    if review.refund.amount <= 0:
        raise InvalidJournal("The linked refund amount is invalid.")
    if CODCashAllocationItem.objects.filter(earning_id__in=normalized).exists() or CODCashRemittanceOffset.objects.filter(earning_id__in=normalized).exists():
        raise InvalidJournal("COD-retained or COD-offset earnings require separate COD reconciliation and cannot enter this recovery workflow.")
    total = Decimal("0.00")
    payout_journals = {}
    for earning in earnings:
        final_paid = (earning.status == WorkerEarning.Status.PAID
                      and earning.paid_at is not None and bool(earning.payout_reference))
        if not final_paid and not earning.partial_paid_amount:
            raise InvalidJournal(f"Earning #{earning.pk} has no verified completed payout.")
        if earning.payment_id and earning.payment.method == Payment.Method.COD:
            raise InvalidJournal("COD earnings cannot be treated as a direct AIRway payout recovery.")
        if int(snapshot_rows[earning.pk].get("worker_id") or 0) != worker.pk:
            raise InvalidJournal("The refund review snapshot does not match the selected worker.")
        # Only posted bank credits count. For a split earning the unpaid
        # remainder can be on hold while Finance reviews previous transfers.
        key = f"worker-earning:{earning.pk}:payout"
        keys = [key] if final_paid else []
        if earning.partial_paid_amount:
            parts = earning.withdrawal_history.filter(
                withdrawal_request__worker=worker, withdrawal_request__status="paid",
                withdrawal_request__paid_at__isnull=False,
            ).exclude(withdrawal_request__payout_reference="").values_list("pk", flat=True)
            keys.extend(f"{key}:part:{pk}" for pk in parts)
        journals = list(FinanceJournal.objects.filter(
            idempotency_key__in=keys, status=FinanceJournal.Status.POSTED,
        ).order_by("pk"))
        if not journals or (final_paid and not any(j.idempotency_key == key for j in journals)):
            raise InvalidJournal(f"Earning #{earning.pk} has no posted bank/UPI payout journal.")
        paid_amount = sum(
            FinanceJournalEntry.objects.filter(journal__in=journals, account__code="1000")
            .values_list("credit", flat=True), Decimal("0.00")
        )
        if normalized[earning.pk] > paid_amount:
            raise InvalidJournal(f"Recovery for earning #{earning.pk} exceeds its verified payout.")
        payout_journals[earning.pk] = [journal.pk for journal in journals]
        total += normalized[earning.pk]

    if total > _money(review.refund.amount):
        raise InvalidJournal("Total worker recovery cannot exceed the linked customer refund amount.")
    case = WorkerRecoveryCase.objects.create(
        refund_review=review, worker=worker, created_by=created_by,
        note=clean_note, total_amount=total,
    )
    for earning in earnings:
        amount = normalized[earning.pk]
        journal = post_journal(
            idempotency_key=f"worker-recovery:{review.pk}:earning:{earning.pk}",
            source_type="worker_recovery",
            source_id=f"{review.pk}:{earning.pk}",
            description=f"Worker payout recovery for refund review #{review.pk}",
            lines=[
                {"account_code": "1040", "debit": amount, "credit": 0,
                 "memo": f"Recover paid worker earning #{earning.pk}"},
                {"account_code": "5030", "debit": 0, "credit": amount,
                 "memo": "Reverse worker payout expense recoverable after customer refund"},
            ],
            metadata={
                "refund_review_id": review.pk, "earning_id": earning.pk,
                "worker_id": worker.pk, "verified_payout_journal_id": payout_journals[earning.pk][-1],
                "verified_payout_journal_ids": payout_journals[earning.pk],
                "amount": str(amount), "currency": "INR",
            },
        )
        WorkerRecoveryItem.objects.create(
            recovery_case=case, earning=earning, amount=amount, journal=journal,
        )
    return case


def _worker_recovery_item_outstanding(item):
    offsets = item.offsets.aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    remittances = item.remittances.aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    outstanding = item.amount - offsets - remittances
    if outstanding < 0:
        raise InvalidJournal("Worker recovery offsets and receipts exceed the original recovery amount.")
    return outstanding


@transaction.atomic
def apply_worker_recovery_offsets(*, earning):
    """Offset future payable earnings against older worker recovery receivables."""
    from apps.workers.models import WorkerEarning, WorkerProfile

    WorkerProfile.objects.select_for_update().get(pk=earning.worker_id)
    locked = WorkerEarning.objects.select_for_update().get(pk=earning.pk)
    if locked.status != WorkerEarning.Status.AVAILABLE or locked.net_amount is None or locked.net_amount <= 0:
        return locked
    if locked.withdrawal_request_id or locked.settlement_batch_id:
        raise InvalidJournal("Reserved earnings cannot be offset for worker recovery.")
    remaining = _money(locked.net_amount)
    recovery_items = list(
        WorkerRecoveryItem.objects.select_for_update()
        .filter(recovery_case__worker_id=locked.worker_id)
        .select_related("recovery_case")
        .order_by("created_at", "pk")
    )
    for item in recovery_items:
        if remaining <= 0:
            break
        if item.earning_id == locked.pk:
            continue
        already = item.offsets.filter(earning=locked).exists()
        if already:
            continue
        due = _worker_recovery_item_outstanding(item)
        amount = min(remaining, due).quantize(Decimal("0.01"))
        if amount <= 0:
            continue
        journal = post_journal(
            idempotency_key=f"worker-recovery-offset:{item.pk}:earning:{locked.pk}",
            source_type="worker_recovery_offset",
            source_id=f"{item.pk}:{locked.pk}",
            description=f"Offset worker recovery from earning #{locked.pk}",
            lines=[
                {"account_code": "2000", "debit": amount, "credit": 0,
                 "memo": "Apply future worker payable against recovery receivable"},
                {"account_code": "1040", "debit": 0, "credit": amount,
                 "memo": "Clear worker refund recovery receivable"},
            ],
            effective_at=locked.available_at or timezone.now(),
            metadata={
                "recovery_item_id": item.pk, "earning_id": locked.pk,
                "worker_id": locked.worker_id, "amount": str(amount), "currency": "INR",
            },
        )
        WorkerRecoveryOffset.objects.create(
            recovery_item=item, earning=locked, amount=amount, journal=journal,
        )
        remaining -= amount
    locked.net_amount = remaining
    if remaining == 0:
        # A ledger offset settles the payable but is not a bank/UPI payout.
        # Keep payout_reference/paid_at untouched and expose a distinct state.
        locked.status = WorkerEarning.Status.RECOVERED
        locked.save(update_fields=["net_amount", "status", "updated_at"])
    else:
        locked.save(update_fields=["net_amount", "updated_at"])
    return locked


@transaction.atomic
def record_worker_recovery_remittance(*, recovery_item, amount, reference, recorded_by, received_at=None, note=""):
    """Record verified worker UPI/bank repayment against an outstanding recovery."""
    from apps.workers.models import WorkerProfile

    value = _money(amount)
    normalized_reference = str(reference or "").strip().upper()
    if value <= 0 or not normalized_reference or len(normalized_reference) > 120:
        raise InvalidJournal("A positive amount and valid UTR/bank reference are required.")
    if not getattr(recorded_by, "is_staff", False):
        raise InvalidJournal("Only authorized Admin staff can record worker recovery receipts.")
    WorkerProfile.objects.select_for_update().get(pk=recovery_item.recovery_case.worker_id)
    item = WorkerRecoveryItem.objects.select_for_update().select_related("recovery_case").get(pk=recovery_item.pk)
    if WorkerRecoveryRemittance.objects.filter(reference=normalized_reference).exists():
        raise IdempotencyConflict("This UTR/reference has already been recorded.")
    from .models import CODCashRemittance
    if CODCashRemittance.objects.filter(reference=normalized_reference).exists():
        raise IdempotencyConflict("This UTR/reference is already used by a COD remittance.")
    outstanding = _worker_recovery_item_outstanding(item)
    if value > outstanding:
        raise InvalidJournal("Recovery receipt exceeds the outstanding worker recovery amount.")
    journal = post_journal(
        idempotency_key=f"worker-recovery-remittance:{item.pk}:{normalized_reference}",
        source_type="worker_recovery_remittance",
        source_id=f"{item.pk}:{normalized_reference}",
        description=f"Worker recovery receipt for recovery item #{item.pk}",
        lines=[
            {"account_code": "1000", "debit": value, "credit": 0,
             "memo": f"Verified worker recovery receipt {normalized_reference}"},
            {"account_code": "1040", "debit": 0, "credit": value,
             "memo": "Clear worker refund recovery receivable"},
        ],
        effective_at=received_at or timezone.now(),
        metadata={
            "recovery_item_id": item.pk, "worker_id": item.recovery_case.worker_id,
            "reference": normalized_reference, "amount": str(value), "currency": "INR",
        },
    )
    return WorkerRecoveryRemittance.objects.create(
        recovery_item=item, amount=value, reference=normalized_reference,
        received_at=received_at or timezone.now(), recorded_by=recorded_by,
        note=str(note or "").strip(), journal=journal,
    )


def get_worker_recovery_due(*, worker_id):
    items = WorkerRecoveryItem.objects.filter(recovery_case__worker_id=worker_id)
    total = items.aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    offsets = WorkerRecoveryOffset.objects.filter(recovery_item__recovery_case__worker_id=worker_id).aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    remittances = WorkerRecoveryRemittance.objects.filter(recovery_item__recovery_case__worker_id=worker_id).aggregate(total=models.Sum("amount"))["total"] or Decimal("0.00")
    due = total - offsets - remittances
    if due < 0:
        raise InvalidJournal("Worker recovery ledger is over-settled.")
    return due


def record_retained_advance(payment, booking, fee):
    """Recognize only funds already captured in the ledger, once per service."""
    if not FinanceJournal.objects.filter(
        idempotency_key=f"payment:{payment.pk}:capture", status=FinanceJournal.Status.POSTED,
    ).exists():
        return
    return post_journal(
        idempotency_key=f"payment:{payment.pk}:retention:{booking.pk}",
        source_type="customer_cancellation_fee", source_id=booking.pk,
        description=f"Service advance retained after customer cancellation #{booking.pk}",
        effective_at=booking.cancelled_at or timezone.now(),
        metadata={"booking_id": booking.pk, "payment_id": payment.pk},
        lines=[
            {"account_code": "2030", "debit": fee, "credit": 0, "memo": "Release cancelled service advance"},
            {"account_code": "4010", "debit": 0, "credit": fee, "memo": "AIRway cancellation fee"},
        ],
    )
