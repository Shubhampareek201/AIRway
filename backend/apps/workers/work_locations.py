"""A proposed pin never participates in dispatch before staff approval."""
from django.db import transaction
from django.utils import timezone
from rest_framework import serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.core.coverage import valid_pin, worker_in_range
from .models import WorkerProfile, WorkLocationRequest


class LocationRequestSerializer(serializers.ModelSerializer):
    class Meta:
        model = WorkLocationRequest
        fields = ("id", "latitude", "longitude", "address", "landmark", "status", "admin_note", "created_at", "reviewed_at")
        read_only_fields = ("id", "status", "admin_note", "created_at", "reviewed_at")

    def validate(self, data):
        if not valid_pin(data["latitude"], data["longitude"]):
            raise serializers.ValidationError({"pin": "Choose a valid work pin."})
        return data


def location_summary(worker):
    latest = worker.location_requests.first()
    area = worker.registered_area
    return {
        "latitude": str(worker.latitude) if worker.latitude is not None else None,
        "longitude": str(worker.longitude) if worker.longitude is not None else None,
        "address": worker.residential_address,
        "area": area.name if area else None,
        "request": LocationRequestSerializer(latest).data if latest else None,
    }


class WorkLocationView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        worker = WorkerProfile.objects.filter(user=request.user, status=WorkerProfile.Status.APPROVED).first()
        if not worker:
            return Response({"detail": "Approved worker profile required."}, status=403)
        return Response(location_summary(worker))

    @transaction.atomic
    def post(self, request):
        worker = WorkerProfile.objects.select_for_update().filter(
            user=request.user, status=WorkerProfile.Status.APPROVED,
        ).first()
        if not worker:
            return Response({"detail": "Approved worker profile required."}, status=403)
        form = LocationRequestSerializer(data=request.data)
        form.is_valid(raise_exception=True)
        pin = form.validated_data
        if worker.location_requests.filter(status=WorkLocationRequest.Status.PENDING).exists():
            return Response({"code": "pending"}, status=409)
        if (worker.latitude, worker.longitude) == (pin["latitude"], pin["longitude"]):
            return Response({"code": "unchanged"}, status=400)
        form.save(worker=worker, previous_latitude=worker.latitude, previous_longitude=worker.longitude)
        return Response(location_summary(worker), status=201)


@transaction.atomic
def withdraw_distant_offers(worker_id):
    from apps.bookings.models import WorkerOffer

    pending = WorkerOffer.objects.select_for_update(of=("self",)).filter(
        worker_id=worker_id, status=WorkerOffer.Status.PENDING,
    ).select_related("booking__address", "worker").order_by("pk")
    distant = [o.pk for o in pending if not worker_in_range(o.worker, o.booking.address)]
    if distant:
        now = timezone.now()
        WorkerOffer.objects.filter(pk__in=distant, status=WorkerOffer.Status.PENDING).update(
            status=WorkerOffer.Status.WITHDRAWN, responded_at=now, updated_at=now,
        )
