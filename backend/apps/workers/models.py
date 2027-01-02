from django.db import models

# Create your models here.
import uuid

from django.conf import settings
from django.core.exceptions import ValidationError
from django.db import models
from django.db.models import F, Q
from django.utils import timezone

from apps.core.models import TimeStampedModel, Zone
from apps.catalog.models import Service


class WorkerProfile(TimeStampedModel):

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"
        SUSPENDED = "suspended", "Suspended"

    class Gender(models.TextChoices):
        MALE = "male", "Male"
        FEMALE = "female", "Female"
        OTHER = "other", "Other"

    user = models.OneToOneField(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="worker_profile",
    )

    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.PENDING,
        db_index=True,
    )

    gender = models.CharField(
        max_length=10,
        choices=Gender.choices,
        blank=True,
    )

    experience_years = models.PositiveIntegerField(default=0)
    bio = models.TextField(blank=True)
    qualification = models.CharField(max_length=255, blank=True)
    equipment_details = models.TextField(blank=True)
    residential_address = models.TextField(blank=True)
    latitude = models.DecimalField(max_digits=9, decimal_places=6, null=True, blank=True)
    longitude = models.DecimalField(max_digits=9, decimal_places=6, null=True, blank=True)
    landmark = models.CharField(max_length=255, blank=True)

    upi_id = models.CharField(max_length=100, blank=True)
    withdrawal_locked = models.BooleanField(
        default=False,
        help_text="When enabled, the worker cannot submit another job-earnings withdrawal request until an admin unlocks it.",
    )
    commission_rate = models.DecimalField(
        max_digits=5,
        decimal_places=2,
        null=True,
        blank=True,
        help_text="Finance-configured worker commission percentage. Leave blank until agreed.",
    )

    is_online = models.BooleanField(default=False)

    rating_avg = models.DecimalField(
        max_digits=3,
        decimal_places=2,
        default=0,
    )
    rating_count = models.PositiveIntegerField(default=0)

    acceptance_rate = models.DecimalField(
        max_digits=5,
        decimal_places=2,
        default=0,
    )

    cancellation_count = models.PositiveIntegerField(default=0)

    rejection_reason = models.TextField(blank=True)

    approved_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="approved_workers",
    )

    approved_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.CheckConstraint(
                condition=Q(rating_avg__gte=0) & Q(rating_avg__lte=5),
                name="worker_rating_range",
            ),
            models.CheckConstraint(
                condition=Q(acceptance_rate__gte=0)
                & Q(acceptance_rate__lte=100),
                name="worker_acceptance_range",
            ),
            models.CheckConstraint(
                condition=Q(commission_rate__isnull=True)
                | (Q(commission_rate__gte=0) & Q(commission_rate__lte=100)),
                name="worker_commission_rate_range",
            ),
        ]

    @property
    def registered_area(self):
        from apps.core.coverage import resolve_active_zone
        return resolve_active_zone(latitude=self.latitude, longitude=self.longitude)

    @property
    def registered_base_label(self):
        from apps.core.coverage import valid_pin
        if not valid_pin(self.latitude, self.longitude):
            return "Missing map pin"
        area = self.registered_area
        return f"{area.name if area else 'Registered pin'} · {self.latitude}, {self.longitude} · 40 km"

    def __str__(self):
        return f"{self.user.phone} - {self.status}"

    def save(self, *args, **kwargs):
        if self.status != self.Status.APPROVED:
            self.is_online = False
        super().save(*args, **kwargs)


class WorkerDocument(TimeStampedModel):

    class DocumentType(models.TextChoices):
        AADHAAR = "aadhaar", "Legacy Aadhaar"
        AADHAAR_FRONT = "aadhaar_front", "Aadhaar front"
        AADHAAR_BACK = "aadhaar_back", "Aadhaar back"
        ID = "id", "Other ID"
        PHOTO = "photo", "Photograph"
        ADDRESS_PROOF = "address_proof", "Address proof"
        QUALIFICATION = "qualification", "Qualification certificate"
        OTHER = "other", "Other"

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        VERIFIED = "verified", "Verified"
        REJECTED = "rejected", "Rejected"

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="documents",
    )

    doc_type = models.CharField(
        max_length=20,
        choices=DocumentType.choices,
    )

    file = models.FileField(upload_to="worker_documents/")

    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.PENDING,
    )

    verified_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="verified_worker_documents",
    )

    def __str__(self):
        return f"{self.worker.user.phone} - {self.doc_type}"


