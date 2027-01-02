import uuid

from django import forms
from django.contrib import admin, messages
from django.http import HttpResponseRedirect
from django.core.exceptions import PermissionDenied, ValidationError
from django.utils import timezone
from unfold.admin import ModelAdmin

from apps.bookings.models import BookingExtraWork, BookingDispute
from .models import Payment, PaymentRefund, PaymentWebhookEvent, RefundFinanceReview
from .refunds import (
    _existing_refund_components,
    _line_stage_amount,
    issue_admin_partial_refund,
)


class GatewayCheckFilter(admin.SimpleListFilter):
    title = "Gateway check"
    parameter_name = "gateway_check"

    def lookups(self, request, model_admin):
        return [("review", "Needs review"), ("waiting", "Awaiting confirmation")]

    def queryset(self, request, queryset):
        from .recovery import gateway_queue
        return gateway_queue(queryset, self.value())


@admin.register(Payment)
class PaymentAdmin(ModelAdmin):
    list_display = (
        "id", "order", "appointment_group", "extra_work", "customer",
        "stage", "amount", "gateway_fee_amount", "gateway_fee_tax_amount",
        "gateway_fee_recorded_at", "status", "gateway_check", "created_at",
    )

    @admin.display(description="Gateway check")
    def gateway_check(self, obj):
        from .recovery import check_state
        return check_state(obj)

    @admin.display(description="Gateway creation receipt")
    def creation_receipt(self, obj):
        from .provider_orders import KEY
        return (obj.raw_response or {}).get(KEY, {}).get("receipt", "")

    list_filter = (GatewayCheckFilter, "stage", "status", "created_at")
    search_fields = ("id", "order__id", "appointment_group__id", "extra_work__id", "customer__phone")
    exclude = ("raw_response", "razorpay_signature")
    readonly_fields = tuple(field.name for field in Payment._meta.fields
                            if field.name not in ("raw_response", "razorpay_signature")) + ("gateway_check", "creation_receipt")

    def has_view_permission(self, request, obj=None):
        return request.user.is_staff and super().has_view_permission(request, obj)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


