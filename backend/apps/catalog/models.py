from django.db import models
from django.core.exceptions import ValidationError
from django.db.models import F, Q
from simple_history.models import HistoricalRecords

from apps.core.models import City, TimeStampedModel


class Category(TimeStampedModel):
    """Main title (Car Wash, Electrical...) aur uske sub-category (parent se)."""
    parent = models.ForeignKey(
        "self", null=True, blank=True, on_delete=models.CASCADE, related_name="children"
    )
    title = models.CharField(max_length=100)
    title_hi = models.CharField("Title (Hindi)", max_length=100, blank=True)
    slug = models.SlugField(unique=True)
    image = models.ImageField(upload_to="categories/", blank=True)
    flow_steps = models.JSONField(
        default=list,
        blank=True,
        help_text=(
            "Optional customer decision steps shown before browsing this category. "
            "Each item: key, title, type (select/text/number/textarea), options, required, description. "
            "For visual choices, use option objects: {label, value, image}. "
            "To route a selected option directly to a child category, add next_category_slug "
            "(or next_category_id) to that option. Alternatively set filter_children=true "
            "and child_slugs={\"Selected option value\":[\"child-slug\"]} on the step "
            "to show only the mapped children. Child categories remain the source of truth."
        ),
    )
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        verbose_name_plural = "categories"
        ordering = ["sort_order", "title"]

    def __str__(self):
        return f"{self.parent.title} > {self.title}" if self.parent else self.title



class CategoryAudienceOption(TimeStampedModel):
    class Audience(models.TextChoices):
        MEN = "men", "Men"
        WOMEN = "women", "Women"
        BOTH = "both", "Both / Unisex"

    category = models.ForeignKey(
        Category, on_delete=models.CASCADE, related_name="audience_options"
    )
    audience = models.CharField(max_length=10, choices=Audience.choices)
    title = models.CharField(max_length=80)
    subtitle = models.CharField(max_length=180, blank=True)
    image = models.ImageField(upload_to="category_audiences/")
    image_secondary = models.ImageField(upload_to="category_audiences/", blank=True)
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["sort_order", "id"]
        constraints = [
            models.UniqueConstraint(
                fields=["category", "audience"],
                name="unique_category_audience_option",
            )
        ]

    def __str__(self):
        return f"{self.category.title} - {self.title}"