class WorkerService(TimeStampedModel):

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="worker_services",
    )

    service = models.ForeignKey(
        Service,
        on_delete=models.PROTECT,
        related_name="assigned_workers",
    )
    capabilities = models.JSONField(default=list, blank=True, help_text="Task names this worker claims to be trained to perform.")
    capabilities_verified = models.BooleanField(default=False, help_text="Set only after admin review.")
    experience_years = models.PositiveIntegerField(default=0, help_text="Worker-reported experience for this service.")

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["worker", "service"],
                name="unique_worker_service",
            )
        ]

    def __str__(self):
        return f"{self.worker.user.phone} - {self.service}"


class WorkerZone(TimeStampedModel):

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="worker_zones",
    )

    zone = models.ForeignKey(
        Zone,
        on_delete=models.PROTECT,
        related_name="assigned_workers",
    )

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["worker", "zone"],
                name="unique_worker_zone",
            )
        ]

    def __str__(self):
        return f"{self.worker.user.phone} - {self.zone}"


class WorkerZoneChangeRequest(TimeStampedModel):
    class Action(models.TextChoices):
        ADD = "add", "Add zone"
        REMOVE = "remove", "Remove zone"

    class Status(models.TextChoices):
        PENDING = "pending", "Pending review"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"

    worker = models.ForeignKey(WorkerProfile, on_delete=models.CASCADE, related_name="zone_change_requests")
    zone = models.ForeignKey(Zone, on_delete=models.PROTECT, related_name="worker_change_requests")
    action = models.CharField(max_length=8, choices=Action.choices)
    status = models.CharField(max_length=10, choices=Status.choices, default=Status.PENDING, db_index=True)
    worker_note = models.TextField(blank=True)
    admin_note = models.TextField(blank=True)
    requested_at = models.DateTimeField(default=timezone.now)
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, blank=True, related_name="reviewed_worker_zone_requests")
    reviewed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-requested_at", "-id"]
        constraints = [
            models.UniqueConstraint(fields=("worker", "zone"), condition=Q(status="pending"), name="unique_pending_worker_zone_change"),
        ]

    def __str__(self):
        return f"{self.worker.user.phone} - {self.action} {self.zone} ({self.status})"


class WorkerSchedule(TimeStampedModel):

    class Weekday(models.IntegerChoices):
        MONDAY = 0, "Monday"
        TUESDAY = 1, "Tuesday"
        WEDNESDAY = 2, "Wednesday"
        THURSDAY = 3, "Thursday"
        FRIDAY = 4, "Friday"
        SATURDAY = 5, "Saturday"
        SUNDAY = 6, "Sunday"

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="schedules",
    )

    weekday = models.IntegerField(choices=Weekday.choices)

    start_time = models.TimeField()
    end_time = models.TimeField()

    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["weekday", "start_time"]
        constraints = [
            models.CheckConstraint(
                condition=Q(end_time__gt=F("start_time")),
                name="worker_schedule_valid_hours",
            ),
            models.UniqueConstraint(
                fields=["worker", "weekday", "start_time"],
                name="unique_worker_schedule_start",
            ),
        ]

    def clean(self):
        super().clean()
        if (
            self.start_time is not None
            and self.end_time is not None
            and self.start_time >= self.end_time
        ):
            raise ValidationError({
                "end_time": "End time must be after start time."
            })

    def __str__(self):
        return f"{self.worker.user.phone} - {self.get_weekday_display()}"


