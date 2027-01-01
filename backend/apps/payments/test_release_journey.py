"""Cross-domain journeys on a disposable DB. All provider calls are mocked."""
import hashlib
import hmac
import tempfile
from io import StringIO
from pathlib import Path
from datetime import datetime, timedelta
from decimal import Decimal
from unittest.mock import patch
from zoneinfo import ZoneInfo

from django.conf import settings
from django.core.files.uploadedfile import SimpleUploadedFile
from django.core.management import call_command, CommandError
from django.db import connection
from django.test import TestCase, override_settings
from django.test.utils import CaptureQueriesContext
from rest_framework.test import APIClient

from apps.bookings.cancellation import applicable_percent, current_terms
from apps.bookings.models import (
    AppointmentGroup, Booking, BookingAssignment, CartItem, CustomerCart, Order, OrderItem, WorkerOffer,
)
from apps.bookings.test_work_evidence import evidence_jpeg
from apps.bookings.testing import cover_services, visit_at_eleven
from apps.bookings.tests import BookingAPITestMixin
from apps.payments.models import Payment, PaymentRefund
from apps.ratings.models import BookingRating
from apps.workers.models import WorkerEarning


class JourneyFixture(BookingAPITestMixin):
    def setUp(self):
        super().setUp()
        self.customer = self._create_user()
        self.address = self._create_address(self.customer)
        self.service = self._create_service(self._create_category())
        self.worker = cover_services(self.service)
        self.worker.user.set_password("password123")
        self.worker.user.save()
        self.buyer = self.login(self.customer)
        self.pro = self.login(self.worker.user)
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.enterContext(override_settings(PRIVATE_UPLOAD_ROOT=root.name))
        self.gateway = self.enterContext(patch("razorpay.Client")).return_value
        self.create_order = self.enterContext(patch("apps.payments.views.client.order.create"))

    def login(self, user):
        api = APIClient()
        response = api.post("/api/v1/auth/login/", {
            "phone": user.phone, "password": "password123",
        }, format="json")
        self.assertEqual(response.status_code, 200)
        api.credentials(HTTP_AUTHORIZATION="Bearer " + response.data["access"])
        return api

    def checkout(self):
        cart = CustomerCart.objects.create(customer=self.customer, address=self.address)
        row = CartItem.objects.create(cart=cart, service=self.service,
                                      variant=self._create_variant(self.service), quantity=1)
        payload = {"items": [{"cart_item_id": row.pk, "scheduled_at": visit_at_eleven().isoformat()}]}
        path = "/api/v1/bookings/cart/checkout/"
        response = self.buyer.post(path, payload, format="json")
        self.assertEqual(response.status_code, 201)
        self.assertIn(self.buyer.post(path, payload, format="json").status_code, (400, 404, 409))
        self.assertFalse(WorkerOffer.objects.exists())
        self.order = Order.objects.get(customer=self.customer)
        self.booking = self.order.items.get().booking
        self.assertEqual(self.order.total_amount, Decimal("590.00"))

    def online(self, stage, due, **provider):
        amount = due
        oid, pid = "order_" + stage, "pay_" + stage
        self.create_order.return_value = {"id": oid}
        params = {"order_id": self.order.pk, "stage": stage, "expected_amount": amount}
        if stage == "balance":
            params["appointment_group_id"] = self.booking.appointment_group_id
        made = self.buyer.post("/api/v1/payments/create-order/", params, format="json")
        self.assertEqual(made.status_code, 200, made.data.get("detail"))
        self.assertEqual(made.data["stage_amount"], amount)
        self.gateway.payment.fetch.return_value = {
            "id": pid, "order_id": oid, "status": "captured", "captured": True,
            "amount": int(Decimal(amount) * 100), "currency": "INR", "amount_refunded": 0, **provider,
        }
        mac = hmac.new(settings.RAZORPAY_KEY_SECRET.encode(), f"{oid}|{pid}".encode(), hashlib.sha256)
        values = {"razorpay_order_id": oid, "razorpay_payment_id": pid, "razorpay_signature": mac.hexdigest()}
        self.callback = values
        response = self.buyer.post("/api/v1/payments/verify/", values, format="json")
        if provider:
            return response
        self.assertEqual(response.status_code, 200, response.data.get("detail"))
        self.assertEqual(self.buyer.post("/api/v1/payments/verify/", values, format="json").status_code, 200)
        payment = self.order.payments.get(stage=stage)
        self.assertEqual((payment.customer_id, payment.status, payment.amount, payment.razorpay_payment_id),
                         (self.customer.pk, "paid", Decimal(amount), pid))
        self.assertIsNotNone(payment.paid_at)

    def complete_service(self):
        self.checkout()
        self.online("advance", "177.00")
        offer = WorkerOffer.objects.get()
        self.assertEqual(self.pro.get("/api/v1/workers/offers/").data["results"][0]["worker_payout"], "300.00")
        accept = f"/api/v1/workers/offers/{offer.pk}/accept/"
        self.assertEqual(self.pro.post(accept).status_code, 200)
        self.assertIn(self.pro.post(accept).status_code, (400, 409))
        assignment = BookingAssignment.objects.get()
        job = f"/api/v1/workers/jobs/{assignment.pk}/"
        self.cash = job + "cash-received/"
        self.assertEqual(self.pro.post(self.cash, {"expected_amount": "413.00"}).status_code, 409)
        self.assertEqual(self.pro.post(job + "arrived/").status_code, 200)
        url = f"/api/v1/bookings/{self.booking.pk}/"
        start = self.buyer.post(url + "service-start-otp/")
        self.assertEqual(start.status_code, 200)
        self.assertEqual(self.pro.post(url + "start/", {"start_otp": start.data["code"]}).status_code, 200)
        for stage in ("before", "after"):
            evidence = self.pro.post(job + "evidence/", {
                "stage": stage, "capture_source": "camera",
                "photo": SimpleUploadedFile("work.jpg", evidence_jpeg(), content_type="image/jpeg"),
            }, format="multipart")
            self.assertEqual(evidence.status_code, 201)
        self.assertTrue(self.pro.post(job + "complete/").data["otp_required"])
        self.assertFalse(self.summary()["ready_for_balance"])
        visit = self.buyer.get("/api/v1/bookings/home-visits/").data["visits"][0]
        done = self.pro.post(job + "complete/", {"otp": visit["completion_otp"]["code"]})
        self.assertEqual(done.status_code, 200)
        self.assertTrue(self.summary()["ready_for_balance"])
        self.assertEqual(self.summary()["balance_due"], "413.00")

    def summary(self):
        response = self.buyer.get(f"/api/v1/bookings/orders/{self.order.pk}/")
        self.assertEqual(response.status_code, 200)
        return response.data


