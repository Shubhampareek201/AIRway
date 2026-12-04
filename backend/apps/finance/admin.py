from decimal import Decimal

from django.contrib import admin
from django.core.exceptions import ValidationError
from unfold.admin import ModelAdmin

from .models import (
    CODCashAllocation,
    CODCashAllocationItem,
    CODCashRemittance,
    CODCashRemittanceOffset,
    FinanceAccount,
    FinanceJournal,
    FinanceJournalEntry,
    WorkerRecoveryCase,
    WorkerRecoveryItem,
    WorkerRecoveryOffset,
    WorkerRecoveryRemittance,
)


@admin.register(FinanceAccount)
class FinanceAccountAdmin(ModelAdmin):
    list_display = ("code", "name", "account_type", "normal_balance", "is_active")
    list_filter = ("account_type", "normal_balance", "is_active")
    search_fields = ("code", "name")
    readonly_fields = tuple(field.name for field in FinanceAccount._meta.fields)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


class FinanceJournalEntryInline(admin.TabularInline):
    model = FinanceJournalEntry
    extra = 0
    can_delete = False
    fields = ("line_number", "account", "debit", "credit", "memo")
    readonly_fields = fields


@admin.register(FinanceJournal)
class FinanceJournalAdmin(ModelAdmin):
    list_display = ("id", "status", "effective_at", "source_type", "source_id", "description", "idempotency_key")
    list_filter = ("source_type", "effective_at")
    search_fields = ("idempotency_key", "source_id", "description")
    readonly_fields = tuple(field.name for field in FinanceJournal._meta.fields)
    inlines = (FinanceJournalEntryInline,)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False



class CODCashAllocationItemInline(admin.TabularInline):
    model = CODCashAllocationItem
    extra = 0
    can_delete = False
    fields = (
        "earning", "worker_payout", "worker_cash_retained",
        "additional_worker_payout_due",
    )
    readonly_fields = fields



class CODCashRemittanceOffsetInline(admin.TabularInline):
    model = CODCashRemittanceOffset
    extra = 0
    can_delete = False
    fields = ("earning", "amount", "journal", "created_at")
    readonly_fields = fields

    def has_add_permission(self, request, obj=None):
        return False



class CODCashRemittanceInline(admin.TabularInline):
    model = CODCashRemittance
    extra = 0
    can_delete = False
    fields = ("amount", "reference", "received_at", "recorded_by", "journal")
    readonly_fields = fields

    def has_add_permission(self, request, obj=None):
        return False


@admin.register(CODCashRemittance)
class CODCashRemittanceAdmin(ModelAdmin):
    list_display = ("id", "allocation", "amount", "reference", "received_at", "recorded_by", "journal")
    autocomplete_fields = ("allocation",)
    list_filter = ("received_at",)
    search_fields = ("reference", "allocation__payment__id", "allocation__worker__user__phone")
    fields = ("allocation", "amount", "reference", "received_at", "note", "recorded_by", "journal")
    readonly_fields = ("recorded_by", "journal")

    def save_model(self, request, obj, form, change):
        if change:
            raise ValidationError("COD cash remittance records are immutable.")
        from .services import IdempotencyConflict, InvalidJournal, record_cod_cash_remittance
        try:
            record = record_cod_cash_remittance(
                allocation=obj.allocation, amount=obj.amount, reference=obj.reference,
                received_at=obj.received_at, recorded_by=request.user, note=obj.note,
            )
        except (IdempotencyConflict, InvalidJournal) as exc:
            raise ValidationError(str(exc))
        obj.pk = record.pk
        obj._state.adding = False
        obj._state.db = record._state.db
        obj.recorded_by = record.recorded_by
        obj.journal = record.journal
        obj.created_at = record.created_at
        obj.updated_at = record.updated_at

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(CODCashRemittanceOffset)
class CODCashRemittanceOffsetAdmin(ModelAdmin):
    list_display = ("id", "allocation", "earning", "amount", "journal", "created_at")
    list_filter = ("created_at",)
    search_fields = ("allocation__payment__id", "earning__booking__id", "journal__idempotency_key")
    readonly_fields = tuple(field.name for field in CODCashRemittanceOffset._meta.fields)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(CODCashAllocation)
class CODCashAllocationAdmin(ModelAdmin):
    list_display = (
        "id", "payment", "worker", "cash_collected", "worker_cash_retained",
        "airway_remittance_due", "outstanding_due", "additional_worker_payout_due", "status",
        "cash_received_at",
    )
    list_filter = ("status", "cash_received_at")
    search_fields = ("payment__id", "worker__user__phone")
    readonly_fields = tuple(field.name for field in CODCashAllocation._meta.fields)
    inlines = (CODCashAllocationItemInline, CODCashRemittanceOffsetInline, CODCashRemittanceInline)

    @admin.display(description="Outstanding due")
    def outstanding_due(self, obj):
        remitted = sum(obj.remittances.values_list("amount", flat=True), Decimal("0.00"))
        adjusted = sum(obj.remittance_offsets.values_list("amount", flat=True), Decimal("0.00"))
        return max(obj.airway_remittance_due - remitted - adjusted, Decimal("0.00"))

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False



class WorkerRecoveryItemInline(admin.TabularInline):
    model = WorkerRecoveryItem
    extra = 0
    can_delete = False
    fields = ("earning", "amount", "journal", "created_at")
    readonly_fields = fields

    def has_add_permission(self, request, obj=None):
        return False


@admin.register(WorkerRecoveryCase)
class WorkerRecoveryCaseAdmin(ModelAdmin):
    list_display = ("id", "refund_review", "worker", "total_amount", "created_by", "created_at")
    list_filter = ("created_at",)
    search_fields = ("refund_review__refund__id", "worker__user__phone", "note")
    readonly_fields = tuple(field.name for field in WorkerRecoveryCase._meta.fields)
    inlines = (WorkerRecoveryItemInline,)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(WorkerRecoveryOffset)
class WorkerRecoveryOffsetAdmin(ModelAdmin):
    list_display = ("id", "recovery_item", "earning", "amount", "journal", "created_at")
    list_filter = ("created_at",)
    search_fields = ("recovery_item__recovery_case__refund_review__refund__id", "earning__booking__id")
    readonly_fields = tuple(field.name for field in WorkerRecoveryOffset._meta.fields)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(WorkerRecoveryRemittance)
class WorkerRecoveryRemittanceAdmin(ModelAdmin):
    list_display = ("id", "recovery_item", "amount", "reference", "received_at", "recorded_by", "journal")
    list_filter = ("received_at",)
    search_fields = ("reference", "recovery_item__recovery_case__refund_review__refund__id")
    readonly_fields = tuple(field.name for field in WorkerRecoveryRemittance._meta.fields)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
