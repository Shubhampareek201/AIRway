from django.core.exceptions import ValidationError
from django.db import models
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