class WorkerLeave(TimeStampedModel):

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="leaves",
    )

    start_at = models.DateTimeField()
    end_at = models.DateTimeField()
    reason = models.TextField(blank=True)

    class Status(models.TextChoices):
        PENDING = "pending", "Pending review"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"
        CANCELLED = "cancelled", "Cancelled"
        EXPIRED = "expired", "Expired"

    # Existing admin-created leave rows remain effective after migration.
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.APPROVED, db_index=True)
    reviewed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, blank=True,
        related_name="reviewed_worker_leaves",
    )
    reviewed_at = models.DateTimeField(null=True, blank=True)
    admin_note = models.TextField(blank=True)

    class Meta:
        ordering = ["-start_at"]
        constraints = [
            models.CheckConstraint(
                condition=Q(end_at__gt=F("start_at")),
                name="worker_leave_valid_period",
            )
        ]

    def clean(self):
        super().clean()
        if (
            self.start_at is not None
            and self.end_at is not None
            and self.start_at >= self.end_at
        ):
            raise ValidationError({
                "end_at": "End date must be after start date."
            })

    def __str__(self):
        return f"{self.worker.user.phone} - Leave ({self.status})"


class WorkerLeaveHistory(TimeStampedModel):
    leave = models.ForeignKey(WorkerLeave, on_delete=models.PROTECT, related_name="history")
    from_status = models.CharField(max_length=12, blank=True)
    to_status = models.CharField(max_length=12, choices=WorkerLeave.Status.choices)
    changed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, blank=True)
    note = models.TextField(blank=True)

    class Meta:
        ordering = ["created_at", "id"]

    def __str__(self):
        return f"Leave #{self.leave_id}: {self.to_status}"


class WorkerPayoutBank(models.Model):
    """Confirmed beneficiary. Keep only the provider reference and display fields."""
    worker = models.OneToOneField(WorkerProfile, related_name="payout_bank", on_delete=models.CASCADE)
    version = models.UUIDField(default=uuid.uuid4, editable=False)
    provider = models.CharField(max_length=24)
    reference = models.CharField(max_length=100)
    holder_name = models.CharField(max_length=100)
    bank_name = models.CharField(max_length=80)
    ifsc = models.CharField(max_length=11)
    last4 = models.CharField(max_length=4)
    confirmed_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["reference"], condition=models.Q(provider="razorpayx"),
                                    name="unique_live_bank_beneficiary"),
        ]

    def __str__(self):
        return f"{self.provider.upper()} · {self.bank_name} ••{self.last4} · {self.holder_name}"


class WorkerWithdrawalRequest(TimeStampedModel):
    """A worker-initiated request reserving a selected amount of available earnings."""

    class Status(models.TextChoices):
        PENDING = "pending", "Awaiting manual payment"
        PAID = "paid", "Paid"
        REJECTED = "rejected", "Rejected"

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.PROTECT,
        related_name="withdrawal_requests",
    )
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    payout_destination = models.CharField(
        max_length=255,
        blank=True,
        help_text="Destination at request time. Legacy requests may show a UPI ID.",
    )
    status = models.CharField(
        max_length=12,
        choices=Status.choices,
        default=Status.PENDING,
        db_index=True,
    )
    payout_reference = models.CharField(max_length=120, blank=True)
    admin_note = models.TextField(blank=True)
    requested_at = models.DateTimeField(default=timezone.now, db_index=True)
    reviewed_at = models.DateTimeField(null=True, blank=True)
    reviewed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="reviewed_worker_withdrawals",
    )
    paid_at = models.DateTimeField(null=True, blank=True)
    paid_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="paid_worker_withdrawals",
    )

    class Meta:
        ordering = ["-requested_at", "-pk"]
        constraints = [
            models.CheckConstraint(
                condition=Q(amount__gt=0),
                name="worker_withdrawal_amount_positive",
            ),
            models.UniqueConstraint(
                fields=("worker",),
                condition=Q(status="pending"),
                name="one_pending_worker_withdrawal",
            ),
        ]

    def __str__(self):
        return f"Worker #{self.worker_id} · Withdrawal #{self.pk} · ₹{self.amount} · {self.status}"


