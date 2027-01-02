"""One-shot, explicitly requested reminders. No marketing subscription by default."""
from datetime import timedelta
import logging

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.payments.stage_rules import completion_verified
from .models import Booking, ServiceRepeatReminder as Reminder

logger = logging.getLogger(__name__)
INTERVALS = (30, 60, 90)


def public_reminder(booking):
    reminder = getattr(booking, "repeat_reminder", None)
    return {"state": reminder.state, "due_at": reminder.due_at} if reminder else None


class RepeatReminderView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, booking_id):
        booking = get_object_or_404(Booking, pk=booking_id, customer=request.user)
        return Response(public_reminder(booking))

    @transaction.atomic
    def post(self, request, booking_id):
        booking = get_object_or_404(Booking.objects.select_for_update(), pk=booking_id, customer=request.user)
        days = request.data.get("days")
        if type(days) is not int or days not in INTERVALS:
            return Response({"detail": "Choose 30, 60 or 90 days."}, status=400)
        if booking.status != Booking.Status.COMPLETED or not completion_verified(booking) or hasattr(booking, "rework_source"):
            return Response({"detail": "Only verified completed paid-service visits qualify."}, status=409)
        visit = getattr(booking, "recurring_wash_visit", None)
        if visit and visit.plan.status in (visit.plan.Status.ACTIVE, visit.plan.Status.PAUSED, visit.plan.Status.PAID_PENDING_SETUP):
            return Response({"detail": "Your recurring plan already schedules upcoming services."}, status=409)
        reminder, _ = Reminder.objects.update_or_create(
            booking=booking, defaults={"state": Reminder.State.WAITING, "due_at": timezone.now() + timedelta(days=days)},
        )
        return Response({"state": reminder.state, "due_at": reminder.due_at}, status=201)

    @transaction.atomic
    def delete(self, request, booking_id):
        booking = get_object_or_404(Booking.objects.select_for_update(), pk=booking_id, customer=request.user)
        Reminder.objects.filter(booking=booking, state=Reminder.State.WAITING).update(
            state=Reminder.State.CANCELLED, updated_at=timezone.now())
        return Response(status=204)


@transaction.atomic
def process_one(booking_id):
    from .follow_up import customer_notice
    booking = Booking.objects.select_for_update().get(pk=booking_id)
    reminder = Reminder.objects.select_for_update().filter(booking=booking, state=Reminder.State.WAITING,
                                                           due_at__lte=timezone.now()).first()
    if not reminder:
        return
    # Never remind someone whose service has already been repeated, refunded,
    # cancelled or whose account is no longer active.
    visit = getattr(booking, "recurring_wash_visit", None)
    inactive = (not booking.customer.is_active or booking.status != Booking.Status.COMPLETED
                or booking.payment_refunds.exclude(status="failed").exists()
                or bool(visit and visit.plan.status in (visit.plan.Status.ACTIVE, visit.plan.Status.PAUSED, visit.plan.Status.PAID_PENDING_SETUP))
                or Booking.objects.filter(customer=booking.customer, service=booking.service,
                                          created_at__gt=booking.created_at).exclude(status=Booking.Status.CANCELLED).exists())
    reminder.state = Reminder.State.CANCELLED if inactive else Reminder.State.SENT
    reminder.save(update_fields=["state", "updated_at"])
    if not inactive:
        item = getattr(booking, "order_item", None)
        customer_notice(booking, item.order if item else None, "repeat_service_reminder",
                        "Your requested service reminder", f"You asked to be reminded about {booking.service.title}. Open your booking to review current availability and prices. No booking or charge was made.")


def process_due():
    ids = Reminder.objects.filter(state=Reminder.State.WAITING, due_at__lte=timezone.now()).order_by("due_at", "pk").values_list("booking_id", flat=True)[:100]
    for pk in list(ids):
        try:
            process_one(pk)
        except Exception:
            logger.exception("Repeat reminder failed for booking #%s", pk)
