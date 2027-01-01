"""Recover a missing cart inspection snapshot from the original booking record."""
from decimal import Decimal, InvalidOperation

from django.core.management.base import BaseCommand, CommandError
from django.db import transaction
from django.utils import timezone

from apps.bookings.dispatcher import DispatcherService
from apps.bookings.models import AppointmentGroup, Booking, BookingAssignment, Order, WorkerOffer
from apps.bookings.serializers import WorkerOfferSerializer
from apps.notifications.models import Notification
from apps.workers.models import WorkerEarning


def original_visit(booking):
    # Before cart checkout adjusted add-on quantities the serializer saved
    # the original visit pay. Never reconstruct it from today's catalogue.
    initial = booking.history.filter(history_type="+").first()
    if (not initial or initial.service_id != booking.service_id
            or initial.booking_mode != booking.booking_mode
            or initial.variant_id or booking.variant_id or booking.booking_addons.exists()
            or initial.pricing_snapshot.get("addons") or booking.pricing_snapshot.get("addons")
            or initial.pricing_snapshot.get("visit_fee") != booking.pricing_snapshot.get("visit_fee")):
        raise CommandError(f"Booking {booking.pk} needs manual verification of its original terms.")
    return initial.worker_payout_snapshot


def fixed_total(snapshot, booking_id):
    try:
        value = Decimal(str(snapshot.get("total")))
        if (snapshot.get("pricing_model") == "fixed_service_payout_v1"
                and snapshot.get("configured") is True and snapshot.get("currency") == "INR"
                and value.is_finite() and value > 0 and value == value.quantize(Decimal("0.01"))):
            return value
    except (InvalidOperation, AttributeError):
        pass
    raise CommandError(f"Booking {booking_id} has no verified fixed payout. No changes made.")


class Command(BaseCommand):
    help = "Preview or restore missing visit pay for one open appointment and its in-app offers."

    def add_arguments(self, parser):
        parser.add_argument("--order", type=int, required=True)
        parser.add_argument("--group", type=int, required=True)
        parser.add_argument("--apply", action="store_true")
        parser.add_argument("--expected-total", help="Required with --apply, in rupees.")

    @transaction.atomic
    def handle(self, *args, **options):
        order = Order.objects.select_for_update().filter(
            pk=options["order"], status=Order.Status.AWAITING_ASSIGNMENT,
        ).first()
        if not order or not DispatcherService.has_verified_worker_payment(order=order):
            raise CommandError("Expected a paid order still waiting for assignment.")
        group = AppointmentGroup.objects.select_for_update().filter(
            pk=options["group"], order=order, scheduled_at__gt=timezone.now(),
        ).first()
        if not group:
            raise CommandError("No upcoming appointment matching that order and group.")
        offers = list(group.worker_offers.select_for_update().filter(status=WorkerOffer.Status.PENDING))
        rows = list(group.bookings.select_for_update().order_by("pk"))
        if (not offers or not rows
                or any(b.status not in (Booking.Status.PENDING, Booking.Status.CONFIRMED)
                       or b.order_item.order_id != order.pk for b in rows)
                or BookingAssignment.objects.filter(booking__in=rows).exists()
                or WorkerEarning.objects.filter(booking__in=rows).exists()):
            raise CommandError("Only unassigned visits with open offers can be repaired.")

        restore = []
        total = Decimal("0.00")
        for booking in rows:
            if booking.booking_mode == Booking.BookingMode.INSPECTION and booking.worker_payout_snapshot == {}:
                booking.worker_payout_snapshot = original_visit(booking)
                restore.append(booking)
            total += fixed_total(booking.worker_payout_snapshot, booking.pk)
        self.stdout.write(f"Order {order.pk}, group {group.pk}: INR {total:.2f} for {len(rows)} services.")
        if not restore:
            self.stdout.write("No missing inspection snapshot. Nothing changed.")
            return
        if not options["apply"]:
            self.stdout.write("Preview only. No changes made.")
            return
        if options["expected_total"] != f"{total:.2f}":
            raise CommandError("Confirm the exact total with --expected-total before applying.")

        preview = WorkerOfferSerializer()
        if any(preview.get_worker_payout(offer) is not None for offer in offers):
            raise CommandError("An existing offer already has a price. Review it manually.")
        for booking in restore:
            booking._change_reason = "Restore original inspection payout lost during cart checkout"
            booking.save(update_fields=["worker_payout_snapshot", "updated_at"])

        # Refresh the same inbox entries without resending a push or reopening offers.
        for offer in offers:
            pay = preview.get_worker_payout(offer)
            if pay != f"{total:.2f}":
                raise CommandError("Offer total mismatch. Rolled back.")
            for notice in Notification.objects.select_for_update().filter(
                user=offer.worker.user, type=Notification.Type.WORKER_OFFER, data__offer_id=offer.pk,
            ):
                if notice.data.get("worker_payout") not in (None, "", pay):
                    raise CommandError("The inbox already quotes a different amount. Rolled back.")
                notice.data.update(worker_payout=pay, eligible_reward_jobs=preview.get_eligible_reward_jobs(offer))
                notice.save(update_fields=["data", "updated_at"])
        self.stdout.write(f"Restored {len(restore)} visit payout(s). Refreshed {len(offers)} open offer(s).")