class WorkerEarning(TimeStampedModel):
    """Per-booking earning calculation and payout state."""

    class Status(models.TextChoices):
        PENDING = "pending", "Pending settlement"
        CANCELLED = "cancelled", "Cancelled without payout"
        ON_HOLD = "on_hold", "On hold"
        AVAILABLE = "available", "Available for payout"
        RESERVED = "reserved", "Reserved for withdrawal"
        PAID = "paid", "Paid"
        RECOVERED = "recovered", "Settled through recovery offset"

    worker = models.ForeignKey(WorkerProfile, on_delete=models.PROTECT, related_name="earnings")
    booking = models.ForeignKey("bookings.Booking", on_delete=models.PROTECT, related_name="worker_earnings")
    extra_work = models.ForeignKey("bookings.BookingExtraWork", on_delete=models.PROTECT, null=True, blank=True, related_name="worker_earnings")
    settlement_batch = models.ForeignKey(
        "workers.WorkerPayoutSettlement",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="earnings",
    )
    withdrawal_request = models.ForeignKey(
        "workers.WorkerWithdrawalRequest",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="earnings",
    )
    available_at = models.DateTimeField(
        null=True, blank=True,
        help_text="When the earning became eligible for settlement after final payment.",
    )
    payment = models.ForeignKey("payments.Payment", on_delete=models.PROTECT, null=True, blank=True, related_name="worker_earnings")
    # Retain a closed history row after the operational assignment is removed.
    cancelled_assignment_id = models.PositiveBigIntegerField(null=True, blank=True, unique=True, editable=False)
    cancelled_arrival_at = models.DateTimeField(null=True, blank=True, editable=False)
    arrival_distance_m = models.PositiveIntegerField(null=True, blank=True, editable=False)
    arrival_accuracy_m = models.PositiveIntegerField(null=True, blank=True, editable=False)
    compensated_group = models.OneToOneField("bookings.AppointmentGroup", null=True, blank=True,
                                             on_delete=models.PROTECT, editable=False)
    gross_amount = models.DecimalField(max_digits=12, decimal_places=2)
    commission_rate = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    commission_amount = models.DecimalField(max_digits=12, decimal_places=2, null=True, blank=True)
    net_amount = models.DecimalField(max_digits=12, decimal_places=2, null=True, blank=True)
    # A service keeps its single earning row. After a split payment, net_amount
    # carries only the remainder for future bank payouts, offsets and batches.
    partial_paid_amount = models.DecimalField(max_digits=12, decimal_places=2, default=0, editable=False)
    # A reservation locks the row, but this portion still belongs in the wallet.
    reservation_remainder = models.DecimalField(max_digits=12, decimal_places=2, default=0, editable=False)
    adjustment_amount = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    adjustment_note = models.TextField(blank=True)
    adjusted_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="worker_earning_adjustments",
    )
    adjusted_at = models.DateTimeField(null=True, blank=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.PENDING, db_index=True)
    hold_reason = models.CharField(max_length=255, blank=True)
    payout_reference = models.CharField(max_length=100, blank=True)
    paid_at = models.DateTimeField(null=True, blank=True)
    paid_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="worker_earning_payouts",
    )

    class Meta:
        ordering = ["-created_at"]
        permissions = [
            ("manage_worker_payouts", "Can record worker payouts"),
            ("configure_worker_commission", "Can configure worker commission rates"),
        ]
        constraints = [
            models.UniqueConstraint(fields=("booking",), condition=models.Q(extra_work__isnull=True), name="unique_worker_service_earning_per_booking"),
            models.UniqueConstraint(fields=("extra_work",), condition=models.Q(extra_work__isnull=False), name="unique_worker_earning_per_extra_work"),
            models.CheckConstraint(condition=models.Q(gross_amount__gte=0), name="worker_earning_gross_nonnegative"),
            models.CheckConstraint(condition=Q(partial_paid_amount__gte=0), name="worker_partial_paid_nonnegative"),
            models.CheckConstraint(
                condition=Q(reservation_remainder=0) | (
                    Q(reservation_remainder__gt=0, net_amount__isnull=False,
                      reservation_remainder__lt=F("net_amount"), withdrawal_request__isnull=False)
                    & Q(status__in=("reserved", "on_hold"))
                ),
                name="worker_reservation_remainder_valid",
            ),
            models.CheckConstraint(condition=models.Q(net_amount__isnull=True) | models.Q(net_amount__gte=0), name="worker_earning_net_nonnegative"),
            models.CheckConstraint(
                condition=models.Q(commission_rate__isnull=True) | (
                    models.Q(commission_rate__gte=0) & models.Q(commission_rate__lte=100)
                ),
                name="worker_earning_commission_range",
            ),
        ]

    def __str__(self):
        return f"Worker earning #{self.pk} - booking #{self.booking_id} - {self.status}"


