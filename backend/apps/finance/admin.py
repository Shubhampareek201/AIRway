from django.contrib import admin
from unfold.admin import ModelAdmin

from .models import (
    CODCashAllocation,
    CODCashAllocationItem,
    CODCashRemittanceOffset,
    FinanceAccount,
    FinanceJournal,
    FinanceJournalEntry,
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
        "airway_remittance_due", "additional_worker_payout_due", "status",
        "cash_received_at",
    )
    list_filter = ("status", "cash_received_at")
    search_fields = ("payment__id", "worker__user__phone")
    readonly_fields = tuple(field.name for field in CODCashAllocation._meta.fields)
    inlines = (CODCashAllocationItemInline, CODCashRemittanceOffsetInline)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
