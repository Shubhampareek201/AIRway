import uuid

from django.conf import settings
from django.db import models
from simple_history.models import HistoricalRecords

from apps.bookings.models import AppointmentGroup, Booking, Order
from apps.core.models import TimeStampedModel


class Payment(TimeStampedModel):
    class Method(models.TextChoices):
        COD = "cod", "Cash on Delivery"
        RAZORPAY = "razorpay", "Razorpay"
        WALLET = "wallet", "AIRway Wallet"

    class Stage(models.TextChoices):
        LEGACY = "legacy", "Legacy full payment"
        ADVANCE = "advance", "30% advance"
        BALANCE = "balance", "70% balance"
        EXTRA_WORK = "extra_work", "Approved extra work"

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        PAID = "paid", "Paid"
        FAILED = "failed", "Failed"
        REFUNDED = "refunded", "Refunded"

    booking = models.OneToOneField(
        Booking,
        on_delete=models.PROTECT,
        related_name="payment",
        null=True,
        blank=True,
    )
    order = models.ForeignKey(
        Order,
        on_delete=models.PROTECT,
        related_name="payments",
        null=True,
        blank=True,
    )
    appointment_group = models.ForeignKey(
        AppointmentGroup,
        on_delete=models.PROTECT,
        related_name="payments",
        null=True,
        blank=True,
        help_text="Set for a balance payment belonging to one completed appointment group.",
    )
    extra_work = models.OneToOneField(
        "bookings.BookingExtraWork",
        on_delete=models.PROTECT,
        related_name="payment",
        null=True,
        blank=True,
        help_text="Set only for a separately paid approved extra-work proposal.",
    )
    customer = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        related_name="payments",
    )
    stage = models.CharField(max_length=20, choices=Stage.choices, default=Stage.LEGACY, db_index=True)
    amount = models.DecimalField(max_digits=10, decimal_places=2)
    wallet_amount = models.DecimalField(
        max_digits=10,
        decimal_places=2,
        default=0,
        help_text="Amount reserved from the customer wallet for this order payment.",
    )
    gateway_fee_amount = models.DecimalField(
        max_digits=12, decimal_places=2, null=True, blank=True,
        help_text="Actual Razorpay processing fee, excluding GST; null until confirmed by Razorpay.",
    )
    gateway_fee_tax_amount = models.DecimalField(
        max_digits=12, decimal_places=2, null=True, blank=True,
        help_text="GST charged by Razorpay on its processing fee; null until confirmed by Razorpay.",
    )
    gateway_fee_recorded_at = models.DateTimeField(null=True, blank=True)
    method = models.CharField(max_length=20, choices=Method.choices, default=Method.COD)
    status = models.CharField(max_length=20, choices=Status.choices, default=Status.PENDING, db_index=True)

    razorpay_order_id = models.CharField(max_length=100, blank=True)
    razorpay_payment_id = models.CharField(max_length=100, blank=True)
    razorpay_signature = models.CharField(max_length=255, blank=True)

    paid_at = models.DateTimeField(null=True, blank=True)
    failed_at = models.DateTimeField(null=True, blank=True)
    raw_response = models.JSONField(default=dict, blank=True)

    history = HistoricalRecords()

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.UniqueConstraint(
                fields=["order", "stage"],
                condition=(
                    models.Q(order__isnull=False)
                    & models.Q(appointment_group__isnull=True)
                    & ~models.Q(stage="extra_work")
                ),
                name="unique_order_payment_stage",
            ),
            models.UniqueConstraint(
                fields=["appointment_group", "stage"],
                condition=models.Q(appointment_group__isnull=False, stage="balance"),
                name="unique_appointment_group_payment_stage",
            ),
            models.CheckConstraint(
                condition=(
                    models.Q(appointment_group__isnull=True)
                    | models.Q(order__isnull=False)
                ),
                name="group_payment_requires_parent_order",
            ),
            models.UniqueConstraint(
                fields=["razorpay_order_id"],
                condition=~models.Q(razorpay_order_id=""),
                name="unique_razorpay_order_id",
            ),
            models.CheckConstraint(
                condition=(
                    (models.Q(booking__isnull=False) & models.Q(order__isnull=True))
                    | (models.Q(booking__isnull=True) & models.Q(order__isnull=False))
                ),
                name="payment_exactly_one_booking_or_order",
            ),
        ]

    def __str__(self):
        target = f"Order #{self.order_id}" if self.order_id else f"Booking #{self.booking_id}"
        return f"Payment #{self.pk} - {target} - ₹{self.amount} ({self.status})"