class ReleaseJourneyTests(JourneyFixture, TestCase):
    def test_verified_online_order_through_review(self):
        self.complete_service()
        self.online("balance", "413.00")
        self.assertTrue(self.summary()["money"]["fully_paid"])
        self.assertEqual(self.order.payments.count(), 2)
        self.assertEqual(WorkerEarning.objects.get().net_amount, Decimal("300.00"))
        path = f"/api/v1/ratings/{self.booking.pk}/rating/"
        data = {"rating_type": "customer", "rating": 5}
        self.assertEqual(self.buyer.post(path, data).status_code, 201)
        self.assertEqual(self.buyer.post(path, data).status_code, 409)
        self.assertEqual(BookingRating.objects.get().rated_id, self.worker.user_id)

    def test_cash_requires_customer_confirmation_and_replays_once(self):
        self.complete_service()
        report = self.pro.post(self.cash, {"expected_amount": "413.00"})
        self.assertEqual(report.status_code, 202)
        self.assertFalse(self.summary()["money"]["fully_paid"])
        receipt = report.data["receipt"]["id"]
        self.assertEqual(self.pro.post(self.cash, {"expected_amount": "413.00"}).data["receipt"]["id"], receipt)
        path = f"/api/v1/payments/orders/{self.order.pk}/cash/{receipt}/"
        for _ in range(2):
            response = self.buyer.post(path, {"decision": "confirmed", "expected_amount": "413.00"})
            self.assertEqual(response.status_code, 200)
        self.assertTrue(self.summary()["money"]["fully_paid"])
        self.assertEqual(self.order.payments.get(method="cod").amount, Decimal("413.00"))
        call_command("reconcile_order", order=self.order.pk, stdout=StringIO())

    def test_unrelated_gateway_reference_is_not_settled(self):
        self.checkout()
        response = self.online("advance", "177.00", id="pay_other")
        self.assertIn(response.status_code, (400, 409, 502))
        self.assertEqual(Payment.objects.get().status, "pending")
        self.assertFalse(WorkerOffer.objects.exists())
        self.gateway.payment.refund.assert_not_called()

    def test_conflicting_capture_data_does_not_dispatch_or_reverse(self):
        self.checkout()
        response = self.online("advance", "177.00", amount=17700.5)
        self.assertEqual(response.status_code, 409)
        for raw in ({"captured": False}, {"amount_refunded": 10}, {"amount": True}):
            with self.subTest(raw=raw):
                self.gateway.payment.fetch.return_value.update({"amount": 17700, "captured": True,
                                                                 "amount_refunded": 0, **raw})
                response = self.buyer.post("/api/v1/payments/verify/", self.callback, format="json")
                self.assertEqual(response.status_code, 409)
                self.assertFalse(WorkerOffer.objects.exists())
                self.assertEqual(Payment.objects.get().status, "pending")
                self.gateway.payment.refund.assert_not_called()
        retry = self.buyer.post("/api/v1/payments/create-order/", {
            "order_id": self.order.pk, "stage": "advance", "expected_amount": "177.00",
        }, format="json")
        self.assertIn(retry.status_code, (400, 409))
        self.assertEqual(self.create_order.call_count, 1)

    def test_signed_conflict_appears_once_in_admin_review_without_provider_payload(self):
        from django.urls import reverse
        from apps.payments.recovery import flag_gateway_conflict
        self.checkout()
        self.assertEqual(self.online("advance", "177.00", id="unrelated").status_code, 409)
        payment = Payment.objects.get()
        self.assertEqual(payment.raw_response["gateway_check_v1"]["state"], "review")
        receipt = self.buyer.get(f"/api/v1/payments/bookings/{self.booking.pk}/status/")
        self.assertEqual(receipt.data["check_state"], "review")
        self.client.force_login(self.customer)
        dashboard = reverse("admin:index")
        self.assertEqual(self.client.get(dashboard).status_code, 302)
        self.customer.is_staff = self.customer.is_superuser = True
        self.customer.save()
        review = reverse("admin:payments_payment_changelist") + "?gateway_check=review"
        self.assertContains(self.client.get(dashboard), review)
        self.assertEqual(self.client.get(review).context["cl"].result_count, 1)
        details = self.client.get(reverse("admin:payments_payment_change", args=[payment.pk]))
        self.assertNotContains(details, payment.raw_response["gateway_check_v1"]["token"])
        self.assertNotContains(details, "field-razorpay_signature")
        Payment.objects.filter(pk=payment.pk).update(status="refunded", raw_response={"gateway_amount": 16500})
        flag_gateway_conflict(payment)
        self.assertEqual(self.client.get(review).context["cl"].result_count, 0)
        receipt = self.buyer.get(f"/api/v1/payments/bookings/{self.booking.pk}/status/")
        self.assertEqual(Decimal(receipt.data["amount"]), Decimal("165.00"))

    def test_current_day_boundary_in_india(self):
        slot = datetime(2027, 1, 5, 14, tzinfo=ZoneInfo("Asia/Kolkata"))
        for minutes, expected in [(-961, 0), (-960, 0), (-959, 0), (-841, 0), (-840, 100), (-60, 100)]:
            self.assertEqual(applicable_percent(current_terms(), slot, at=slot + timedelta(minutes=minutes)), expected)

    def test_group_offer_page_has_bounded_queries(self):
        for n in range(10):
            slot = visit_at_eleven(n + 2)
            order = Order.objects.create(customer=self.customer, address=self.address)
            group = AppointmentGroup.objects.create(order=order, group_number=1, scheduled_at=slot)
            booking = Booking.objects.create(
                customer=self.customer, address=self.address, service=self.service, scheduled_at=slot,
                appointment_group=group, worker_payout_snapshot={"pricing_model": "fixed_service_payout_v1", "total": "300.00"},
            )
            OrderItem.objects.create(order=order, booking=booking, line_subtotal=Decimal("500.00"))
            WorkerOffer.objects.create(worker=self.worker, booking=booking, appointment_group=group, expires_at=slot)
        with CaptureQueriesContext(connection) as captured:
            results = self.pro.get("/api/v1/workers/offers/").data["results"]
        self.assertEqual(len(results), 10)
        self.assertTrue(all(r["worker_payout"] == "300.00" and r["can_accept"] for r in results))
        self.assertLessEqual(len(captured), 13)

    def test_read_only_reconciliation_of_capture_and_refund(self):
        self.checkout()
        self.online("advance", "177.00")
        payment = Payment.objects.get()
        refund = PaymentRefund.objects.create(
            payment=payment, booking=self.booking, order_item=self.booking.order_item,
            reason="admin_adjustment", status="processed", amount=25, gateway_amount=25,
            gateway_component_status="processed", gateway_refund_id="rfnd_demo",
        )
        path = Path(settings.PRIVATE_UPLOAD_ROOT) / "fixture.csv"
        header = "kind,reference,parent,amount_paise,currency,status\n"
        capture = "capture,pay_advance,order_advance,17700,INR,captured\n"
        returned = "refund,rfnd_demo,pay_advance,2500,INR,processed\n"
        output = StringIO()
        def compare(rows):
            path.write_text(header + rows, encoding="utf8")
            call_command("reconcile_order", order=self.order.pk, gateway_csv=str(path), stdout=output)

        compare(capture + returned)
        self.assertIn("0 finding(s)", output.getvalue())
        for rows in (capture, capture * 2, returned + capture.replace("17700", "17701"),
                     capture + returned.replace("processed", "pending"),
                     capture + returned.replace("pay_advance", "pay_different"),
                     capture + returned + "capture,pay_external,order_x,999,INR,captured\n"):
            with self.assertRaises(CommandError):
                compare(rows)
        self.assertNotIn("pay_advance", output.getvalue())
        self.assertNotIn("rfnd_demo", output.getvalue())
        payment.refresh_from_db()
        refund.refresh_from_db()
        self.assertEqual(payment.status, "paid")
        self.assertEqual(refund.status, "processed")
        self.gateway.payment.refund.assert_not_called()

    def test_local_only_reconciliation_flags_inconsistent_funding(self):
        self.checkout()
        self.online("advance", "177.00")
        output = StringIO()
        call_command("reconcile_order", order=self.order.pk, stdout=output)
        self.assertIn("LOCAL ONLY", output.getvalue())
        payment = Payment.objects.get()
        original = payment.raw_response
        row = original["service_allocation_v1"][0]
        wrong_extra = dict(row, extra_work_id=999999, order_item_id=None, allocation_type="extra_work")
        Payment.objects.update(raw_response=dict(original, service_allocation_v1=[wrong_extra]))
        with self.assertRaises(CommandError):
            call_command("reconcile_order", order=self.order.pk, stdout=output)
        Payment.objects.update(amount=Decimal("170.00"), raw_response=original)
        with self.assertRaises(CommandError):
            call_command("reconcile_order", order=self.order.pk, stdout=output)
        self.assertIn("allocation", output.getvalue())

    def test_receipt_is_scoped_and_never_confuses_service_status_with_payment(self):
        self.complete_service()
        path = f"/api/v1/payments/bookings/{self.booking.pk}/status/"
        receipt = self.buyer.get(path)
        self.assertEqual(receipt.status_code, 200)
        self.assertEqual(receipt.data["status"], "paid")
        self.assertEqual(receipt.data["payment_stage"], "advance")
        self.assertEqual(receipt.data["amount"], "177.00")
        self.assertNotIn("razorpay_signature", receipt.data)
        self.assertIn("no-store", receipt["Cache-Control"])
        self.assertEqual(self.pro.get(path).status_code, 404)
        self.assertEqual(self.buyer.get(path, {"payment_id": "bad"}).status_code, 400)
        self.online("balance", "413.00")
        self.assertEqual(self.buyer.get(path).data["status"], "multiple")
        selected = self.buyer.get(path, {"payment_id": receipt.data["payment_id"]})
        self.assertEqual(selected.data["amount"], "177.00")
        self.assertEqual(self.buyer.get(path, {"payment_id": 0}).status_code, 404)

    @override_settings(RAZORPAY_WEBHOOK_SECRET="fixture-for-local-callbacks")
    def test_incomplete_capture_cannot_dispatch_and_correct_later_event_settles_once(self):
        import json

        self.checkout()
        self.create_order.return_value = {"id": "order_journey_private"}
        made = self.buyer.post("/api/v1/payments/create-order/", {
            "order_id": self.order.pk, "stage": "advance", "expected_amount": "177.00",
        }, format="json")
        self.assertEqual(made.status_code, 200)

        def send(number, **overrides):
            data = {"id": "pay_journey_private", "order_id": "order_journey_private",
                    "amount": 17700, "currency": "INR", "status": "captured", **overrides}
            content = json.dumps({"event": "payment.captured", "payload": {"payment": {"entity": data}}}).encode()
            signature = hmac.new(settings.RAZORPAY_WEBHOOK_SECRET.encode(), content, hashlib.sha256).hexdigest()
            return self.client.post("/api/v1/payments/webhook/", content, content_type="application/json",
                                    HTTP_X_RAZORPAY_SIGNATURE=signature, HTTP_X_RAZORPAY_EVENT_ID=f"evt_{number}")

        with self.assertLogs("apps.payments.verify_view", level="INFO") as logs:
            for number, patch_data in enumerate((
                {"currency": ""}, {"amount": 17700.0}, {"status": "authorized"},
                {"captured": False}, {"amount_refunded": 1000}, {"id": ""}, {"order_id": ""},
            )):
                with self.subTest(case=number):
                    self.assertEqual(send(number, **patch_data).status_code, 400)
                    self.assertEqual(Payment.objects.get().status, "pending")
                    self.assertFalse(WorkerOffer.objects.exists())
            self.assertEqual(send(10).status_code, 200)
            self.assertEqual(send(10).status_code, 200)
            self.assertEqual(send(11, id="different_capture").status_code, 409)
        self.assertNotIn("journey_private", " ".join(logs.output))
        self.assertEqual(WorkerOffer.objects.count(), 1)
        payment = Payment.objects.get()
        self.assertEqual((payment.status, payment.razorpay_payment_id), ("paid", "pay_journey_private"))
        self.gateway.payment.refund.assert_not_called()
