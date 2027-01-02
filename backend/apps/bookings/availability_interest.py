"""Opt-in availability notifications, independent of orders and payments."""
import hashlib
import logging
from datetime import timedelta

from django.contrib.auth import get_user_model
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.throttling import UserRateThrottle
from rest_framework.views import APIView

from apps.accounts.models import Address
from apps.catalog.pricing import service_booking_ready
from apps.notifications.models import Notification
from apps.workers.eligibility import required_worker_gender_for_booking
from apps.catalog.audience import validate_beauty_audience

from .models import AvailabilityInterest as Interest
from .serializers import BookingAvailabilitySerializer
from .services import check_service_available, check_slot_availability, SlotConflictError, ServiceUnavailableError

logger = logging.getLogger(__name__)


class InterestThrottle(UserRateThrottle):
    scope = "availability_interest"
    rate = "20/hour"


def public(row):
    return {
        "id": row.pk, "service_id": row.service_id, "variant_id": row.variant_id,
        "address_id": row.address_id, "scheduled_at": row.scheduled_at,
        "drop_scheduled_at": row.drop_scheduled_at, "state": row.state,
    }


class AvailabilityInterestView(APIView):
    permission_classes = [IsAuthenticated]
    throttle_classes = [InterestThrottle]

    def get(self, request):
        return Response([public(row) for row in Interest.objects.filter(
            customer=request.user, scheduled_at__gt=timezone.now(),
            state__in=(Interest.State.WAITING, Interest.State.NOTIFIED),
        ).order_by("scheduled_at")[:50]])

    @transaction.atomic
    def post(self, request):
        serializer = BookingAvailabilitySerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data
        service, variant = data["service_obj"], data["variant"]
        address = get_object_or_404(Address, pk=data["address_id"], user=request.user, deleted_at__isnull=True)
        start, drop = data["scheduled_at"], data.get("drop_scheduled_at")
        if start > timezone.now() + timedelta(days=90) or data.get("exclude_booking_id"):
            return Response({"detail": "Choose a new service time within 90 days."}, status=400)
        if drop and (drop <= start or drop > start + timedelta(days=1)):
            return Response({"detail": "Choose a valid drop-off time."}, status=400)
        if data["booking_mode"] != "pickup_drop" and drop:
            return Response({"detail": "Drop-off time is not applicable."}, status=400)
        if not service_booking_ready(service, variant):
            return Response({"detail": "This service is not ready for booking."}, status=400)
        try:
            validate_beauty_audience(service, data["category_answers"])
            gender = required_worker_gender_for_booking(service, data["category_answers"]) or ""
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=400)
        if variant and any(data["category_answers"].get(k) != v for k, v in (variant.attributes or {}).items()):
            return Response({"detail": "Choose a package matching your service preferences."}, status=400)
        get_user_model().objects.select_for_update().get(pk=request.user.pk)
        signature = hashlib.sha256(str((service.pk, variant.pk if variant else None,
                                        address.pk, start.isoformat(), drop.isoformat() if drop else None,
                                        data["quantity"], gender)).encode()).hexdigest()
        existing = Interest.objects.filter(customer=request.user, signature=signature).first()
        if existing and existing.state in (Interest.State.WAITING, Interest.State.NOTIFIED):
            return Response(public(existing))
        if Interest.objects.filter(customer=request.user, state=Interest.State.WAITING,
                                   scheduled_at__gt=timezone.now()).count() >= 10:
            return Response({"detail": "Cancel an existing availability alert before creating another."}, status=400)
        row, _ = Interest.objects.update_or_create(
            customer=request.user, signature=signature,
            defaults={"service": service, "variant": variant, "address": address, "scheduled_at": start,
                      "drop_scheduled_at": drop, "quantity": data["quantity"], "required_gender": gender,
                      "state": Interest.State.WAITING, "next_check_at": timezone.now()},
        )
        return Response(public(row), status=201)


class AvailabilityInterestDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def delete(self, request, interest_id):
        row = get_object_or_404(Interest, pk=interest_id, customer=request.user)
        Interest.objects.filter(pk=row.pk, state__in=(Interest.State.WAITING, Interest.State.NOTIFIED)).update(
            state=Interest.State.CANCELLED, updated_at=timezone.now(),
        )
        return Response(status=204)


@transaction.atomic
def check_interest(pk):
    now = timezone.now()
    row = Interest.objects.select_for_update(of=("self",)).select_related(
        "customer", "address", "service", "variant",
    ).filter(pk=pk, state=Interest.State.WAITING).first()
    if not row:
        return
    if (row.scheduled_at <= now or not row.customer.is_active or row.address.deleted_at
            or row.address.user_id != row.customer_id):
        row.state = Interest.State.EXPIRED
    else:
        duration = (row.variant.duration_minutes if row.variant_id and row.variant.duration_minutes
                    else row.service.duration_minutes) or 60
        duration *= 1 if row.service.pricing_type == "per_unit" else row.quantity
        try:
            check_service_available(row.service, address=row.address)
            if not service_booking_ready(row.service, row.variant):
                raise ServiceUnavailableError("Pricing currently unavailable")
            check_slot_availability(
                row.service, row.scheduled_at, duration, row.service.booking_mode,
                drop_scheduled_at=row.drop_scheduled_at, address=row.address,
                worker_capacity=True, required_gender=row.required_gender or None,
                required_tasks=row.variant.included_tasks if row.variant_id else [],
            )
            from .services import has_eligible_worker_for_slot
            if not has_eligible_worker_for_slot(
                row.service, row.address, row.scheduled_at, duration,
                required_gender=row.required_gender or None, required_tasks=row.variant.included_tasks if row.variant_id else [],
                drop_scheduled_at=row.drop_scheduled_at, exclude_customer_id=row.customer_id,
            ):
                raise SlotConflictError("No current eligible professional")
        except (SlotConflictError, ServiceUnavailableError):
            row.next_check_at = now + timedelta(minutes=15)
        else:
            row.state = Interest.State.NOTIFIED
            slot = timezone.localtime(row.scheduled_at).strftime("%d %b, %I:%M %p")
            notice = Notification.objects.create(
                user=row.customer, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                title="A requested time may be available",
                body=f"{row.service.title} · {slot}. Open AIRway to check current availability and book. No slot has been reserved.",
                data={"notification_kind": "availability_interest", "service_id": row.service_id,
                      "interest_id": row.pk},
            )
            from apps.notifications.service import send_push_notification
            transaction.on_commit(lambda: send_push_notification(row.customer, notice.title, notice.body, data=notice.data), robust=True)
    row.save(update_fields=["state", "next_check_at", "updated_at"])


def process_interests():
    now = timezone.now()
    Interest.objects.filter(state=Interest.State.WAITING, scheduled_at__lte=now).update(state=Interest.State.EXPIRED, updated_at=now)
    ids = Interest.objects.filter(state=Interest.State.WAITING, next_check_at__lte=now).order_by("next_check_at", "pk").values_list("pk", flat=True)[:100]
    for pk in ids:
        try:
            check_interest(pk)
        except Exception:
            logger.exception("Availability interest %s could not be checked", pk)
            Interest.objects.filter(pk=pk, state=Interest.State.WAITING).update(next_check_at=now + timedelta(minutes=15))