class Service(TimeStampedModel):
    class BookingMode(models.TextChoices):
        SCHEDULED = "scheduled", "Scheduled (slot book karo)"
        INSPECTION = "inspection", "Inspection -> Quote"
        PICKUP_DROP = "pickup_drop", "Pickup & Drop (baad mein)"

    class PricingType(models.TextChoices):
        FIXED = "fixed", "Fixed price"
        PER_UNIT = "per_unit", "Per unit (jaise per sq ft)"
        QUOTE = "quote", "Quote ke baad"

    class Audience(models.TextChoices):
        ALL = "all", "Sab"
        MEN = "men", "Men"
        WOMEN = "women", "Women"

    category = models.ForeignKey(Category, on_delete=models.PROTECT, related_name="services")
    title = models.CharField(max_length=150)
    title_hi = models.CharField("Title (Hindi)", max_length=150, blank=True)
    description = models.TextField(blank=True)
    image = models.ImageField(upload_to="services/", blank=True)

    booking_mode = models.CharField(max_length=15, choices=BookingMode.choices, default=BookingMode.SCHEDULED)
    pricing_type = models.CharField(max_length=10, choices=PricingType.choices, default=PricingType.FIXED)
    unit_label = models.CharField(max_length=30, blank=True, help_text="Per unit ho toh: sq ft, room, item")
    visit_fee = models.DecimalField(max_digits=8, decimal_places=2, default=0, help_text="Inspection/visit charge")
    visit_fee_worker_payout = models.DecimalField(
        max_digits=10, decimal_places=2, default=0,
        help_text="Fixed worker payout for an inspection visit; independent of customer visit fee.",
    )
    tax_rate = models.DecimalField(
        max_digits=5, decimal_places=2, default=18,
        help_text="Applicable customer tax percentage. Existing bookings retain their saved tax snapshot.",
    )
    material_requirements = models.JSONField(
        default=list, blank=True,
        help_text="Admin-managed materials/tools required for this service. Store a list of item descriptions.",
    )
    pricing_change_reason = models.TextField(blank=True, help_text="Reason for the latest service price or financial assumption change.")
    estimated_gateway_fee_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    discount_reserve_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    rewards_reserve_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    refund_reserve_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    rework_reserve_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)
    other_variable_cost_per_booking = models.DecimalField(max_digits=10, decimal_places=2, null=True, blank=True)
    minimum_contribution_floor = models.DecimalField(max_digits=10, decimal_places=2, null=True, blank=True)
    target_contribution_margin_percent = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True)

    duration_minutes = models.PositiveIntegerField(default=60)
    buffer_minutes = models.PositiveIntegerField(default=30, help_text="Do kaam ke beech travel/gap")

    audience = models.CharField(max_length=10, choices=Audience.choices, default=Audience.ALL)
    requires_female_worker = models.BooleanField(default=False)

    is_popular = models.BooleanField(default=False, help_text="Home page par 'Popular' mein dikhao")
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    history = HistoricalRecords()

    class Meta:
        ordering = ["sort_order", "title"]
        constraints = [
            models.CheckConstraint(
                condition=Q(tax_rate__gte=0) & Q(tax_rate__lte=100),
                name="service_tax_rate_range",
            ),
            models.CheckConstraint(
                condition=Q(visit_fee_worker_payout__gte=0),
                name="svc_visit_payout_nonneg",
            ),
            models.CheckConstraint(
                condition=Q(estimated_gateway_fee_percent__isnull=True) | (Q(estimated_gateway_fee_percent__gte=0) & Q(estimated_gateway_fee_percent__lte=100)),
                name="svc_gateway_fee_pct_range",
            ),
            models.CheckConstraint(
                condition=Q(discount_reserve_percent__isnull=True) | (Q(discount_reserve_percent__gte=0) & Q(discount_reserve_percent__lte=100)),
                name="svc_discount_reserve_range",
            ),
            models.CheckConstraint(
                condition=Q(rewards_reserve_percent__isnull=True) | (Q(rewards_reserve_percent__gte=0) & Q(rewards_reserve_percent__lte=100)),
                name="svc_rewards_reserve_range",
            ),
            models.CheckConstraint(
                condition=Q(refund_reserve_percent__isnull=True) | (Q(refund_reserve_percent__gte=0) & Q(refund_reserve_percent__lte=100)),
                name="svc_refund_reserve_range",
            ),
            models.CheckConstraint(
                condition=Q(rework_reserve_percent__isnull=True) | (Q(rework_reserve_percent__gte=0) & Q(rework_reserve_percent__lte=100)),
                name="svc_rework_reserve_range",
            ),
            models.CheckConstraint(
                condition=Q(other_variable_cost_per_booking__isnull=True) | Q(other_variable_cost_per_booking__gte=0),
                name="svc_other_cost_nonneg",
            ),
            models.CheckConstraint(
                condition=Q(minimum_contribution_floor__isnull=True) | Q(minimum_contribution_floor__gte=0),
                name="svc_min_contribution_nonneg",
            ),
            models.CheckConstraint(
                condition=Q(target_contribution_margin_percent__isnull=True) | (Q(target_contribution_margin_percent__gte=0) & Q(target_contribution_margin_percent__lte=100)),
                name="svc_target_margin_range",
            ),
        ]

    def __str__(self):
        return self.title


class ServiceImage(TimeStampedModel):
    """Ek service ke multiple images, app mein slider ki tarah chalenge."""
    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="images")
    image = models.ImageField(upload_to="service_gallery/")
    sort_order = models.PositiveIntegerField(default=0)

    class Meta:
        ordering = ["sort_order"]


class PricedItem(TimeStampedModel):
    """Variant aur AddOn dono ka common price logic."""
    title = models.CharField(max_length=150)
    title_hi = models.CharField("Title (Hindi)", max_length=150, blank=True)
    description = models.TextField(blank=True, help_text="What is included in this package or add-on")
    image = models.ImageField(upload_to="catalog_options/", blank=True)
    mrp = models.DecimalField("MRP (kata hua)", max_digits=10, decimal_places=2)
    price = models.DecimalField("Selling price", max_digits=10, decimal_places=2)
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        abstract = True
        ordering = ["sort_order", "price"]

    @property
    def discount_percent(self):
        if self.mrp and self.mrp > self.price:
            return int(round((self.mrp - self.price) * 100 / self.mrp))
        return 0

    def __str__(self):
        return self.title