class WorkerWithdrawalRequestItem(TimeStampedModel):
    """Immutable snapshot of one earning included in a worker withdrawal request."""

    withdrawal_request = models.ForeignKey(
        WorkerWithdrawalRequest,
        on_delete=models.CASCADE,
        related_name="items",
    )
    earning = models.ForeignKey(
        WorkerEarning,
        on_delete=models.PROTECT,
        related_name="withdrawal_history",
    )
    amount = models.DecimalField(max_digits=12, decimal_places=2)

    class Meta:
        ordering = ["pk"]
        constraints = [
            models.UniqueConstraint(
                fields=("withdrawal_request", "earning"),
                name="unique_earning_per_worker_withdrawal",
            ),
            models.CheckConstraint(
                condition=Q(amount__gt=0),
                name="worker_withdrawal_item_amount_positive",
            ),
        ]

    def __str__(self):
        return f"Withdrawal #{self.withdrawal_request_id} · earning #{self.earning_id} · ₹{self.amount}"


class WorkerPayoutSettlement(TimeStampedModel):
    """Weekly worker payout batch with an auditable bank/UPI settlement reference."""

    class Status(models.TextChoices):
        PENDING = "pending", "Awaiting payout"
        PAID = "paid", "Paid"

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.PROTECT,
        related_name="payout_settlements",
    )
    period_start = models.DateField()
    period_end = models.DateField()
    total_amount = models.DecimalField(max_digits=12, decimal_places=2)
    status = models.CharField(
        max_length=12, choices=Status.choices, default=Status.PENDING, db_index=True,
    )
    payout_reference = models.CharField(max_length=120, blank=True)
    admin_note = models.TextField(blank=True)
    paid_at = models.DateTimeField(null=True, blank=True)
    paid_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="worker_payout_settlements",
    )
    created_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="created_worker_payout_settlements",
    )

    class Meta:
        ordering = ["-period_start", "-created_at"]
        constraints = [
            models.CheckConstraint(
                condition=Q(period_end__gte=F("period_start")),
                name="worker_payout_period_valid",
            ),
            models.CheckConstraint(
                condition=Q(total_amount__gt=0),
                name="worker_payout_settlement_positive",
            ),
            models.UniqueConstraint(
                fields=("worker", "period_start"),
                condition=Q(status="pending"),
                name="one_pending_worker_settlement_per_week",
            ),
        ]

    def __str__(self):
        return f"Worker #{self.worker_id} · {self.period_start}–{self.period_end} · ₹{self.total_amount}"


class WorkerJobStreak(TimeStampedModel):
    """Tracks milestone bonuses awarded to workers for completed job streaks."""

    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.CASCADE,
        related_name="job_streaks",
    )

    jobs_completed = models.PositiveIntegerField(
        help_text="Number of completed jobs at time of bonus",
    )
    bonus_amount = models.DecimalField(max_digits=10, decimal_places=2)
    awarded_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-awarded_at"]
        constraints = [
            models.UniqueConstraint(
                fields=("worker", "jobs_completed"),
                name="unique_worker_streak_per_threshold",
            ),
        ]

    def __str__(self):
        return f"{self.worker.user.phone} - {self.jobs_completed} jobs"


