from decimal import Decimal
from io import StringIO
from unittest.mock import patch

from django.core.management import call_command, CommandError
from django.test import TestCase
from rest_framework.test import APIClient

from apps.bookings.models import Booking, BookingAssignment, CartItem, CustomerCart, Order, WorkerOffer
from apps.bookings.testing import cover_services, visit_at_eleven
from apps.bookings.tests import BookingAPITestMixin
from apps.catalog.models import Service
from apps.notifications.models import Notification
from apps.payments.verify_view import _process_verified_payment
from apps.payments.views import create_or_get_order_payment
from apps.workers.models import WorkerEarning


class InspectionOfferTests(BookingAPITestMixin, TestCase):
    def setUp(self):
        self.customer = self._create_user()
        self.client = APIClient()
        self.client.force_authenticate(user=self.customer)
        self.cart = CustomerCart.objects.create(
            customer=self.customer, address=self._create_address(self.customer)
        )
        self.category = self._create_category()
        self.service = self._create_service(self.category, "Loose Connection")
        self.service.booking_mode = Service.BookingMode.INSPECTION
        self.service.pricing_type = Service.PricingType.QUOTE
        self.service.visit_fee = Decimal("149.00")
        self.service.visit_fee_worker_payout = Decimal("111.75")
        self.service.save()
        self.worker = cover_services(self.service)
        self.worker_client = APIClient()
        self.worker_client.force_authenticate(user=self.worker.user)
        self.items = [CartItem.objects.create(cart=self.cart, service=self.service, quantity=1)]

    def add_fixed_items(self):
        for title, price, pay in [("Plug Point", 299, "224.25"), ("Switchboard", 149, "111.75")]:
            service = self._create_service(self.category, title)
            cover_services(service)
            variant = self._create_variant(service, price=price)
            variant.worker_payout = Decimal(pay)
            variant.save()
            self.items.append(CartItem.objects.create(
                cart=self.cart, service=service, variant=variant, quantity=1
            ))

    def pay_advance(self):
        slot = visit_at_eleven().isoformat()
        checkout = self.client.post("/api/v1/bookings/cart/checkout/", {
            "schedule_mode": "same_appointment",
            "items": [{"cart_item_id": i.pk, "scheduled_at": slot} for i in self.items],
        }, format="json")
        self.assertEqual(checkout.status_code, 201, checkout.data)
        self.assertNotIn("worker_payout", str(checkout.data))
        order = Order.objects.get(pk=checkout.data["order_id"])
        with patch("apps.payments.views.client.order.create", return_value={"id": "order_mixed"}):
            payment, gateway_id, _ = create_or_get_order_payment(order, self.customer)
        response = _process_verified_payment(payment, "pay_mixed", gateway_id, self.customer, "test")
        self.assertEqual(response.status_code, 200, response.data)
        self.inspection = Booking.objects.get(order_item__order=order, service=self.service)
        self.offer = WorkerOffer.objects.get(worker=self.worker, appointment_group__order=order)
        self.notice = Notification.objects.get(
            user=self.worker.user, type=Notification.Type.WORKER_OFFER, data__offer_id=self.offer.pk,
        )
        return order

    def assert_pay(self, expected):
        self.notice.refresh_from_db()
        self.assertEqual(self.notice.data["worker_payout"], expected)
        response = self.worker_client.get(f"/api/v1/workers/offers/{self.offer.pk}/")
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["worker_payout"], expected)
        self.assertEqual(response.data["can_accept"], expected is not None)

    def test_mixed_visit_pays_inspection_and_both_fixed_services(self):
        self.add_fixed_items()
        with patch("apps.notifications.service.send_push_notification") as push:
            with self.captureOnCommitCallbacks(execute=True):
                self.pay_advance()
        alerts = [call for call in push.call_args_list if call.kwargs.get("channel_id") == "airway_job_alerts"]
        self.assertEqual(len(alerts), 1)
        self.assertEqual(alerts[0].kwargs["data"]["worker_payout"], "447.75")
        self.assert_pay("447.75")
        accepted = self.worker_client.post(f"/api/v1/workers/offers/{self.offer.pk}/accept/")
        self.assertEqual(accepted.status_code, 200, accepted.data)
        self.assertEqual(BookingAssignment.objects.filter(worker=self.worker).count(), 3)
        self.assertEqual(sum(WorkerEarning.objects.filter(worker=self.worker).values_list(
            "net_amount", flat=True
        )), Decimal("447.75"))

    def test_inspection_only_counts_visit_once_without_commission(self):
        self.pay_advance()
        self.assertIsNone(self.worker.commission_rate)
        self.assert_pay("111.75")

    def test_missing_visit_rate_never_quotes_only_the_fixed_jobs(self):
        self.add_fixed_items()
        self.service.visit_fee_worker_payout = Decimal("0.00")
        self.service.save()
        self.pay_advance()
        self.assert_pay(None)

    def simulate_old_checkout(self):
        self.add_fixed_items()
        order = self.pay_advance()
        self.inspection.worker_payout_snapshot = {}
        self.inspection.save(update_fields=["worker_payout_snapshot"])
        self.notice.data.update(worker_payout=None, eligible_reward_jobs=0)
        self.notice.save(update_fields=["data"])
        self.assert_pay(None)
        return order

    def repair(self, order, apply=True, expected="447.75"):
        call_command(
            "repair_inspection_offer", order=order.pk, group=self.offer.appointment_group_id,
            apply=apply, expected_total=expected, stdout=StringIO(),
        )
        self.inspection.refresh_from_db()

    def test_repair_only_restores_original_payout_on_paid_open_visit(self):
        order = self.simulate_old_checkout()
        self.service.visit_fee_worker_payout = Decimal("200.00")
        self.service.save()
        original = order.total_amount, order.metadata, list(order.payments.values("pk", "amount", "status"))
        self.repair(order, apply=False)
        self.assert_pay(None)
        with self.assertRaises(CommandError):
            self.repair(order, expected="336.00")
        self.assert_pay(None)
        with self.captureOnCommitCallbacks() as callbacks:
            self.repair(order)
            self.repair(order)
        self.assertFalse(callbacks)
        self.assertEqual(self.inspection.worker_payout_snapshot["total"], "111.75")
        self.assert_pay("447.75")
        self.assertEqual(WorkerOffer.objects.count(), 1)
        self.assertEqual(Notification.objects.filter(type=Notification.Type.WORKER_OFFER).count(), 1)
        self.assertFalse(WorkerEarning.objects.exists())
        order.refresh_from_db()
        self.assertEqual(original, (
            order.total_amount, order.metadata, list(order.payments.values("pk", "amount", "status")),
        ))

    def test_repair_rolls_back_on_conflicting_notification(self):
        order = self.simulate_old_checkout()
        self.notice.data["worker_payout"] = "500.00"
        self.notice.save(update_fields=["data"])
        with self.assertRaises(CommandError):
            self.repair(order)
        self.inspection.refresh_from_db()
        self.assertEqual(self.inspection.worker_payout_snapshot, {})

    def test_repair_cannot_reopen_expired_offers(self):
        order = self.simulate_old_checkout()
        self.offer.status = WorkerOffer.Status.EXPIRED
        self.offer.save(update_fields=["status"])
        with self.assertRaises(CommandError):
            self.repair(order)
        self.inspection.refresh_from_db()
        self.assertEqual(self.inspection.worker_payout_snapshot, {})