class PaymentRefundAdminForm(forms.ModelForm):
    idempotency_key = forms.UUIDField(
        initial=uuid.uuid4,
        widget=forms.HiddenInput,
    )

    class Meta:
        model = PaymentRefund
        fields = ("payment", "booking", "extra_work", "dispute", "amount", "reason", "admin_note")
        widgets = {
            "admin_note": forms.Textarea(attrs={"rows": 3}),
        }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.fields["payment"].queryset = Payment.objects.filter(
            status=Payment.Status.PAID
        ).select_related("customer")
        self.fields["extra_work"].queryset = BookingExtraWork.objects.filter(
            status=BookingExtraWork.Status.APPROVED,
            payment_status="paid",
        ).select_related("booking")
        self.fields["extra_work"].required = False
        self.fields["extra_work"].help_text = (
            "Choose a specific extra-work proposal to refund only that approved add-on."
        )
        self.fields["dispute"].queryset = BookingDispute.objects.filter(
            status=BookingDispute.Status.RESOLVED,
            requested_outcome=BookingDispute.RequestedOutcome.REFUND_REVIEW,
            resolved_by__isnull=False,
            resolved_at__isnull=False,
        ).select_related("booking")
        self.fields["dispute"].required = False
        self.fields["dispute"].help_text = (
            "Required for a dispute-resolution refund; the case must already be resolved by AIRway support."
        )
        self.fields["reason"].choices = [
            (PaymentRefund.Reason.ADMIN_ADJUSTMENT, "Admin partial refund"),
            (PaymentRefund.Reason.DISPUTE_RESOLUTION, "Dispute resolution"),
        ]
        self.fields["amount"] = forms.DecimalField(
            max_digits=10,
            decimal_places=2,
            min_value=0.01,
            help_text="Must not exceed the remaining captured amount for this service.",
        )
        self.fields["admin_note"].required = True
        self.fields["admin_note"].help_text = (
            "Required audit explanation. This is retained with the refund record."
        )

    def clean(self):
        cleaned = super().clean()
        payment = cleaned.get("payment")
        booking = cleaned.get("booking")
        extra_work = cleaned.get("extra_work")
        dispute = cleaned.get("dispute")
        reason = cleaned.get("reason")
        amount = cleaned.get("amount")
        key = cleaned.get("idempotency_key")
        if not (payment and booking and amount and key):
            return cleaned
        if reason == PaymentRefund.Reason.DISPUTE_RESOLUTION:
            if dispute is None:
                self.add_error("dispute", "Select the resolved dispute this refund settles.")
            elif dispute.booking_id != booking.pk:
                self.add_error("dispute", "The selected dispute does not belong to this booking.")
        elif dispute is not None:
            self.add_error("dispute", "A dispute can only be linked to a dispute-resolution refund.")
        if payment.extra_work_id:
            if extra_work is not None and extra_work.pk != payment.extra_work_id:
                self.add_error("extra_work", "Select the extra-work proposal linked to this payment.")
                return cleaned
            extra_work = payment.extra_work
            cleaned["extra_work"] = extra_work
        if extra_work is not None and extra_work.booking_id != booking.pk:
            self.add_error("extra_work", "The extra-work proposal does not belong to this booking.")
            return cleaned
        existing = PaymentRefund.objects.filter(idempotency_key=str(key)).first()
        if existing:
            if (
                existing.payment_id != payment.pk
                or existing.booking_id != booking.pk
                or existing.extra_work_id != (extra_work.pk if extra_work else None)
                or existing.dispute_id != (dispute.pk if dispute else None)
                or existing.amount != amount
            ):
                self.add_error("idempotency_key", "This request key has already been used.")
            return cleaned
        if payment.status != Payment.Status.PAID:
            self.add_error("payment", "Only captured payments can be refunded.")
            return cleaned
        if extra_work is not None and PaymentRefund.objects.filter(
            payment=payment,
            booking=booking,
            extra_work__isnull=True,
        ).exists():
            self.add_error("extra_work", "A booking-level refund already exists, so this proposal cannot be isolated safely.")
            return cleaned
        line_total, wallet_captured, gateway_captured, _ = _line_stage_amount(
            payment, booking, extra_work=extra_work
        )
        if line_total <= 0:
            self.add_error("booking", "This payment has no captured allocation for this service.")
            return cleaned
        _, refunded_wallet, refunded_gateway = _existing_refund_components(
            payment, booking, extra_work=extra_work
        )
        remaining = wallet_captured + gateway_captured - refunded_wallet - refunded_gateway
        if remaining < 0:
            self.add_error("amount", "Existing refunds exceed the captured allocation; reconciliation is required.")
        elif amount > remaining:
            self.add_error("amount", f"Maximum remaining refundable amount is ₹{remaining:.2f}.")
        return cleaned

    def save(self, commit=True):
        instance = super().save(commit=False)
        instance.idempotency_key = str(self.cleaned_data["idempotency_key"])
        if commit:
            instance.save()
        return instance