class WorkerRewardWallet(TimeStampedModel):
    """Withdrawable mission and worker-referral rewards, separate from job earnings and customer wallet."""

    worker = models.OneToOneField(
        WorkerProfile,
        on_delete=models.PROTECT,
        related_name="reward_wallet",
    )
    balance = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    total_earned = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    total_withdrawn = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    eligible_jobs_count = models.PositiveIntegerField(default=0)

    class Meta:
        constraints = [
            models.CheckConstraint(condition=Q(balance__gte=0), name="worker_reward_balance_nonnegative"),
            models.CheckConstraint(condition=Q(total_earned__gte=0), name="worker_reward_earned_nonnegative"),
            models.CheckConstraint(condition=Q(total_withdrawn__gte=0), name="worker_reward_withdrawn_nonnegative"),
        ]

    def __str__(self):
        return f"Worker rewards for worker #{self.worker_id}: ₹{self.balance}"


class WorkerRewardTransaction(TimeStampedModel):
    class Type(models.TextChoices):
        ELIGIBLE_JOB = "eligible_job", "Eligible completed service"
        MISSION_REWARD = "mission_reward", "Mission reward"
        REFERRAL_REWARD = "referral_reward", "Worker referral reward"
        WITHDRAWAL = "withdrawal", "Withdrawal request"
        REFUND = "refund", "Withdrawal refund"

    wallet = models.ForeignKey(
        WorkerRewardWallet,
        on_delete=models.PROTECT,
        related_name="transactions",
    )
    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.PROTECT,
        related_name="reward_transactions",
    )
    booking = models.ForeignKey(
        "bookings.Booking",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="worker_reward_transactions",
    )
    referral = models.ForeignKey(
        "accounts.Referral",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="worker_reward_transactions",
    )
    type = models.CharField(max_length=20, choices=Type.choices)
    amount = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    milestone_jobs = models.PositiveSmallIntegerField(null=True, blank=True)
    reference_key = models.CharField(max_length=120, unique=True)
    description = models.CharField(max_length=255, blank=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.CheckConstraint(condition=Q(amount__gte=0), name="worker_reward_txn_amount_nonnegative"),
        ]

    def __str__(self):
        return f"{self.worker_id} · {self.type} · ₹{self.amount}"


class WorkerRewardWithdrawal(TimeStampedModel):
    class Status(models.TextChoices):
        PENDING = "pending", "Pending review"
        APPROVED = "approved", "Approved for payout"
        REJECTED = "rejected", "Rejected"
        PAID = "paid", "Paid"

    wallet = models.ForeignKey(
        WorkerRewardWallet,
        on_delete=models.PROTECT,
        related_name="withdrawals",
    )
    worker = models.ForeignKey(
        WorkerProfile,
        on_delete=models.PROTECT,
        related_name="reward_withdrawals",
    )
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    request_key = models.CharField(max_length=120, unique=True, default=uuid.uuid4, editable=False)
    payout_upi_id = models.CharField(max_length=100, blank=True)  # Historical requests only.
    payout_destination = models.CharField(max_length=255, blank=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.PENDING, db_index=True)
    payout_reference = models.CharField(max_length=120, blank=True)
    admin_note = models.TextField(blank=True)
    processed_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="processed_worker_reward_withdrawals",
    )
    processed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.CheckConstraint(condition=Q(amount__gt=0), name="worker_reward_withdrawal_positive"),
        ]

    def __str__(self):
        return f"Worker reward withdrawal #{self.pk} · ₹{self.amount} · {self.status}"


