from django.conf import settings
from django.core.exceptions import ValidationError
from django.db import models
from django.utils import timezone
from django.db.models import Q

from apps.core.models import TimeStampedModel


class ImmutableLedgerQuerySet(models.QuerySet):
    def update(self, **kwargs):
        raise ValidationError("Posted finance records are immutable; create a reversal or adjustment.")

    def delete(self):
        raise ValidationError("Posted finance records cannot be deleted.")

    def bulk_update(self, objs, fields, **kwargs):
        raise ValidationError("Posted finance records are immutable; create a reversal or adjustment.")

    def bulk_create(self, objs, **kwargs):
        if self.model.__name__ == "FinanceJournalEntry":
            journal_ids = {obj.journal_id for obj in objs if obj.journal_id}
            if FinanceJournal.objects.filter(pk__in=journal_ids).exclude(
                status=FinanceJournal.Status.DRAFT
            ).exists():
                raise ValidationError("Entries cannot be appended to a posted finance journal.")
        return super().bulk_create(objs, **kwargs)


class FinanceAccount(TimeStampedModel):
    class AccountType(models.TextChoices):
        ASSET = "asset", "Asset"
        LIABILITY = "liability", "Liability"
        EQUITY = "equity", "Equity"
        REVENUE = "revenue", "Revenue"
        EXPENSE = "expense", "Expense"

    class NormalBalance(models.TextChoices):
        DEBIT = "debit", "Debit"
        CREDIT = "credit", "Credit"

    code = models.CharField(max_length=12, unique=True)
    name = models.CharField(max_length=120)
    account_type = models.CharField(max_length=12, choices=AccountType.choices)
    normal_balance = models.CharField(max_length=6, choices=NormalBalance.choices)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["code"]

    def __str__(self):
        return f"{self.code} · {self.name}"


class FinanceJournal(TimeStampedModel):
    """Immutable, idempotent header for one balanced accounting event."""

    class Status(models.TextChoices):
        DRAFT = "draft", "Draft"
        POSTED = "posted", "Posted"

    status = models.CharField(max_length=8, choices=Status.choices, default=Status.DRAFT, db_index=True)
    posted_at = models.DateTimeField(null=True, blank=True)
    idempotency_key = models.CharField(max_length=160, unique=True)
    source_type = models.CharField(max_length=64, db_index=True)
    source_id = models.CharField(max_length=100, blank=True, db_index=True)
    description = models.CharField(max_length=255)
    effective_at = models.DateTimeField()
    metadata = models.JSONField(default=dict, blank=True)

    objects = ImmutableLedgerQuerySet.as_manager()

    class Meta:
        ordering = ["-effective_at", "-pk"]
        indexes = [
            models.Index(fields=["source_type", "source_id"], name="finance_journal_source_idx"),
            models.Index(fields=["effective_at", "id"], name="finance_journal_date_idx"),
        ]

    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Posted finance journals are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValidationError("Posted finance journals cannot be deleted.")

    def __str__(self):
        return f"{self.idempotency_key} · {self.description}"