class ServiceVariant(PricedItem):
    """Package/size: Basic, Premium, Hatchback, SUV, 1 BHK..."""
    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="variants")
    duration_minutes = models.PositiveIntegerField(null=True, blank=True, help_text="Khali = service wala time")
    worker_payout = models.DecimalField(
        max_digits=10, decimal_places=2, null=True, blank=True,
        help_text="Fixed worker payout for this variant/package, independent of customer selling price. Required before dispatch.",
    )
    pricing_change_reason = models.TextField(blank=True, help_text="Reason for the latest customer price or worker payout change.")
    attributes = models.JSONField(default=dict, blank=True, help_text="Conditional package matching, e.g. vehicle_type: Sedan")
    included_tasks = models.JSONField(default=list, blank=True, help_text="Checklist of exact work included in this package; enter a JSON list of task names.")
    history = HistoricalRecords()

    class Meta(PricedItem.Meta):
        constraints = [
            models.CheckConstraint(condition=Q(price__lte=F("mrp")), name="variant_price_lte_mrp"),
            models.CheckConstraint(
                condition=Q(worker_payout__isnull=True) | Q(worker_payout__gte=0),
                name="var_worker_payout_nonneg",
            ),
        ]

    def __str__(self):
        return f"{self.service.title} - {self.title}"


class AddOn(PricedItem):
    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="addons")
    worker_payout = models.DecimalField(
        max_digits=10, decimal_places=2, default=0,
        help_text="Additional fixed worker payout when this add-on is selected.",
    )
    pricing_change_reason = models.TextField(blank=True, help_text="Reason for the latest customer price or worker payout change.")
    history = HistoricalRecords()

    class Meta(PricedItem.Meta):
        constraints = [
            models.CheckConstraint(condition=Q(price__lte=F("mrp")), name="addon_price_lte_mrp"),
            models.CheckConstraint(
                condition=Q(worker_payout__gte=0),
                name="addon_worker_payout_nonneg",
            ),
        ]


class ServiceInspectionRate(TimeStampedModel):
    """Admin-configured repair choices and independent worker payout rates."""
    class RateType(models.TextChoices):
        LABOUR = "labour", "Labour"
        MATERIAL = "material", "Material / spare part"
        OTHER = "other", "Other"

    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="inspection_rates")
    code = models.SlugField(max_length=80)
    title = models.CharField(max_length=150)
    description = models.CharField(max_length=300, blank=True)
    rate_type = models.CharField(max_length=10, choices=RateType.choices, default=RateType.LABOUR)
    customer_price = models.DecimalField(max_digits=10, decimal_places=2)
    worker_payout = models.DecimalField(max_digits=10, decimal_places=2)
    pricing_change_reason = models.TextField(blank=True)
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["sort_order", "title"]
        constraints = [
            models.UniqueConstraint(fields=["service", "code"], name="unique_inspection_rate_code"),
            models.CheckConstraint(condition=Q(customer_price__gt=0), name="inspection_rate_price_positive"),
            models.CheckConstraint(condition=Q(worker_payout__gte=0), name="inspection_rate_payout_nonnegative"),
        ]

    def __str__(self):
        return f"{self.service.title} - {self.title}"


class FormField(TimeStampedModel):
    """Service ke custom sawaal. Naya sawaal = admin mein ek row, code change nahi."""
    class FieldType(models.TextChoices):
        TEXT = "text", "Text"
        TEXTAREA = "textarea", "Lamba text"
        NUMBER = "number", "Number"
        SELECT = "select", "Image choice cards"
        PHOTO = "photo", "Photo"
        DATE = "date", "Date"

    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="form_fields")
    key = models.SlugField(help_text="Jaise: car_type, area_sqft, problem")
    label = models.CharField(max_length=150)
    label_hi = models.CharField("Label (Hindi)", max_length=150, blank=True)
    field_type = models.CharField(max_length=10, choices=FieldType.choices)
    options = models.JSONField(
        default=list,
        blank=True,
        help_text='Choices: ["Sedan"] or [{ "label": "Sedan", "value": "Sedan", "image": "https://..." }].',
    )
    is_active = models.BooleanField(default=True, help_text="Admin sawaal ko form mein chhod sakta hai")
    is_required = models.BooleanField(default=True)
    visibility_rules = models.JSONField(
        default=list,
        blank=True,
        help_text=(
            "Optional AND rules controlling visibility. Each rule: "
            "{'field': 'vehicle_type', 'operator': 'equals', 'value': 'SUV'}. "
            "The field may refer to category answers or another service question."
        ),
    )
    sort_order = models.PositiveIntegerField(default=0)

    def clean(self):
        super().clean()
        from apps.catalog.form_rules import validate_visibility_rules

        try:
            validate_visibility_rules(self.visibility_rules or [])
        except ValueError as exc:
            raise ValidationError({"visibility_rules": str(exc)})

    class Meta:
        ordering = ["sort_order"]
        constraints = [
            models.UniqueConstraint(fields=["service", "key"], name="unique_field_key_per_service")
        ]