class WorkerReferralSettings(TimeStampedModel):
    """Singleton admin controls for withdrawable worker referral rewards."""
    reward_amount = models.DecimalField(
        max_digits=10, decimal_places=2, default=150,
        help_text="Reward after an invited approved worker completes five eligible jobs. Minimum ₹150.",
    )
    is_active = models.BooleanField(default=True)

    class Meta:
        verbose_name = "Worker Referral Settings"
        verbose_name_plural = "Worker Referral Settings"
        constraints = [
            models.CheckConstraint(condition=Q(reward_amount__gte=150), name="worker_referral_reward_min_150"),
        ]

    def save(self, *args, **kwargs):
        self.pk = 1
        super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise ValidationError("Worker referral settings cannot be deleted.")

    def __str__(self):
        return f"Worker referral reward: ₹{self.reward_amount}"


class WorkerMonthlyMissionProgress(TimeStampedModel):
    """One independent, permanent counter per worker and calendar month."""
    worker = models.ForeignKey(WorkerProfile, on_delete=models.PROTECT, related_name="monthly_mission_progress")
    month_start = models.DateField(db_index=True, help_text="First calendar day of the mission month.")
    eligible_jobs_count = models.PositiveIntegerField(default=0)

    class Meta:
        ordering = ["-month_start", "worker_id"]
        constraints = [models.UniqueConstraint(fields=("worker", "month_start"), name="unique_worker_monthly_mission")]
        indexes = [models.Index(fields=("month_start", "eligible_jobs_count"), name="worker_month_mission_idx")]

    def __str__(self):
        return f"Worker #{self.worker_id} · {self.month_start:%Y-%m} · {self.eligible_jobs_count} jobs"


class WorkLocationRequest(TimeStampedModel):
    """An approved worker's proposed replacement for their registered service pin."""

    class Status(models.TextChoices):
        PENDING = "pending", "Pending"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"

    worker = models.ForeignKey(WorkerProfile, on_delete=models.PROTECT, related_name="location_requests")
    previous_latitude = models.DecimalField(max_digits=9, decimal_places=6, null=True)
    previous_longitude = models.DecimalField(max_digits=9, decimal_places=6, null=True)
    latitude = models.DecimalField(max_digits=9, decimal_places=6)
    longitude = models.DecimalField(max_digits=9, decimal_places=6)
    address = models.CharField(max_length=500)
    landmark = models.CharField(max_length=255, blank=True)
    status = models.CharField(max_length=10, choices=Status.choices, default=Status.PENDING)
    admin_note = models.TextField(blank=True)
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, blank=True)
    reviewed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.UniqueConstraint(fields=["worker"], condition=Q(status="pending"), name="one_pending_work_location"),
        ]

    def __str__(self):
        return f"Work location #{self.pk} • {self.worker}"


class WorkerBankReview(TimeStampedModel):
    """Masked, externally verified beneficiary evidence; never a bank lookup itself."""

    class State(models.TextChoices):
        PENDING = "pending", "Awaiting independent review"
        APPROVED = "approved", "Approved"
        REJECTED = "rejected", "Rejected"

    worker = models.ForeignKey(WorkerProfile, on_delete=models.PROTECT, related_name="bank_reviews")
    reference = models.CharField(max_length=100, unique=True, help_text="Unique external beneficiary verification reference; never an account number.")
    provider_fund_account = models.CharField(max_length=100, blank=True, help_text="Optional saved RazorpayX fund account ID; reference must be the validation ID.")
    provider_account_fingerprint = models.CharField(max_length=64, blank=True, editable=False)
    holder_name = models.CharField(max_length=100)
    bank_name = models.CharField(max_length=80)
    ifsc = models.CharField(max_length=11)
    last4 = models.CharField(max_length=4)
    evidence_note = models.TextField(help_text="External verification source and consent/ownership evidence, without full account numbers or credentials.")
    submitted_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="submitted_bank_reviews")
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True, blank=True, related_name="decided_bank_reviews")
    reviewed_at = models.DateTimeField(null=True, blank=True)
    previous_version = models.UUIDField(null=True, blank=True, editable=False)
    bank_version = models.UUIDField(null=True, blank=True, editable=False)
    state = models.CharField(max_length=12, choices=State.choices, default=State.PENDING)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["worker"], condition=Q(state="pending"), name="one_pending_bank_review")]

    def __str__(self):
        return f"Bank review #{self.pk} · worker #{self.worker_id} · {self.get_state_display()}"