@admin.register(PaymentRefund)
class PaymentRefundAdmin(ModelAdmin):
    form = PaymentRefundAdminForm
    list_display = (
        "id", "booking", "dispute", "extra_work", "payment", "amount", "wallet_amount",
        "gateway_amount", "reason", "status", "wallet_component_status", "gateway_component_status", "requested_by",
        "gateway_refund_id", "failure_summary", "created_at",
    )
    list_filter = ("status", "reason", "created_at")
    search_fields = (
        "id", "booking__id", "dispute__id", "extra_work__id", "payment__id", "gateway_refund_id",
        "booking__customer__phone", "failure_reason",
    )
    readonly_fields = (
        "payment", "booking", "dispute", "extra_work", "order_item", "amount", "wallet_amount",
        "gateway_amount", "reason", "status", "wallet_component_status",
        "gateway_component_status", "wallet_credited_at", "gateway_processed_at",
        "gateway_refund_id", "failure_reason", "processed_at", "requested_by", "admin_note",
        "idempotency_key", "created_at", "updated_at",
    )

    def get_fields(self, request, obj=None):
        if obj is None:
            return ("payment", "booking", "dispute", "extra_work", "amount", "reason", "admin_note", "idempotency_key")
        return self.readonly_fields

    def get_readonly_fields(self, request, obj=None):
        return () if obj is None else self.readonly_fields

    @admin.display(description="Gateway / reconciliation note")
    def failure_summary(self, obj):
        return obj.failure_reason[:100] if obj.failure_reason else "—"

    def has_view_permission(self, request, obj=None):
        return request.user.is_staff and (
            super().has_view_permission(request, obj) or self.has_add_permission(request)
        )

    def has_add_permission(self, request):
        return request.user.is_superuser or request.user.has_perm(
            "payments.issue_partial_paymentrefund"
        )

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False

    def changeform_view(self, request, object_id=None, form_url="", extra_context=None):
        try:
            return super().changeform_view(request, object_id, form_url, extra_context)
        except ValidationError as exc:
            messages.error(request, "; ".join(exc.messages))
            return HttpResponseRedirect(request.path)

    def get_changeform_initial_data(self, request):
        initial = super().get_changeform_initial_data(request)
        dispute_id = request.GET.get("dispute")
        if dispute_id:
            dispute = BookingDispute.objects.filter(
                pk=dispute_id,
                status=BookingDispute.Status.RESOLVED,
                requested_outcome=BookingDispute.RequestedOutcome.REFUND_REVIEW,
                resolved_by__isnull=False,
                resolved_at__isnull=False,
            ).first()
            if dispute:
                initial.update({
                    "dispute": dispute.pk,
                    "booking": dispute.booking_id,
                    "reason": PaymentRefund.Reason.DISPUTE_RESOLUTION,
                })
        return initial

    def save_model(self, request, obj, form, change):
        if change:
            raise PermissionDenied("Refund records are immutable.")
        try:
            refund = issue_admin_partial_refund(
                payment=obj.payment,
                booking=obj.booking,
                amount=obj.amount,
                requested_by=request.user,
                admin_note=obj.admin_note,
                idempotency_key=obj.idempotency_key,
                reason=obj.reason,
                extra_work=obj.extra_work,
                dispute=obj.dispute,
            )
        except ValueError as exc:
            raise ValidationError(str(exc))
        obj.pk = refund.pk
        obj.status = refund.status
        obj.wallet_amount = refund.wallet_amount
        obj.gateway_amount = refund.gateway_amount
        obj.gateway_refund_id = refund.gateway_refund_id
        obj.failure_reason = refund.failure_reason
        obj.processed_at = refund.processed_at
        obj.requested_by = refund.requested_by
        messages.add_message(
            request,
            messages.SUCCESS if refund.status == PaymentRefund.Status.PROCESSED else messages.WARNING,
            f"Refund #{refund.pk} recorded: ₹{refund.amount} ({refund.get_status_display()}).",
        )