class CityService(TimeStampedModel):
    """Kaunsi service kis city mein on hai. Worker nahi toh admin yahan off rakhega."""
    city = models.ForeignKey(City, on_delete=models.CASCADE, related_name="city_services")
    service = models.ForeignKey(Service, on_delete=models.CASCADE, related_name="city_services")
    is_active = models.BooleanField(default=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["city", "service"], name="unique_city_service")]

    def __str__(self):
        return f"{self.service.title} @ {self.city.name}"


class Banner(TimeStampedModel):
    title = models.CharField(max_length=150)
    image = models.ImageField(upload_to="banners/")
    link_service = models.ForeignKey(Service, null=True, blank=True, on_delete=models.SET_NULL)
    city = models.ForeignKey(City, null=True, blank=True, on_delete=models.CASCADE)
    starts_at = models.DateTimeField(null=True, blank=True)
    ends_at = models.DateTimeField(null=True, blank=True)
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["sort_order"]

    def __str__(self):
        return self.title

class VehicleMake(TimeStampedModel):
    class VehicleType(models.TextChoices):
        CAR = "car", "Car"
        BIKE = "bike", "Bike"

    vehicle_type = models.CharField(max_length=10, choices=VehicleType.choices)
    name = models.CharField(max_length=100)
    logo = models.ImageField(upload_to="vehicle_makes/", blank=True)
    logo_url = models.URLField(blank=True, max_length=1000)
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["sort_order", "name"]
        constraints = [
            models.UniqueConstraint(fields=["vehicle_type", "name"], name="unique_vehicle_make_type_name")
        ]

    def __str__(self):
        return f"{self.name} ({self.get_vehicle_type_display()})"


class VehicleModel(TimeStampedModel):
    make = models.ForeignKey(VehicleMake, on_delete=models.CASCADE, related_name="models")
    name = models.CharField(max_length=120)
    image = models.ImageField(upload_to="vehicle_models/", blank=True)
    image_url = models.URLField(blank=True, max_length=1000)
    vehicle_class = models.CharField(
        max_length=30, blank=True,
        help_text="Optional pricing class used by car-wash packages, e.g. Hatchback, Sedan, SUV."
    )
    sort_order = models.PositiveIntegerField(default=0)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["sort_order", "name"]
        constraints = [
            models.UniqueConstraint(fields=["make", "name"], name="unique_vehicle_model_per_make")
        ]

    def __str__(self):
        return f"{self.make.name} {self.name}"



class ServiceQualityPolicy(TimeStampedModel):
    """Optional published, service-specific terms; never promise an unconfigured warranty."""

    service = models.OneToOneField(Service, on_delete=models.CASCADE, related_name="quality_policy")
    inclusions = models.TextField(blank=True)
    exclusions = models.TextField(blank=True)
    warranty_days = models.PositiveSmallIntegerField(default=0)
    warranty_terms = models.TextField(blank=True)
    requires_verified_capabilities = models.BooleanField(default=False, help_text="Require admin-verified skills for this service even for task-neutral packages.")
    requires_training_certificate = models.BooleanField(default=False, help_text="Require a current independently reviewed service training certificate for new matching.")

    def clean(self):
        super().clean()
        if self.warranty_days and not self.warranty_terms.strip():
            raise ValidationError({"warranty_terms": "Publish the coverage and exclusions before promising warranty days."})

    def __str__(self):
        return str(self.service)


def public_quality_policy(service):
    policy = getattr(service, "quality_policy", None)
    if policy is None:
        return {}
    return {
        "inclusions": policy.inclusions, "exclusions": policy.exclusions,
        "warranty_days": policy.warranty_days if policy.warranty_terms.strip() else 0,
        "warranty_terms": policy.warranty_terms,
    }