class FinanceJournalEntry(TimeStampedModel):
    journal = models.ForeignKey(FinanceJournal, on_delete=models.PROTECT, related_name="entries")
    account = models.ForeignKey(FinanceAccount, on_delete=models.PROTECT, related_name="entries")
    line_number = models.PositiveSmallIntegerField()
    debit = models.DecimalField(max_digits=14, decimal_places=2, default=0)
    credit = models.DecimalField(max_digits=14, decimal_places=2, default=0)
    memo = models.CharField(max_length=255, blank=True)

    objects = ImmutableLedgerQuerySet.as_manager()

    class Meta:
        ordering = ["line_number", "pk"]
        constraints = [
            models.UniqueConstraint(fields=["journal", "line_number"], name="unique_finance_journal_line"),
            models.CheckConstraint(
                condition=(Q(debit__gt=0, credit=0) | Q(credit__gt=0, debit=0)),
                name="finance_entry_one_positive_side",
            ),
        ]
        indexes = [models.Index(fields=["account", "created_at"], name="finance_entry_account_date_idx")]

    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Posted finance entries are immutable; create a reversal or adjustment.")
        if self.journal_id and FinanceJournal.objects.filter(pk=self.journal_id).exclude(
            status=FinanceJournal.Status.DRAFT
        ).exists():
            raise ValidationError("Entries cannot be appended to a posted finance journal.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValidationError("Posted finance entries cannot be deleted.")

    def __str__(self):
        side = f"Dr ₹{self.debit}" if self.debit else f"Cr ₹{self.credit}"
        return f"{self.account.code} · {side}"


class CODCashAllocation(TimeStampedModel):
    """Immutable appointment-level snapshot of cash collected by one worker."""

    class Status(models.TextChoices):
        PENDING = "pending", "Pending reconciliation"
        PARTIALLY_REMITTED = "partially_remitted", "Partially settled"
        REMITTED = "remitted", "Remitted to AIRway"
        RECONCILED = "reconciled", "Fully reconciled"

    payment = models.OneToOneField(
        "payments.Payment",
        on_delete=models.PROTECT,
        related_name="cod_cash_allocation",
    )
    worker = models.ForeignKey(
        "workers.WorkerProfile",
        on_delete=models.PROTECT,
        related_name="cod_cash_allocations",
    )
    cash_collected = models.DecimalField(max_digits=12, decimal_places=2)
    worker_cash_retained = models.DecimalField(max_digits=12, decimal_places=2)
    airway_remittance_due = models.DecimalField(max_digits=12, decimal_places=2)
    additional_worker_payout_due = models.DecimalField(max_digits=12, decimal_places=2)
    status = models.CharField(
        max_length=20, choices=Status.choices, default=Status.PENDING, db_index=True,
    )
    cash_received_at = models.DateTimeField()

    class Meta:
        ordering = ["-cash_received_at", "-pk"]
        constraints = [
            models.CheckConstraint(condition=Q(cash_collected__gt=0), name="cod_alloc_cash_positive"),
            models.CheckConstraint(
                condition=Q(worker_cash_retained__gte=0)
                & Q(airway_remittance_due__gte=0)
                & Q(additional_worker_payout_due__gte=0),
                name="cod_alloc_amounts_nonnegative",
            ),
            models.CheckConstraint(
                condition=Q(cash_collected= models.F("worker_cash_retained") + models.F("airway_remittance_due")),
                name="cod_alloc_cash_balances",
            ),
        ]

    def __str__(self):
        return f"COD allocation for payment #{self.payment_id} · ₹{self.cash_collected}"


class CODCashAllocationItem(TimeStampedModel):
    """Fixed worker payout and cash-retention snapshot for one earning."""

    allocation = models.ForeignKey(
        CODCashAllocation, on_delete=models.PROTECT, related_name="items",
    )
    earning = models.ForeignKey(
        "workers.WorkerEarning", on_delete=models.PROTECT, related_name="cod_allocations",
    )
    worker_payout = models.DecimalField(max_digits=12, decimal_places=2)
    worker_cash_retained = models.DecimalField(max_digits=12, decimal_places=2)
    additional_worker_payout_due = models.DecimalField(max_digits=12, decimal_places=2)

    class Meta:
        ordering = ["earning_id", "pk"]
        constraints = [
            models.UniqueConstraint(fields=["allocation", "earning"], name="unique_cod_allocation_earning"),
            models.CheckConstraint(condition=Q(worker_payout__gte=0), name="cod_item_payout_nonnegative"),
            models.CheckConstraint(
                condition=Q(worker_cash_retained__gte=0) & Q(additional_worker_payout_due__gte=0),
                name="cod_item_split_nonnegative",
            ),
            models.CheckConstraint(
                condition=Q(worker_payout=models.F("worker_cash_retained") + models.F("additional_worker_payout_due")),
                name="cod_item_payout_balances",
            ),
        ]

    def __str__(self):
        return f"COD allocation #{self.allocation_id} · earning #{self.earning_id}"


class CODCashRemittanceOffset(TimeStampedModel):
    """Immutable offset of a worker's future earning against an older COD cash receivable."""

    allocation = models.ForeignKey(
        CODCashAllocation,
        on_delete=models.PROTECT,
        related_name="remittance_offsets",
    )
    earning = models.ForeignKey(
        "workers.WorkerEarning",
        on_delete=models.PROTECT,
        related_name="cod_remittance_offsets",
    )
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    journal = models.OneToOneField(
        FinanceJournal,
        on_delete=models.PROTECT,
        related_name="cod_cash_remittance_offset",
    )

    objects = ImmutableLedgerQuerySet.as_manager()

    class Meta:
        ordering = ["created_at", "pk"]
        constraints = [
            models.UniqueConstraint(
                fields=["allocation", "earning"],
                name="unique_cod_remittance_offset_pair",
            ),
            models.CheckConstraint(
                condition=Q(amount__gt=0),
                name="cod_remittance_offset_positive",
            ),
        ]

    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("COD remittance offsets are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValidationError("COD remittance offsets cannot be deleted.")

    def __str__(self):
        return f"COD offset #{self.pk} · allocation #{self.allocation_id} · earning #{self.earning_id} · ₹{self.amount}"



class WorkerRecoveryCase(TimeStampedModel):
    """Audited recovery exposure created only for worker earnings actually paid by AIRway."""
    refund_review = models.OneToOneField("payments.RefundFinanceReview", on_delete=models.PROTECT, related_name="worker_recovery_case")
    worker = models.ForeignKey("workers.WorkerProfile", on_delete=models.PROTECT, related_name="recovery_cases")
    created_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="created_worker_recovery_cases")
    note = models.TextField()
    total_amount = models.DecimalField(max_digits=12, decimal_places=2)
    created_journal = models.OneToOneField(FinanceJournal, on_delete=models.PROTECT, related_name="worker_recovery_case")
    objects = ImmutableLedgerQuerySet.as_manager()
    class Meta:
        ordering = ["-created_at", "-pk"]
        constraints = [models.CheckConstraint(condition=Q(total_amount__gt=0), name="worker_recovery_case_positive")]
    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Worker recovery cases are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)
    def delete(self, *args, **kwargs):
        raise ValidationError("Worker recovery cases cannot be deleted.")