class RefundFinanceReviewAdminForm(forms.ModelForm):
    class Meta:
        model = RefundFinanceReview
        fields = ("status", "resolution_journal", "review_note")
        widgets = {"review_note": forms.Textarea(attrs={"rows": 4})}

    def clean(self):
        cleaned = super().clean()
        status_value = cleaned.get("status")
        journal = cleaned.get("resolution_journal")
        note = (cleaned.get("review_note") or "").strip()
        if self.instance.pk and self.instance.status == RefundFinanceReview.Status.RESOLVED:
            raise forms.ValidationError("A resolved finance review is final and cannot be reopened or edited.")
        if status_value == RefundFinanceReview.Status.OPEN:
            if journal:
                self.add_error("resolution_journal", "An open review cannot have a resolution journal.")
        elif status_value == RefundFinanceReview.Status.IN_REVIEW:
            if journal:
                self.add_error("resolution_journal", "A review cannot be marked in review with a resolution journal.")
            if not note:
                self.add_error("review_note", "Record the finance review findings before starting review.")
        elif status_value == RefundFinanceReview.Status.RESOLVED:
            # A journal header alone is not proof that worker exposure has been
            # recovered. Resolution must be performed by the dedicated,
            # idempotent recovery service after it verifies the worker recovery
            # records, earning holds, COD offsets/remittances and withdrawal
            # reservations. Keep this admin form review-only until that service
            # is wired end-to-end; never allow a manually selected journal to
            # release a customer refund.
            self.add_error(
                "status",
                "This case can only be resolved through the verified worker-recovery workflow. "
                "Manual journal selection is not sufficient.",
            )
        return cleaned


@admin.register(RefundFinanceReview)
class RefundFinanceReviewAdmin(ModelAdmin):
    form = RefundFinanceReviewAdminForm
    list_display = (
        "id", "refund", "status", "reason", "reviewed_by",
        "resolution_journal", "created_at", "resolved_at",
    )
    list_filter = ("status", "created_at")
    search_fields = (
        "refund__id", "refund__booking__id", "refund__payment__id",
        "reason", "review_note",
    )
    fields = (
        "refund", "reason", "context_snapshot", "status",
        "resolution_journal", "reviewed_by", "review_note",
        "created_at", "resolved_at",
    )
    readonly_fields = (
        "refund", "reason", "context_snapshot", "reviewed_by",
        "created_at", "resolved_at",
    )
    autocomplete_fields = ("resolution_journal",)

    def has_view_permission(self, request, obj=None):
        return request.user.is_superuser or request.user.has_perm("payments.view_refundfinancereview")

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return request.user.is_superuser or request.user.has_perm("payments.change_refundfinancereview")

    def has_delete_permission(self, request, obj=None):
        return False

    def get_queryset(self, request):
        return super().get_queryset(request).select_related(
            "refund", "refund__payment", "refund__booking",
            "reviewed_by", "resolution_journal",
        )

    def formfield_for_foreignkey(self, db_field, request, **kwargs):
        if db_field.name == "resolution_journal":
            from apps.finance.models import FinanceJournal
            kwargs["queryset"] = FinanceJournal.objects.filter(
                status=FinanceJournal.Status.POSTED,
                source_type="refund_worker_adjustment",
            ).order_by("-posted_at")
        return super().formfield_for_foreignkey(db_field, request, **kwargs)

    def save_model(self, request, obj, form, change):
        if not change:
            raise PermissionDenied("Finance review records are created by the refund safety workflow.")
        if obj.status == RefundFinanceReview.Status.RESOLVED:
            obj.resolved_at = timezone.now()
        else:
            obj.resolved_at = None
            obj.resolution_journal = None
        obj.reviewed_by = request.user
        super().save_model(request, obj, form, change)



@admin.register(PaymentWebhookEvent)
class PaymentWebhookEventAdmin(ModelAdmin):
    list_display = (
        "event_id", "event_type", "status", "attempt_count",
        "signature_verified", "created_at", "processed_at",
    )
    list_filter = ("status", "event_type", "signature_verified", "created_at")
    search_fields = (
        "event_id", "event_type", "gateway_payment_id",
        "gateway_order_id", "gateway_refund_id", "last_error",
    )
    readonly_fields = tuple(field.name for field in PaymentWebhookEvent._meta.fields)

    def has_view_permission(self, request, obj=None):
        return request.user.is_staff and (
            request.user.is_superuser
            or request.user.has_perm("payments.view_paymentwebhookevent")
        )

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
