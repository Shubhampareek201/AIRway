from django.db import transaction
from django.utils import timezone
from rest_framework import viewsets, permissions, status
from rest_framework.decorators import action
from rest_framework.response import Response

from .models import Notification


class NotificationViewSet(viewsets.ModelViewSet):
    """
    Notification API endpoints.
    Users can list their notifications and mark them as read.
    """
    permission_classes = [permissions.IsAuthenticated]

    def get_queryset(self):
        # Dispatch search/progress is already visible in the customer's booking
        # journey. Hide legacy copies from both inbox and unread-count APIs.
        from django.db.models import CharField, Q
        from django.db.models.fields.json import KT
        from django.db.models.functions import Cast
        from apps.bookings.models import WorkerOffer

        active = WorkerOffer.objects.filter(
            worker__user=self.request.user, status=WorkerOffer.Status.PENDING,
            booking__scheduled_at__gt=timezone.now(),
        ).annotate(key=Cast("pk", output_field=CharField())).values("key")
        return Notification.objects.filter(user=self.request.user).alias(
            offer_key=KT("data__offer_id"),
        ).filter(
            ~Q(type=Notification.Type.WORKER_OFFER) | Q(offer_key__in=active),
        ).exclude(data__has_key="inbox_removed").exclude(
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="We're still finding your professional",
        )

    @transaction.atomic
    def perform_destroy(self, instance):
        # Removing an inbox row must not invalidate a code during an active visit.
        if instance.data.get("purpose") in ("service_start_otp", "service_completion_otp"):
            instance = self.get_queryset().select_for_update().filter(pk=instance.pk).first()
            if not instance:
                return
            instance.data = {**instance.data, "inbox_removed": True}
            instance.is_read = True
            instance.read_at = timezone.now()
            instance.save(update_fields=["data", "is_read", "read_at"])
        else:
            super().perform_destroy(instance)

    def get_serializer_class(self):
        from .serializers import NotificationSerializer as NS
        return NS

    @action(detail=False, methods=["get"], url_path="unread-count")
    def unread_count(self, request):
        """Return the authenticated user's unread notification count."""
        count = self.get_queryset().filter(is_read=False).count()
        return Response({"unread_count": count})

    @action(detail=True, methods=["post"], url_path="mark-read")
    def mark_read(self, request, pk=None):
        """Mark a notification as read."""
        notification = self.get_object()
        if notification.user != request.user:
            return Response(
                {"detail": "Cannot mark another user's notification as read."},
                status=status.HTTP_403_FORBIDDEN
            )

        self.get_queryset().filter(pk=notification.pk, is_read=False).update(
            is_read=True, read_at=timezone.now(),
        )
        return Response({"detail": "Notification marked as read.", "is_read": True})

    @action(detail=False, methods=["post"], url_path="mark-all-read")
    def mark_all_read(self, request, pk=None):
        """Mark all unread notifications as read."""
        notifications = self.get_queryset().filter(is_read=False)
        count = notifications.update(is_read=True, read_at=timezone.now())

        return Response({
            "detail": f"{count} notifications marked as read.",
            "count": count
        })