class WorkerServiceCertification(TimeStampedModel):
    """Staff-reviewed, expiring training evidence for one worker/service link."""
    class State(models.TextChoices):
        PENDING = "pending", "Awaiting assessment review"
        VERIFIED = "verified", "Verified"
        REVOKED = "revoked", "Revoked"

    worker_service = models.ForeignKey(WorkerService, on_delete=models.SET_NULL, null=True, related_name="certifications")
    worker_id_snapshot = models.PositiveBigIntegerField(editable=False)
    service_id_snapshot = models.PositiveBigIntegerField(editable=False)
    course = models.CharField(max_length=150)
    assessment_reference = models.CharField(max_length=100, unique=True)
    valid_until = models.DateField()
    state = models.CharField(max_length=12, choices=State.choices, default=State.PENDING, db_index=True)
    submitted_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="submitted_worker_certificates")
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True, blank=True,
                                    related_name="reviewed_worker_certificates")
    reviewed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        indexes = [models.Index(fields=["worker_service", "state", "valid_until"], name="worker_cert_current_idx")]


class WorkerProtectionBudget(models.Model):
    """Serializes monthly approved platform-funded worker pay."""
    month = models.DateField(unique=True)
    used_amount = models.DecimalField(max_digits=12, decimal_places=2, default=0)


class WorkerProtectionCase(TimeStampedModel):
    """Separate from payment status and the existing earning/withdrawal ledger."""
    class State(models.TextChoices):
        REVIEW = "review", "Awaiting finance approval"
        FUNDED = "funded", "Platform-funded earning"
        RECOVERED = "recovered", "Customer balance settled"
        CLOSED = "closed", "Closed without funding"

    earning = models.OneToOneField(WorkerEarning, on_delete=models.PROTECT, related_name="protection_case")
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    state = models.CharField(max_length=12, choices=State.choices, default=State.REVIEW, db_index=True)
    approved_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True, blank=True)
    approved_at = models.DateTimeField(null=True, blank=True)
    recovered_amount = models.DecimalField(max_digits=12, decimal_places=2, default=0)
    note = models.CharField(max_length=255, blank=True)


class LivePayoutAttempt(TimeStampedModel):
    """One irreversible provider request per reserved worker withdrawal/batch."""
    class Kind(models.TextChoices):
        EARNINGS = "earnings", "Job earnings"
        REWARD = "reward", "Reward"
        WEEKLY = "weekly", "Weekly batch"

    class State(models.TextChoices):
        DRAFT = "draft", "Awaiting independent approval"
        APPROVED = "approved", "Approved to submit"
        SENDING = "sending", "Submitting"
        PENDING = "pending", "Provider processing"
        REVIEW = "review", "Finance reconciliation"
        PAID = "paid", "Ledger settled"
        CANCELLED = "cancelled", "Cancelled before submission"

    kind = models.CharField(max_length=12, choices=Kind.choices)
    target_id = models.PositiveBigIntegerField()
    worker = models.ForeignKey(WorkerProfile, on_delete=models.PROTECT)
    amount = models.DecimalField(max_digits=12, decimal_places=2)
    bank_version = models.UUIDField()
    fund_account = models.CharField(max_length=100)
    source_fingerprint = models.CharField(max_length=64)
    reference = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    provider_id = models.CharField(max_length=100, blank=True, null=True, unique=True)
    provider_status = models.CharField(max_length=32, blank=True)
    utr = models.CharField(max_length=100, blank=True)
    state = models.CharField(max_length=12, choices=State.choices, default=State.DRAFT, db_index=True)
    submitted_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="submitted_live_payouts")
    approved_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True, blank=True, related_name="approved_live_payouts")
    last_error = models.CharField(max_length=255, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["kind", "target_id"], name="one_live_payout_per_target"),
            models.CheckConstraint(condition=Q(amount__gt=0), name="positive_live_payout_amount"),
        ]