class WorkerRecoveryItem(TimeStampedModel):
    """Immutable recovery amount attributable to one already-paid worker earning."""
    recovery_case = models.ForeignKey(WorkerRecoveryCase, on_delete=models.PROTECT, related_name="items")
    earning = models.ForeignKey("workers.WorkerEarning", on_delete=models.PROTECT, related_name="recovery_items")
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    journal = models.OneToOneField(FinanceJournal, on_delete=models.PROTECT, related_name="worker_recovery_item")
    objects = ImmutableLedgerQuerySet.as_manager()
    class Meta:
        ordering = ["pk"]
        constraints = [
            models.UniqueConstraint(fields=["recovery_case", "earning"], name="unique_recovery_case_earning"),
            models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_item_positive"),
        ]
    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Worker recovery items are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)
    def delete(self, *args, **kwargs):
        raise ValidationError("Worker recovery items cannot be deleted.")


class WorkerRecoveryOffset(TimeStampedModel):
    """Future earning applied once against an older, verified worker recovery."""
    recovery_item = models.ForeignKey(WorkerRecoveryItem, on_delete=models.PROTECT, related_name="offsets")
    earning = models.ForeignKey("workers.WorkerEarning", on_delete=models.PROTECT, related_name="recovery_offsets")
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    journal = models.OneToOneField(FinanceJournal, on_delete=models.PROTECT, related_name="worker_recovery_offset")
    objects = ImmutableLedgerQuerySet.as_manager()
    class Meta:
        ordering = ["created_at", "pk"]
        constraints = [
            models.UniqueConstraint(fields=["recovery_item", "earning"], name="unique_recovery_offset_pair"),
            models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_offset_positive"),
        ]
    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Worker recovery offsets are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)
    def delete(self, *args, **kwargs):
        raise ValidationError("Worker recovery offsets cannot be deleted.")


class WorkerRecoveryRemittance(TimeStampedModel):
    """Verified manual bank/UPI receipt against a worker recovery receivable."""
    recovery_item = models.ForeignKey(WorkerRecoveryItem, on_delete=models.PROTECT, related_name="remittances")
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    reference = models.CharField(max_length=120, unique=True)
    received_at = models.DateTimeField(default=timezone.now)
    recorded_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="recorded_worker_recovery_remittances")
    note = models.TextField(blank=True)
    journal = models.OneToOneField(FinanceJournal, on_delete=models.PROTECT, related_name="worker_recovery_remittance")
    objects = ImmutableLedgerQuerySet.as_manager()
    class Meta:
        ordering = ["-received_at", "-pk"]
        constraints = [models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_remittance_positive")]
    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("Worker recovery remittances are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)
    def delete(self, *args, **kwargs):
        raise ValidationError("Worker recovery remittances cannot be deleted.")

class CODCashRemittance(TimeStampedModel):
    """Immutable admin-recorded bank/UPI receipt of COD cash from a worker."""

    allocation = models.ForeignKey(
        CODCashAllocation, on_delete=models.PROTECT, related_name="remittances",
    )
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    reference = models.CharField(max_length=120, unique=True)
    received_at = models.DateTimeField(default=timezone.now)
    recorded_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT,
        related_name="recorded_cod_cash_remittances",
    )
    note = models.TextField(blank=True)
    journal = models.OneToOneField(
        FinanceJournal, on_delete=models.PROTECT, related_name="cod_cash_remittance",
    )

    objects = ImmutableLedgerQuerySet.as_manager()

    class Meta:
        ordering = ["-received_at", "-pk"]
        constraints = [
            models.CheckConstraint(condition=Q(amount__gt=0), name="cod_cash_remittance_positive"),
        ]

    def save(self, *args, **kwargs):
        if not self._state.adding:
            raise ValidationError("COD cash remittances are immutable; create a reversal or adjustment.")
        return super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValidationError("COD cash remittances cannot be deleted.")

    def __str__(self):
        return f"COD remittance #{self.pk} · {self.reference} · ₹{self.amount}"
