from django.db import models


class TimeStampedModel(models.Model):
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        abstract = True


class City(TimeStampedModel):
    name = models.CharField(max_length=100, unique=True)
    state = models.CharField(max_length=100, default="Rajasthan")
    is_active = models.BooleanField(default=True)

    booking_enabled = models.BooleanField(
        default=False, help_text="Open this city for new service requests after configuring its zones."
    )

    class Meta:
        verbose_name_plural = "cities"
        ordering = ["name"]

    def __str__(self):
        return self.name


class Zone(TimeStampedModel):
    """Customer service boundary within an enabled city. Workers match by distance."""
    city = models.ForeignKey(City, on_delete=models.PROTECT, related_name="zones")
    name = models.CharField(max_length=100)
    latitude = models.DecimalField(
        max_digits=9,
        decimal_places=6,
        null=True,
        blank=True,
    )

    longitude = models.DecimalField(
        max_digits=9,
        decimal_places=6,
        null=True,
        blank=True,
    )
    class Boundary(models.TextChoices):
        POLYGON = "polygon", "Drawn boundary"
        RADIUS = "radius", "Radius from centre pin"

    boundary = models.CharField(max_length=10, choices=Boundary.choices, default=Boundary.POLYGON)
    limit_services = models.BooleanField(
        default=False, help_text="Only offer selected services. An empty selection pauses every service here."
    )
    allowed_services = models.ManyToManyField("catalog.Service", blank=True, related_name="coverage_zones")
    coverage_radius_meters = models.PositiveIntegerField(
        default=5000,
        help_text="Used only for radius zones. The worker matching distance is separate.",
    )
    coverage_polygon = models.JSONField(
        null=True,
        blank=True,
        help_text="GeoJSON Polygon geometry: {\"type\": \"Polygon\", \"coordinates\": [[[longitude, latitude], ...]]}.",
    )
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ["city", "name"]
        constraints = [
            models.UniqueConstraint(fields=["city", "name"], name="unique_zone_per_city")
        ]

    def __str__(self):
        return f"{self.name}, {self.city.name}"


class AppSetting(TimeStampedModel):
    """Admin se badalne wali settings: working hours, commission, urgent fee, etc."""
    key = models.CharField(max_length=100, unique=True)
    value = models.CharField(max_length=500)
    description = models.CharField(max_length=255, blank=True)

    class Meta:
        ordering = ["key"]

    def __str__(self):
        return f"{self.key} = {self.value}"

    @classmethod
    def get(cls, key, default=None):
        obj = cls.objects.filter(key=key).first()
        return obj.value if obj else default