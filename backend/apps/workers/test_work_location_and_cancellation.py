"""Customer cancellation, travel pay and registered pin changes across the actual APIs."""
from datetime import datetime, timedelta
from decimal import Decimal
from unittest.mock import patch

from django.test import TestCase
from django.urls import reverse
from django.utils import timezone
from rest_framework.test import APIClient

from apps.bookings.cancellation import applicable_percent, current_terms
from apps.bookings.models import AppointmentGroup, Booking, BookingAssignment, Order, OrderItem, WorkerOffer
from apps.bookings.serializers import WorkerOfferSerializer
from apps.bookings.tests import BookingAPITestMixin
from apps.finance.models import FinanceJournal
from apps.finance.services import record_payment_capture
from apps.notifications.models import Notification
from apps.payments.models import Payment
from apps.payments.refunds import cancellation_estimate, request_booking_refunds
from apps.workers.earnings import snapshot_worker_earning_for_assignment
from apps.workers.models import WorkerEarning, WorkerProfile, WorkLocationRequest


class WorkerVisitTests(BookingAPITestMixin, TestCase):
    def setUp(self):
        self.now = timezone.make_aware(datetime(2027, 1, 3, 10))
        clock = patch("django.utils.timezone.now", return_value=self.now)
        self.clock = clock.start()
        self.addCleanup(clock.stop)
        self.customer = self._create_user()
        self.address = self._create_address(self.customer)
        self.service = self._create_service(self._create_category())
        self.worker = WorkerProfile.objects.create(
            user=self._create_user("+919876543211"), status=WorkerProfile.Status.APPROVED,
            latitude=Decimal("19.086000"), longitude=Decimal("72.877700"),
        )
        self.customer_api = APIClient()
        self.customer_api.force_authenticate(self.customer)
        self.worker_api = APIClient()
        self.worker_api.force_authenticate(self.worker.user)

    def visit(self, count=1, hours=7):
        slot = self.now + timedelta(hours=hours)
        self.order = Order.objects.create(
            customer=self.customer, address=self.address, subtotal=1000 * count, total_amount=1000 * count,
        )
        self.group = AppointmentGroup.objects.create(order=self.order, group_number=1, scheduled_at=slot)
        self.lines = []
        allocations = []
        for _ in range(count):
            booking = Booking.objects.create(
                customer=self.customer, address=self.address, service=self.service,
                scheduled_at=slot, appointment_group=self.group, status=Booking.Status.ASSIGNED,
                pricing_snapshot={"subtotal": "1000.00", "total": "1000.00", "cancellation_policy_v1": current_terms()},
                worker_payout_snapshot={"pricing_model": "fixed_service_payout_v1", "total": "200.00", "configured": True},
            )
            item = OrderItem.objects.create(order=self.order, booking=booking, line_subtotal=1000, line_total=1000)
            allocations.append({"booking_id": booking.pk, "order_item_id": item.pk, "total": "300.00",
                                "wallet_amount": "0.00", "gateway_amount": "300.00"})
            BookingAssignment.objects.create(booking=booking, worker=self.worker, accepted_at=self.now)
            snapshot_worker_earning_for_assignment(booking, self.worker)
            self.lines.append(booking)
        self.payment = Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.ADVANCE, status=Payment.Status.PAID,
            method=Payment.Method.RAZORPAY, amount=Decimal(300 * count), paid_at=self.now,
            raw_response={"service_allocation_v1": allocations},
        )
        record_payment_capture(self.payment)
        self.first = self.lines[0]
        self.job_url = f"/api/v1/workers/jobs/{self.first.assignment.pk}/"
        self.offer = WorkerOffer.objects.create(
            booking=self.first, appointment_group=self.group,
            worker=self.worker, status=WorkerOffer.Status.ACCEPTED, expires_at=slot,
        )

    def arrive(self, gps=True):
        payload = {"latitude": "19.0760", "longitude": "72.8777", "accuracy_m": 12} if gps else {}
        result = self.worker_api.post(self.job_url + "arrived/", payload, format="json")
        self.assertEqual(result.status_code, 200, result.data)

    def cancel(self, line=None, *, percent=100):
        path = f"{line.pk}" if line else f"appointment-groups/{self.group.pk}"
        review = {str(b.pk): cancellation_estimate(b, [self.payment], late_fee_percent=percent)
                  for b in ([line] if line else self.lines)}
        return self.customer_api.post(f"/api/v1/bookings/{path}/cancel/", {"reviewed_refunds": review}, format="json")

    def admin_change(self, obj, body):
        admin = self._create_user("+919876543212")
        admin.is_superuser = admin.is_staff = True
        admin.save()
        self.client.force_login(admin)
        return self.client.post(reverse(f"admin:workers_{obj._meta.model_name}_change", args=[obj.pk]), body)

    def test_morning_cancellation_of_evening_visit_retains_only_advance(self):
        self.visit()
        self.assertEqual(self.cancel(self.first, percent=0).status_code, 409)
        with self.captureOnCommitCallbacks(execute=True):
            response = self.cancel(self.first)
        self.assertEqual(response.status_code, 200, response.data)
        self.first.refresh_from_db()
        self.assertEqual(self.first.status, Booking.Status.CANCELLED)
        self.offer.refresh_from_db()
        self.assertEqual(self.offer.status, WorkerOffer.Status.WITHDRAWN)
        self.assertFalse(BookingAssignment.objects.exists())
        self.assertEqual(self.worker_api.get(self.job_url).status_code, 404)
        self.assertFalse(self.worker_api.get("/api/v1/workers/jobs/").data)
        row, = self.worker_api.get("/api/v1/workers/jobs/?include_cancelled=1").data
        self.assertEqual((row["status"], row["worker_payout"]), ("cancelled", "0.00"))
        self.assertNotIn("customer_phone", row)
        self.assertEqual(WorkerEarning.objects.get().status, WorkerEarning.Status.CANCELLED)
        request_booking_refunds(self.first)
        self.assertFalse(self.payment.refunds.exists())
        self.assertEqual(FinanceJournal.objects.filter(source_type="customer_cancellation_fee").count(), 1)
        detail = self.customer_api.get(f"/api/v1/bookings/orders/{self.order.pk}/")
        self.assertEqual(detail.status_code, 200)
        self.assertEqual(detail.data["items"][0]["cancellation_policy"]["retained_advance"], "300.00")

    def test_arrived_then_cancel_at_door_after_slot_once_per_visit(self):
        self.visit(count=2, hours=1)
        self.arrive()
        self.clock.return_value = self.now + timedelta(minutes=65)
        code_url = f"/api/v1/bookings/{self.first.pk}/service-start-otp/"
        otp = self.customer_api.post(code_url, {})
        self.assertEqual(otp.status_code, 200, otp.data)
        with self.captureOnCommitCallbacks(execute=True):
            response = self.cancel()
        self.assertEqual(response.status_code, 200, response.data)
        self.assertGreaterEqual(self.cancel().status_code, 400)
        self.assertFalse(BookingAssignment.objects.exists())
        credit = WorkerEarning.objects.get(status=WorkerEarning.Status.AVAILABLE)
        self.assertEqual((credit.net_amount, credit.compensated_group_id), (Decimal("70.00"), self.group.pk))
        self.assertEqual(WorkerEarning.objects.get(status="cancelled").net_amount, 0)
        self.assertEqual(FinanceJournal.objects.filter(idempotency_key__startswith="worker-earning:").count(), 1)
        self.assertEqual(FinanceJournal.objects.filter(source_type="customer_cancellation_fee").count(), 2)
        self.assertFalse(self.payment.refunds.exists())
        earnings = self.worker_api.get("/api/v1/workers/earnings/").data
        self.assertEqual(earnings["summary"]["available"], "70.00")
        self.assertEqual(earnings["results"][0]["earning_source"], "arrival_compensation")
        self.assertEqual(self.customer_api.post(code_url, {}).status_code, 409)
        notices = Notification.objects.filter(data__purpose="service_start_otp")
        self.assertEqual(notices.count(), 2)
        for notice in notices:
            self.assertNotIn("service_start_code", notice.data)
        retry = self.worker_api.post(self.job_url + "start/", {"start_otp": otp.data["code"]})
        self.assertGreaterEqual(retry.status_code, 400)

    def test_partial_removal_keeps_other_work_and_only_final_cancellation_pays(self):
        self.visit(count=2)
        self.arrive()
        self.assertEqual(self.cancel(self.first).status_code, 200)
        self.offer.refresh_from_db()
        self.assertEqual(self.offer.status, WorkerOffer.Status.ACCEPTED)
        self.assertEqual(BookingAssignment.objects.get().booking_id, self.lines[-1].pk)
        self.assertFalse(WorkerEarning.objects.filter(status="available").exists())
        self.assertEqual(self.cancel(self.lines[-1]).status_code, 200)
        self.assertEqual(WorkerEarning.objects.get(status="available").net_amount, 70)
        self.offer.refresh_from_db()
        self.assertEqual(self.offer.status, WorkerOffer.Status.WITHDRAWN)

    def test_unverified_arrival_requires_review(self):
        self.visit()
        self.arrive(gps=False)
        self.assertEqual(self.cancel().status_code, 200)
        credit = WorkerEarning.objects.get()
        self.assertEqual(credit.status, WorkerEarning.Status.ON_HOLD)
        self.assertFalse(FinanceJournal.objects.filter(idempotency_key__startswith="worker-earning:").exists())
        result = self.admin_change(credit, {"status": "available", "adjustment_note": "Customer confirmed arrival."})
        self.assertEqual(result.status_code, 302)
        credit.refresh_from_db()
        self.assertEqual((credit.status, credit.net_amount), ("available", 70))
        self.assertEqual(FinanceJournal.objects.filter(idempotency_key__startswith="worker-earning:").count(), 1)

    def test_distant_arrival_is_not_auto_paid_and_staff_can_decline(self):
        self.visit()
        result = self.worker_api.post(self.job_url + "arrived/", {
            "latitude": "19.09", "longitude": "72.8777", "accuracy_m": 10,
        }, format="json")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(self.cancel(self.first).status_code, 200)
        credit = WorkerEarning.objects.get()
        self.assertEqual(credit.status, WorkerEarning.Status.ON_HOLD)
        self.assertGreater(credit.arrival_distance_m, 100)
        result = self.admin_change(credit, {"status": "cancelled", "adjustment_note": "Arrival could not be confirmed."})
        self.assertEqual(result.status_code, 302)
        credit.refresh_from_db()
        self.assertEqual((credit.status, credit.net_amount, credit.gross_amount), ("cancelled", 0, 0))
        self.assertFalse(FinanceJournal.objects.filter(idempotency_key__startswith="worker-earning:").exists())

    def test_no_cancellation_after_start_or_by_another_customer(self):
        self.visit()
        self.arrive()
        other = self._create_user("+919876543213")
        self.customer_api.force_authenticate(other)
        self.assertEqual(self.cancel().status_code, 404)
        self.customer_api.force_authenticate(self.customer)
        BookingAssignment.objects.update(start_otp_verified_at=self.now)
        self.assertEqual(self.cancel().status_code, 409)
        self.assertEqual(self.cancel(self.first).status_code, 400)
        self.assertTrue(BookingAssignment.objects.exists())
        self.assertEqual(WorkerEarning.objects.get().status, "pending")

    def test_future_day_cancellation_releases_job_and_refunds_advance(self):
        self.visit(hours=30)
        with patch("apps.payments.refunds.process_payment_refund") as process:
            with self.captureOnCommitCallbacks(execute=True):
                response = self.cancel(percent=0)
            self.assertEqual(response.status_code, 200, response.data)
            refund = self.payment.refunds.get()
            self.assertEqual((refund.amount, refund.gateway_amount, refund.wallet_amount), (300, 300, 0))
            process.assert_called_once_with(refund.pk)
        self.assertFalse(BookingAssignment.objects.exists())
        self.assertEqual(WorkerEarning.objects.get().net_amount, 0)

    def test_previous_evening_is_not_same_service_day(self):
        midnight = self.now.replace(hour=0)
        self.assertEqual(applicable_percent(current_terms(), midnight, at=midnight - timedelta(minutes=10)), 0)
        self.assertEqual(applicable_percent(current_terms(), midnight + timedelta(hours=23), at=midnight), 100)

    def test_offer_uses_pin_distance_and_only_eligible_lines(self):
        self.visit(count=2)
        self.offer.status = WorkerOffer.Status.PENDING
        OrderItem.objects.filter(booking=self.lines[-1]).update(line_subtotal=500)
        offer = WorkerOfferSerializer(self.offer).data
        self.assertAlmostEqual(offer["distance_meters"], 1112, delta=1)
        self.assertEqual(offer["eligible_reward_jobs"], 1)
        self.assertEqual(offer["worker_payout"], "400.00")
        self.assertIsNone(offer["address_latitude"])
        self.assertIsNone(offer["service_address"])

    def test_change_pin_needs_approval_and_preserves_assignment(self):
        self.visit()
        url = "/api/v1/workers/work-location/"
        data = {"latitude": "19.111111", "longitude": "72.877700", "address": "New work base", "status": "approved"}
        self.assertEqual(self.customer_api.post(url, data).status_code, 403)
        self.assertEqual(self.worker_api.post(url, data).status_code, 201)
        self.assertEqual(self.worker_api.post(url, data).status_code, 409)
        request = WorkLocationRequest.objects.get()
        self.assertEqual(request.status, "pending")
        self.assertEqual(self.worker_api.get(url).data["latitude"], "19.086000")
        result = self.admin_change(request, {"status": "approved", "admin_note": ""})
        self.assertEqual(result.status_code, 302)
        info = self.worker_api.get(url).data
        self.assertEqual((info["latitude"], info["request"]["status"]), ("19.111111", "approved"))
        self.assertEqual(BookingAssignment.objects.get().worker_id, self.worker.pk)

    def test_new_location_retires_pending_offer_if_no_longer_in_range(self):
        self.visit()
        self.offer.status = WorkerOffer.Status.PENDING
        self.offer.save()
        BookingAssignment.objects.all().delete()
        self.worker_api.post("/api/v1/workers/work-location/", {
            "latitude": "20.111111", "longitude": "72.877700", "address": "Moved",
        })
        with self.captureOnCommitCallbacks(execute=True):
            result = self.admin_change(WorkLocationRequest.objects.get(), {"status": "approved"})
        self.assertEqual(result.status_code, 302)
        self.offer.refresh_from_db()
        self.assertEqual(self.offer.status, WorkerOffer.Status.WITHDRAWN)

    def test_declined_pin_keeps_previous_base_and_explains_why(self):
        url = "/api/v1/workers/work-location/"
        data = {"latitude": "19.111111", "longitude": "72.877700", "address": "Map pin"}
        self.assertEqual(self.worker_api.post(url, data).status_code, 201)
        result = self.admin_change(WorkLocationRequest.objects.get(), {"status": "rejected", "admin_note": "Confirm street."})
        self.assertEqual(result.status_code, 302)
        info = self.worker_api.get(url).data
        self.assertEqual(info["latitude"], "19.086000")
        self.assertEqual(info["request"]["admin_note"], "Confirm street.")
        self.assertEqual(self.worker_api.post(url, data).status_code, 201)
