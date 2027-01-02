from rest_framework import serializers

from . import payout_banks
from .models import (
    WorkerProfile,
    WorkerDocument,
    WorkerService,
    WorkerZone,
    WorkerZoneChangeRequest,
    WorkerSchedule,
    WorkerLeave,
    WorkerJobStreak,
)


class WorkerProfileSerializer(serializers.ModelSerializer):
    payout_bank = serializers.SerializerMethodField()
    rating_breakdown = serializers.SerializerMethodField()
    performance = serializers.SerializerMethodField()

    def get_performance(self, obj):
        from .quality import performance
        return performance(obj)
    photo_url = serializers.SerializerMethodField()
    services = serializers.SerializerMethodField()
    zones = serializers.SerializerMethodField()
    schedules = serializers.SerializerMethodField()
    documents = serializers.SerializerMethodField()
    name = serializers.CharField(source="user.name", read_only=True)
    phone = serializers.CharField(source="user.phone", read_only=True)

    class Meta:
        model = WorkerProfile
        fields = [
            "id",
            "name",
            "phone",
            "status",
            "gender",
            "is_online",
            "rejection_reason",
            "rating_avg",
            "rating_count",
            "rating_breakdown",
            "performance",
            "experience_years",
            "qualification",
            "equipment_details",
            "residential_address",
            "latitude",
            "longitude",
            "landmark",
            "bio",
            "payout_bank",
            "commission_rate",
            "photo_url",
            "services",
            "zones",
            "schedules",
            "documents",
        ]

    def get_rating_breakdown(self, obj):
        from django.db.models import Count
        from apps.ratings.models import BookingRating

        counts = dict(BookingRating.objects.filter(
            rated_id=obj.user_id, rating_type="customer",
        ).order_by().values("rating").annotate(total=Count("pk")).values_list("rating", "total"))
        return [counts.get(stars, 0) for stars in range(1, 6)]

    def get_payout_bank(self, obj):
        return payout_banks.display(payout_banks.current_bank(obj))

    def get_services(self, obj):
        return WorkerServiceSerializer(
            obj.worker_services.select_related("service", "service__category"),
            many=True,
        ).data

    def get_zones(self, obj):
        area = obj.registered_area
        return [{"zone": area.pk, "zone_name": area.name}] if area else []

    def get_schedules(self, obj):
        return WorkerScheduleSerializer(
            obj.schedules.filter(is_active=True),
            many=True,
        ).data

    def get_documents(self, obj):
        return WorkerDocumentSerializer(obj.documents.all(), many=True).data

    def get_photo_url(self, obj):
        if obj.status != WorkerProfile.Status.APPROVED:
            return None
        photo = obj.documents.filter(
            doc_type=WorkerDocument.DocumentType.PHOTO,
            status=WorkerDocument.Status.VERIFIED,
        ).order_by("-created_at", "-id").first()
        if photo is None:
            return None
        try:
            return photo.file.url
        except Exception:
            return None


class WorkerProfileUpdateSerializer(serializers.ModelSerializer):
    name = serializers.CharField(source="user.name", required=False, allow_blank=False, max_length=150)

    class Meta:
        model = WorkerProfile
        fields = [
            "name",
            "experience_years",
            "bio",
            "qualification",
            "equipment_details",
            "residential_address",
            "latitude",
            "longitude",
            "landmark",
        ]

    def validate(self, attrs):
        from apps.core.coverage import valid_pin
        if "latitude" in attrs or "longitude" in attrs:
            if not valid_pin(attrs.get("latitude"), attrs.get("longitude")):
                raise serializers.ValidationError({"location": "Choose a valid registration pin."})
            if self.instance and self.instance.status == WorkerProfile.Status.APPROVED and (
                self.instance.latitude != attrs["latitude"] or self.instance.longitude != attrs["longitude"]
            ):
                raise serializers.ValidationError({"location": "Ask AIRway support to update your approved base pin."})
        return attrs

    def update(self, instance, validated_data):
        user_data = validated_data.pop("user", {})
        if "name" in user_data:
            instance.user.name = user_data["name"].strip()
            instance.user.save(update_fields=["name", "updated_at"])
        return super().update(instance, validated_data)


class WorkerDocumentSerializer(serializers.ModelSerializer):
    class Meta:
        model = WorkerDocument
        fields = ["id", "doc_type", "status", "created_at"]


class WorkerServiceSerializer(serializers.ModelSerializer):
    service_title = serializers.CharField(source="service.title", read_only=True)
    certification = serializers.SerializerMethodField()

    def get_certification(self, obj):
        from .quality import certification_summary
        return certification_summary(obj)

    class Meta:
        model = WorkerService
        fields = ["id", "service", "service_title", "capabilities", "capabilities_verified", "experience_years", "certification"]


class WorkerZoneSerializer(serializers.ModelSerializer):
    zone_name = serializers.CharField(source="zone.name", read_only=True)

    class Meta:
        model = WorkerZone
        fields = ["id", "zone", "zone_name"]


class WorkerZoneChangeRequestSerializer(serializers.ModelSerializer):
    zone_name = serializers.CharField(source="zone.name", read_only=True)
    status = serializers.CharField(read_only=True)
    action = serializers.ChoiceField(choices=WorkerZoneChangeRequest.Action.choices)

    class Meta:
        model = WorkerZoneChangeRequest
        fields = ["id", "zone", "zone_name", "action", "status", "worker_note", "admin_note", "requested_at", "reviewed_at"]
        read_only_fields = ["id", "zone_name", "status", "admin_note", "requested_at", "reviewed_at"]


class WorkerScheduleSerializer(serializers.ModelSerializer):
    weekday_display = serializers.CharField(source="get_weekday_display", read_only=True)

    class Meta:
        model = WorkerSchedule
        fields = ["id", "weekday", "weekday_display", "start_time", "end_time", "is_active"]

    def validate(self, attrs):
        start_time = attrs.get("start_time", getattr(self.instance, "start_time", None))
        end_time = attrs.get("end_time", getattr(self.instance, "end_time", None))
        if start_time is not None and end_time is not None and end_time <= start_time:
            raise serializers.ValidationError({
                "end_time": "End time must be after start time."
            })
        return attrs


class WorkerLeaveRequestSerializer(serializers.ModelSerializer):
    class Meta:
        model = WorkerLeave
        fields = ["start_at", "end_at", "reason"]

    def validate(self, attrs):
        if attrs.get("end_at") <= attrs.get("start_at"):
            raise serializers.ValidationError({"end_at": "End time must be after start time."})
        return attrs


class WorkerLeaveHistorySerializer(serializers.ModelSerializer):
    changed_by_name = serializers.CharField(source="changed_by.name", read_only=True, default=None)

    class Meta:
        from .models import WorkerLeaveHistory
        model = WorkerLeaveHistory
        fields = ["id", "from_status", "to_status", "changed_by_name", "note", "created_at"]


class WorkerLeaveSerializer(serializers.ModelSerializer):
    history = WorkerLeaveHistorySerializer(many=True, read_only=True)
    reviewed_by_name = serializers.CharField(source="reviewed_by.name", read_only=True, default=None)

    class Meta:
        model = WorkerLeave
        fields = [
            "id", "start_at", "end_at", "reason", "status",
            "reviewed_by_name", "reviewed_at", "admin_note", "history", "created_at",
        ]
        read_only_fields = fields


class WorkerJobStreakSerializer(serializers.ModelSerializer):
    class Meta:
        model = WorkerJobStreak
        fields = ["id", "jobs_completed", "bonus_amount", "awarded_at"]