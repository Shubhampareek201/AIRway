from rest_framework import serializers
from .models import Notification


class NotificationSerializer(serializers.ModelSerializer):
    type_display = serializers.CharField(source="get_type_display", read_only=True)
    channel_display = serializers.CharField(source="get_channel_display", read_only=True)

    class Meta:
        model = Notification
        fields = [
            "id", "type", "type_display", "title", "body",
            "channel", "channel_display", "is_read", "read_at",
            "created_at", "data"
        ]
        read_only_fields = ["data", "read_at", "created_at"]

    def to_representation(self, instance):
        result = super().to_representation(instance)
        # Only the authenticated live visit/order endpoint can show a valid OTP.
        data = dict(instance.data or {})
        if data.get("purpose") in ("service_completion_otp", "service_start_otp"):
            data.pop("completion_code", None)
            data.pop("service_start_code", None)
            result["data"] = data
            if data.get("retired"):
                result["title"] = "Past visit code"
                result["body"] = "This code is no longer valid. Open your booking for the latest status."
            else:
                result["body"] = "Open AIRway Home to see the current visit. Share a code only at the right stage."
        return result
