from django.test import TestCase
from unittest.mock import patch
from datetime import timedelta
from decimal import Decimal
from django.utils import timezone
from rest_framework.test import APIClient

from apps.accounts.models import User, Address
from apps.catalog.models import Category, Service
from apps.core.models import City, Zone
from apps.workers.models import WorkerProfile
from apps.bookings.models import Booking, BookingAssignment, BookingExtraWork, Order, OrderItem
from apps.payments.models import Payment


class ExtraWorkAPITest(TestCase):
    def setUp(self):
        self.client = APIClient()
        city = City.objects.create(name="Jaipur", state="Rajasthan")
        zone = Zone.objects.create(name="Test Zone", city=city, is_active=True)
        category = Category.objects.create(title="Home Care", slug="extra-work-home-care")
        service = Service.objects.create(
            category=category, title="Home Cleaning",
            booking_mode="scheduled", pricing_type="fixed", is_active=True,
        )
        self.customer = User.objects.create_user(phone="+919876541001", password="password123")
        self.worker_user = User.objects.create_user(phone="+919876541002", password="password123")
        address = Address.objects.create(
            user=self.customer, label="home", house_details="House 1",
            full_address="Test address, Jaipur", zone=zone,
        )
        self.worker = WorkerProfile.objects.create(
            user=self.worker_user, status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
        )
        self.booking = Booking.objects.create(
            customer=self.customer, address=address, service=service,
            scheduled_at=timezone.now(), status=Booking.Status.IN_PROGRESS,
        )
        BookingAssignment.objects.create(
            booking=self.booking, worker=self.worker, accepted_at=timezone.now(),
        )
        self.order = Order.objects.create(
            customer=self.customer, address=address,
            subtotal="1000.00", total_amount="1000.00",
        )
        OrderItem.objects.create(
            order=self.order, booking=self.booking, quantity=1,
            line_subtotal="1000.00", line_total="1000.00",
        )

    def _proposal(self):
        return BookingExtraWork.objects.create(
            booking=self.booking, worker=self.worker, reason="Additional cleaning required",
            line_items=[{"description": "Deep clean", "quantity": 1, "unit_price": "250.00", "line_total": "250.00"}],
            subtotal="250.00", tax_amount="0.00", total_amount="250.00",
            expires_at=timezone.now() + timedelta(hours=24),
        )

    def test_worker_can_propose_extra_work_for_started_assigned_job(self):
        self.client.force_authenticate(user=self.worker_user)
        response = self.client.post(
            f"/api/v1/workers/jobs/{self.booking.pk}/extra-work/",
            {
                "reason": "Additional cleaning required",
                "line_items": [{"description": "Deep clean", "quantity": 1, "unit_price": "250.00"}],
                "additional_duration_minutes": 30,
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data["tax_amount"], "45.00")
        self.assertEqual(response.data["total_amount"], "295.00")
        self.assertEqual(response.data["status"], BookingExtraWork.Status.PENDING_CUSTOMER)



    def test_extra_work_payout_is_snapshotted_for_worker_only(self):
        self.booking.worker_payout_snapshot = {
            "pricing_model": "fixed_service_payout_v1",
            "total": "600.00",
        }
        self.booking.save(update_fields=["worker_payout_snapshot", "updated_at"])
        self.client.force_authenticate(user=self.worker_user)
        worker_response = self.client.post(
            f"/api/v1/workers/jobs/{self.booking.pk}/extra-work/",
            {
                "reason": "Additional room cleaning",
                "line_items": [{"description": "Extra room", "quantity": 1, "unit_price": "250.00"}],
                "additional_duration_minutes": 90,
            },
            format="json",
        )
        self.assertEqual(worker_response.status_code, 201, worker_response.data)
        self.assertEqual(worker_response.data["tax_amount"], "45.00")
        self.assertEqual(worker_response.data["total_amount"], "295.00")
        self.assertEqual(worker_response.data["worker_payout_amount"], "150.00")
        proposal = BookingExtraWork.objects.get(pk=worker_response.data["id"])
        self.assertEqual(proposal.worker_payout_snapshot["pricing_model"], "booking_fixed_payout_ratio_v1")

        self.client.force_authenticate(user=self.customer)
        customer_response = self.client.get(
            f"/api/v1/bookings/{self.booking.pk}/extra-work/"
        )
        self.assertEqual(customer_response.status_code, 200)
        self.assertNotIn("worker_payout_amount", customer_response.data[0])

        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.booking.address,
            service=self.booking.service,
            scheduled_at=timezone.now(),
            status=Booking.Status.IN_PROGRESS,
            worker_payout_snapshot={
                "pricing_model": "fixed_service_payout_v1",
                "total": "600.00",
            },
        )
        BookingAssignment.objects.create(
            booking=second_booking, worker=self.worker, accepted_at=timezone.now(),
        )
        second_order = Order.objects.create(
            customer=self.customer, address=self.booking.address,
            subtotal="1000.00", total_amount="1000.00",
        )
        OrderItem.objects.create(
            order=second_order, booking=second_booking, quantity=1,
            line_subtotal="1000.00", line_total="1000.00",
        )
        self.client.force_authenticate(user=self.worker_user)
        longer_scope = self.client.post(
            f"/api/v1/workers/jobs/{second_booking.pk}/extra-work/",
            {
                "reason": "Same scope, longer time estimate",
                "line_items": [{"description": "Extra room", "quantity": 1, "unit_price": "250.00"}],
                "additional_duration_minutes": 600,
            },
            format="json",
        )
        self.assertEqual(longer_scope.status_code, 201, longer_scope.data)
        self.assertEqual(longer_scope.data["worker_payout_amount"], "150.00")

    def test_worker_can_submit_new_proposal_after_previous_one_expires(self):
        previous = self._proposal()
        previous.expires_at = timezone.now() - timedelta(minutes=1)
        previous.save(update_fields=["expires_at", "updated_at"])

        self.client.force_authenticate(user=self.worker_user)
        response = self.client.post(
            f"/api/v1/workers/jobs/{self.booking.pk}/extra-work/",
            {
                "reason": "A new additional repair is required",
                "line_items": [{"description": "New replacement part", "quantity": 1, "unit_price": "175.00"}],
                "additional_duration_minutes": 15,
            },
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        previous.refresh_from_db()
        self.assertEqual(previous.status, BookingExtraWork.Status.EXPIRED)
        self.assertEqual(BookingExtraWork.objects.filter(
            booking=self.booking,
            status=BookingExtraWork.Status.PENDING_CUSTOMER,
        ).count(), 1)

    def test_customer_can_approve_with_separate_payment_choice(self):
        proposal = self._proposal()
        self.client.force_authenticate(user=self.customer)
        response = self.client.post(
            f"/api/v1/bookings/extra-work/{proposal.pk}/decision/",
            {"decision": "approve", "payment_choice": BookingExtraWork.PaymentChoice.SEPARATE},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        proposal.refresh_from_db()
        self.assertEqual(proposal.status, BookingExtraWork.Status.APPROVED)
        self.assertEqual(proposal.payment_choice, BookingExtraWork.PaymentChoice.SEPARATE)


    def test_customer_decision_marks_expired_proposal_as_expired(self):
        proposal = self._proposal()
        proposal.expires_at = timezone.now() - timedelta(minutes=1)
        proposal.save(update_fields=["expires_at", "updated_at"])

        self.client.force_authenticate(user=self.customer)
        response = self.client.post(
            f"/api/v1/bookings/extra-work/{proposal.pk}/decision/",
            {"decision": "approve", "payment_choice": BookingExtraWork.PaymentChoice.SEPARATE},
            format="json",
        )

        self.assertEqual(response.status_code, 409)
        proposal.refresh_from_db()
        self.assertEqual(proposal.status, BookingExtraWork.Status.EXPIRED)
        self.assertIsNotNone(proposal.responded_at)

    @patch("apps.payments.views.client.order.create")
    def test_separate_extra_work_payment_creates_idempotent_razorpay_order(self, create_gateway_order):
        create_gateway_order.return_value = {"id": "order_extra_work_test"}
        proposal = self._proposal()
        proposal.status = BookingExtraWork.Status.APPROVED
        proposal.payment_choice = BookingExtraWork.PaymentChoice.SEPARATE
        proposal.payment_status = "pending"
        proposal.approved_at = timezone.now()
        proposal.save()

        self.client.force_authenticate(user=self.customer)
        rejected = self.client.post(
            f"/api/v1/payments/extra-work/{proposal.pk}/create-order/",
            {"wallet_amount": "1.00"},
            format="json",
        )
        self.assertEqual(rejected.status_code, 400)
        self.assertIn("final balance", rejected.data["detail"])
        self.assertFalse(Payment.objects.filter(extra_work=proposal).exists())
        create_gateway_order.assert_not_called()
        response = self.client.post(
            f"/api/v1/payments/extra-work/{proposal.pk}/create-order/",
            {"wallet_amount": "0.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["order_id"], "order_extra_work_test")
        payment = Payment.objects.get(extra_work=proposal)
        self.assertEqual(payment.stage, Payment.Stage.EXTRA_WORK)
        self.assertEqual(payment.amount, Decimal(str(proposal.total_amount)))
        self.assertEqual(payment.order_id, self.order.pk)
        create_gateway_order.assert_called_once()

        from apps.payments.verify_view import _process_verified_payment
        _process_verified_payment(
            payment, "pay_extra_work_test", "order_extra_work_test",
            self.customer, "test",
        )
        payment.refresh_from_db()
        proposal.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(proposal.payment_status, "paid")

    @patch("apps.payments.views.client.order.create")
    def test_add_to_balance_extra_work_is_included_in_final_balance(self, create_gateway_order):
        from apps.payments.views import create_or_get_order_payment

        create_gateway_order.return_value = {"id": "order_balance_with_extra"}
        self.booking.status = Booking.Status.COMPLETED
        self.booking.save(update_fields=["status"])
        from apps.bookings.models import BookingCompletionOTP
        BookingCompletionOTP.objects.create(
            booking=self.booking, code_hash="unused", last_sent_at=timezone.now(),
            expires_at=timezone.now() + timedelta(minutes=5), verified_at=timezone.now(),
        )
        self.order.metadata = {
            "payment_allocation_v1": {
                "percentage": "30",
                "advance_total": "300.00",
                "balance_total": "700.00",
                "advance": [{"order_item_id": self.booking.order_item.pk, "booking_id": self.booking.pk, "amount": "300.00"}],
                "balance": [{"order_item_id": self.booking.order_item.pk, "booking_id": self.booking.pk, "amount": "700.00"}],
            }
        }
        self.order.save(update_fields=["metadata", "updated_at"])
        Payment.objects.create(
            order=self.order, customer=self.customer,
            stage=Payment.Stage.ADVANCE, amount="300.00",
            status=Payment.Status.PAID,
        )
        proposal = self._proposal()
        proposal.status = BookingExtraWork.Status.APPROVED
        proposal.payment_choice = BookingExtraWork.PaymentChoice.ADD_TO_BALANCE
        proposal.payment_status = "pending"
        proposal.approved_at = timezone.now()
        proposal.save()

        payment, order_id, _ = create_or_get_order_payment(
            self.order, self.customer, stage=Payment.Stage.BALANCE,
        )
        self.assertEqual(order_id, "order_balance_with_extra")
        self.assertEqual(payment.amount, Decimal(str(proposal.total_amount)) + Decimal("700.00"))
        allocations = payment.raw_response["service_allocation_v1"]
        extra_allocation = next(row for row in allocations if row["extra_work_id"] == proposal.pk)
        self.assertEqual(extra_allocation["total"], "250.00")
        self.assertEqual(extra_allocation["gateway_amount"], "250.00")

        from apps.payments.verify_view import _process_verified_payment
        _process_verified_payment(
            payment, "pay_balance_extra_test", order_id,
            self.customer, "test",
        )
        payment.refresh_from_db()
        proposal.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(proposal.payment_status, "paid")

    def test_customer_can_reject_proposal(self):
        proposal = self._proposal()
        self.client.force_authenticate(user=self.customer)
        response = self.client.post(
            f"/api/v1/bookings/extra-work/{proposal.pk}/decision/",
            {"decision": "reject", "note": "Not required"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        proposal.refresh_from_db()
        self.assertEqual(proposal.status, BookingExtraWork.Status.REJECTED)

    def test_other_customer_cannot_read_or_decide_proposal(self):
        proposal = self._proposal()
        other = User.objects.create_user(phone="+919876541003", password="password123")
        self.client.force_authenticate(user=other)
        response = self.client.post(
            f"/api/v1/bookings/extra-work/{proposal.pk}/decision/",
            {"decision": "approve", "payment_choice": BookingExtraWork.PaymentChoice.ADD_TO_BALANCE},
            format="json",
        )
        self.assertEqual(response.status_code, 404)

    def test_multiple_services_use_exact_prices_and_block_edits_after_code(self):
        from apps.bookings.models import BookingCompletionOTP

        self.client.force_authenticate(user=self.worker_user)
        url = f"/api/v1/workers/jobs/{self.booking.pk}/extra-work/"
        data = {"reason": "Additional rooms", "line_items": [
            {"description": "Balcony", "quantity": 2, "unit_price": "60.25"},
            {"description": "Window", "quantity": 1, "unit_price": "79.50"},
        ]}
        for invalid in ({"unit_price": "42.555"}, {"quantity": 1.5}, {"quantity": True}, {"unit_price": "NaN"}):
            request = {**data, "line_items": [{**data["line_items"][0], **invalid}]}
            self.assertEqual(self.client.post(url, request, format="json").status_code, 400)
        code = BookingCompletionOTP.objects.create(
            booking=self.booking, code_hash="unused", last_sent_at=timezone.now(),
            expires_at=timezone.now() + timedelta(minutes=5),
        )
        self.assertEqual(self.client.post(url, data, format="json").status_code, 409)
        code.expires_at = timezone.now() - timedelta(seconds=1)
        code.save()
        response = self.client.post(url, data, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data["subtotal"], "200.00")
        self.assertEqual(response.data["total_amount"], "236.00")
        self.assertEqual(self.client.post(url, data, format="json").status_code, 409)

    def test_approval_requires_open_balance_or_separate_payment(self):
        proposal = self._proposal()
        self.client.force_authenticate(user=self.customer)
        url = f"/api/v1/bookings/extra-work/{proposal.pk}/decision/"
        data = {"decision": "approve", "payment_choice": "add_to_balance"}
        self.assertEqual(self.client.post(url, data, format="json").status_code, 409)
        self.order.metadata = {"payment_allocation_v1": {"balance_total": "700.00"}}
        self.order.save()
        response = self.client.post(url, data, format="json")
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(self.client.post(url, data, format="json").status_code, 409)

    def test_completion_waits_for_decision_and_separate_payment_only(self):
        from apps.bookings.models import BookingWorkEvidence

        self.client.force_authenticate(user=self.worker_user)
        BookingWorkEvidence.objects.create(
            booking=self.booking, worker=self.worker, stage="after", image_path="test/finish.jpg",
        )
        url = f"/api/v1/workers/jobs/{self.booking.assignment.pk}/complete/"
        proposal = self._proposal()
        for body in ({}, {"otp": "0000"}):
            result = self.client.post(url, body, format="json")
            self.assertEqual(result.status_code, 409, result.data)
            self.assertIn("approve or decline", result.data["detail"])
        proposal.status = BookingExtraWork.Status.APPROVED
        proposal.payment_choice = "separate"
        proposal.payment_status = "pending"
        proposal.save()
        self.assertEqual(self.client.post(url, {}, format="json").status_code, 409)
        proposal.payment_status = "paid"
        proposal.save()
        final = self._proposal()
        final.status = BookingExtraWork.Status.APPROVED
        final.payment_choice = "add_to_balance"
        final.payment_status = "pending"
        final.save()
        expired = self._proposal()
        expired.expires_at = timezone.now() - timedelta(minutes=2)
        expired.save()
        issue = self.client.post(url, {}, format="json")
        self.assertEqual(issue.status_code, 200, issue.data)
        self.assertTrue(issue.data["otp_required"])
        expired.refresh_from_db()
        self.assertEqual(expired.status, BookingExtraWork.Status.EXPIRED)

    def test_worker_can_retract_only_the_exact_undecided_proposal(self):
        self.client.force_authenticate(user=self.worker_user)
        url = f"/api/v1/workers/jobs/{self.booking.pk}/extra-work/"
        original = self._proposal()
        data = {"action": "withdraw", "proposal_id": original.pk}
        self.assertEqual(self.client.post(url, data, format="json").status_code, 200)
        original.refresh_from_db()
        self.assertEqual(original.status, "cancelled")
        replacement = self._proposal()
        self.assertEqual(self.client.post(url, data, format="json").status_code, 200)
        replacement.refresh_from_db()
        self.assertEqual(replacement.status, "pending_customer")
        replacement.status = "approved"
        replacement.save()
        data["proposal_id"] = replacement.pk
        self.assertEqual(self.client.post(url, data, format="json").status_code, 409)
        self.client.force_authenticate(user=self.customer)
        self.assertEqual(self.client.post(url, data, format="json").status_code, 404)
        replacement.refresh_from_db()
        self.assertEqual(replacement.status, "approved")