class PaymentRefund(TimeStampedModel):
    """Per-service refund ledger for order payments and legacy booking payments."""

    class Status(models.TextChoices):
        PROCESSING = "processing", "Processing"
        PENDING = "pending", "Pending"
        PROCESSED = "processed", "Processed"
        FAILED = "failed", "Failed"

    class ComponentStatus(models.TextChoices):
        NOT_APPLICABLE = "not_applicable", "Not applicable"
        PENDING = "pending", "Pending"
        CREDITED = "credited", "Credited to wallet"
        SUBMITTED = "submitted", "Submitted to gateway"
        PROCESSED = "processed", "Processed by gateway"
        FAILED = "failed", "Failed"
        UNCERTAIN = "uncertain", "Outcome uncertain"

    class Reason(models.TextChoices):
        CUSTOMER_CANCELLATION = "customer_cancellation", "Customer cancellation"
        PLATFORM_UNFULFILLED = "platform_unfulfilled", "AIRway unable to fulfil"
        RECURRING_PLAN_CANCELLATION = "recurring_plan_cancellation", "Unused recurring plan visits"
        ADMIN_ADJUSTMENT = "admin_adjustment", "Admin partial refund"
        DISPUTE_RESOLUTION = "dispute_resolution", "Dispute resolution"

    payment = models.ForeignKey(
        Payment, on_delete=models.PROTECT, related_name="refunds"
    )
    idempotency_key = models.CharField(
        max_length=100, unique=True, default=uuid.uuid4, editable=False
    )
    requested_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="issued_payment_refunds",
    )
    admin_note = models.TextField(blank=True)
    booking = models.ForeignKey(
        Booking, on_delete=models.PROTECT, related_name="payment_refunds"
    )
    dispute = models.ForeignKey(
        "bookings.BookingDispute",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="payment_refunds",
    )
    extra_work = models.ForeignKey(
        "bookings.BookingExtraWork",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="payment_refunds",
    )
    order_item = models.ForeignKey(
        "bookings.OrderItem",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="payment_refunds",
    )
    amount = models.DecimalField(max_digits=10, decimal_places=2)
    wallet_amount = models.DecimalField(max_digits=10, decimal_places=2, default=0)
    gateway_amount = models.DecimalField(max_digits=10, decimal_places=2, default=0)
    reason = models.CharField(max_length=32, choices=Reason.choices)
    status = models.CharField(
        max_length=12, choices=Status.choices, default=Status.PROCESSING, db_index=True
    )
    wallet_component_status = models.CharField(
        max_length=16,
        choices=ComponentStatus.choices,
        default=ComponentStatus.NOT_APPLICABLE,
        db_index=True,
    )
    gateway_component_status = models.CharField(
        max_length=16,
        choices=ComponentStatus.choices,
        default=ComponentStatus.NOT_APPLICABLE,
        db_index=True,
    )
    wallet_credited_at = models.DateTimeField(null=True, blank=True)
    gateway_submitted_at = models.DateTimeField(null=True, blank=True, editable=False)
    gateway_processed_at = models.DateTimeField(null=True, blank=True)
    customer_received_at = models.DateTimeField(null=True, blank=True, editable=False)
    gateway_refund_id = models.CharField(max_length=100, blank=True, db_index=True)
    failure_reason = models.CharField(max_length=500, blank=True)
    processed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]
        permissions = [
            ("issue_partial_paymentrefund", "Can issue partial payment refunds"),
        ]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(amount__gt=0),
                name="payment_refund_amount_positive",
            ),
            models.CheckConstraint(
                condition=(
                    models.Q(wallet_amount__gte=0)
                    & models.Q(gateway_amount__gte=0)
                ),
                name="payment_refund_components_nonnegative",
            ),
        ]

    def __str__(self):
        return f"Refund #{self.pk} - Booking #{self.booking_id} - ₹{self.amount} ({self.status})"

class RefundFinanceReview(TimeStampedModel):
    """Audited queue record for refunds blocked by settled worker/COD money."""

    class Status(models.TextChoices):
        OPEN = "open", "Open"
        IN_REVIEW = "in_review", "In review"
        RESOLVED = "resolved", "Resolved"

    refund = models.OneToOneField(
        PaymentRefund,
        on_delete=models.PROTECT,
        related_name="finance_review",
    )
    status = models.CharField(
        max_length=16,
        choices=Status.choices,
        default=Status.OPEN,
        db_index=True,
    )
    reason = models.CharField(max_length=500)
    context_snapshot = models.JSONField(default=dict, blank=True)
    resolution_journal = models.ForeignKey(
        "finance.FinanceJournal",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="refund_finance_reviews",
    )
    reviewed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="reviewed_refund_finance_cases",
    )
    review_note = models.TextField(blank=True)
    resolved_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["status", "-created_at"]
        constraints = [
            models.CheckConstraint(
                condition=(
                    models.Q(("status", "resolved"), ("resolution_journal__isnull", False), ("resolved_at__isnull", False))
                    | models.Q(("status__in", ("open", "in_review")), ("resolution_journal__isnull", True), ("resolved_at__isnull", True))
                ),
                name="refund_finance_review_resolution_consistent",
            ),
        ]

    def __str__(self):
        return f"Finance review for refund #{self.refund_id} ({self.status})"


class PaymentWebhookEvent(TimeStampedModel):
    """Durable, signature-verified Razorpay webhook inbox with replay protection."""

    class Status(models.TextChoices):
        RECEIVED = "received", "Received"
        PROCESSING = "processing", "Processing"
        PROCESSED = "processed", "Processed"
        FAILED = "failed", "Failed"
        IGNORED = "ignored", "Ignored"

    event_id = models.CharField(max_length=128, unique=True)
    event_type = models.CharField(max_length=64, db_index=True)
    gateway_payment_id = models.CharField(max_length=100, blank=True, db_index=True)
    gateway_order_id = models.CharField(max_length=100, blank=True, db_index=True)
    gateway_refund_id = models.CharField(max_length=100, blank=True, db_index=True)
    payload = models.JSONField(default=dict, blank=True)
    signature_verified = models.BooleanField(default=False)
    status = models.CharField(
        max_length=16, choices=Status.choices, default=Status.RECEIVED, db_index=True
    )
    attempt_count = models.PositiveIntegerField(default=0)
    last_attempt_at = models.DateTimeField(null=True, blank=True)
    processed_at = models.DateTimeField(null=True, blank=True)
    last_error = models.TextField(blank=True)

    class Meta:
        ordering = ["-created_at", "-pk"]
        indexes = [
            models.Index(fields=["status", "last_attempt_at"], name="payment_webhook_recovery_idx"),
        ]

    def __str__(self):
        return f"Razorpay webhook {self.event_id} ({self.event_type}) - {self.status}"
