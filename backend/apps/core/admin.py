from django import forms
from django.contrib import admin
from unfold.admin import ModelAdmin

from .coverage import valid_pin, valid_polygon, zone_configured
from .models import AppSetting, City, Zone
from .widgets import CoveragePolygonWidget


@admin.register(City)
class CityAdmin(ModelAdmin):
    list_display = ("name", "state", "is_active", "booking_enabled", "open_zones")
    list_editable = ("is_active", "booking_enabled")
    search_fields = ("name", "state")

    @admin.display(description="Configured areas")
    def open_zones(self, obj):
        return sum(zone_configured(zone) for zone in obj.zones.filter(is_active=True))


class ZoneForm(forms.ModelForm):
    class Meta:
        model = Zone
        fields = "__all__"
        widgets = {"coverage_polygon": CoveragePolygonWidget}

    def clean(self):
        data = super().clean()
        polygon = data.get("coverage_polygon")
        if polygon and not valid_polygon(polygon):
            self.add_error("coverage_polygon", "Draw a closed boundary with a non-zero area.")
        if not data.get("is_active"):
            return data
        if data.get("boundary") == Zone.Boundary.RADIUS:
            if not valid_pin(data.get("latitude"), data.get("longitude")):
                self.add_error("latitude", "Set a valid centre pin for this radius.")
            if not data.get("coverage_radius_meters"):
                self.add_error("coverage_radius_meters", "Enter a positive radius in metres.")
        elif not polygon:
            self.add_error("coverage_polygon", "Draw the service boundary before opening this area.")
        return data


@admin.register(Zone)
class ZoneAdmin(ModelAdmin):
    form = ZoneForm
    list_display = ("name", "city", "reach", "service_scope", "open_for_requests")
    list_filter = ("city", "city__booking_enabled", "is_active", "boundary", "limit_services")
    search_fields = ("name", "city__name")
    list_select_related = ("city",)
    filter_horizontal = ("allowed_services",)
    fieldsets = (
        ("Service area", {"fields": ("city", "name", "is_active", "boundary"),
            "description": "Enable bookings in Cities before launch. A pin in two open areas is blocked."}),
        ("Customer boundary", {"fields": ("latitude", "longitude", "coverage_radius_meters", "coverage_polygon"),
            "description": "Choose a drawn boundary or a radius. Worker matching uses a separate 40 km radius around each customer."}),
        ("Services", {"fields": ("limit_services", "allowed_services"),
            "description": "A service paused in City services stays off here. Only services with eligible registered workers are offered."}),
    )

    @admin.display(description="Customer boundary")
    def reach(self, obj):
        if obj.boundary == Zone.Boundary.RADIUS:
            return f"{obj.coverage_radius_meters / 1000:g} km"
        return "Drawn boundary"

    @admin.display(description="Services")
    def service_scope(self, obj):
        return f"{obj.allowed_services.count()} selected" if obj.limit_services else "All eligible"

    @admin.display(boolean=True, description="Area enabled")
    def open_for_requests(self, obj):
        return bool(obj.is_active and obj.city.is_active and obj.city.booking_enabled and zone_configured(obj))


@admin.register(AppSetting)
class AppSettingAdmin(ModelAdmin):
    list_display = ("key", "value", "description")
    search_fields = ("key",)
