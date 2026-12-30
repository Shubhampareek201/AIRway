from decimal import Decimal
from datetime import timedelta
from unittest.mock import patch

from django.test import TestCase, override_settings
from django.utils import timezone

from apps.accounts.models import Address, User
from apps.bookings.models import AppointmentGroup, Booking, Order, OrderItem
from apps.catalog.models import Category, Service, ServiceVariant
from apps.core.models import City, Zone
from apps.workers.models import WorkerProfile, WorkerService, WorkerZone, WorkerSchedule
from apps.payments.models import Payment
from apps.payments.views import create_or_get_order_payment
from apps.wallet.models import WalletTransaction


@override_settings(ORDER_ADVANCE_PERCENTAGE=30)
class StagedOrderPaymentServiceTests(TestCase):
    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543211", password="password123"
        )
        city = City.objects.create(name="Jaipur", state="Rajasthan", booking_enabled=True)
        zone = Zone.objects.create(
            name="Payment Test Zone", city=city, is_active=True, boundary=Zone.Boundary.RADIUS,
            latitude=26.9124, longitude=75.7873, coverage_radius_meters=3000,
        )
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="House 1",
            landmark="Near test landmark",
            full_address="Payment test address, Jaipur",
            latitude=26.9124,
            longitude=75.7873,
            zone=zone,
        )
        category = Category.objects.create(
            title="Payment Test", slug="payment-test"
        )
        self.service = Service.objects.create(
            category=category,
            title="Payment Test Service",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.variant = ServiceVariant.objects.create(
            service=self.service,
            title="Standard",
            mrp=Decimal("1000.00"),
            price=Decimal("1000.00"),
            worker_payout=Decimal("200.00"),
        )
        scheduled_at = timezone.localtime(timezone.now() + timedelta(days=1)).replace(
            hour=12, minute=0, second=0, microsecond=0
        )
        self.booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            scheduled_at=scheduled_at,
            status=Booking.Status.PENDING,
            pricing_snapshot={"total": "1000.00"},
            worker_payout_snapshot={"pricing_model": "fixed_service_payout_v1", "total": "200.00", "configured": True, "currency": "INR"},
        )
        self.order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            subtotal=Decimal("1000.00"),
            total_amount=Decimal("1000.00"),
        )
        self.item = OrderItem.objects.create(
            order=self.order,
            booking=self.booking,
            quantity=1,
            line_total=Decimal("1000.00"),
        )

        # Advance checkout must prove a real worker can cover the selected slot.
        worker_user = User.objects.create_user(
            phone="+919876543212", password="password123"
        )
        worker = WorkerProfile.objects.create(
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            latitude=self.address.latitude, longitude=self.address.longitude,
            commission_rate=Decimal("20.00"),
        )
        self.worker = worker
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=zone)
        # This shared fixture covers bookings on any weekday; each test can
        # still verify slot availability without depending on the calendar day.
        WorkerSchedule.objects.bulk_create([
            WorkerSchedule(
                worker=worker,
                weekday=weekday,
                is_active=True,
                start_time="00:00",
                end_time="23:59",
            )
            for weekday in range(7)
        ])

    @patch("apps.payments.views.client.order.create")
    def test_reviewed_payment_rejects_stale_amount_before_reserving(self, create):
        with self.assertRaisesMessage(ValueError, "amount changed"):
            create_or_get_order_payment(self.order, self.customer, expected_amount="299.99")
        create.assert_not_called()
        self.assertFalse(self.order.payments.exists())

    @patch("apps.payments.views.client.order.create", return_value={"id": "order_try"})
    def test_gateway_attempt_keeps_line_evidence_and_does_not_count_as_paid(self, create):
        from apps.payments.customer_money import order_money
        from apps.payments.verify_view import _record_unsuccessful_attempt

        payment, _, _ = create_or_get_order_payment(self.order, self.customer, expected_amount="300.00")
        evidence = payment.raw_response["service_allocation_v1"]
        for _ in range(2):
            _record_unsuccessful_attempt("order_try", "pay_cancel", {"event": "payment.canceled"})
        payment.refresh_from_db()
        self.assertEqual(payment.raw_response["service_allocation_v1"], evidence)
        result, _ = order_money(self.order, detail=True)
        self.assertEqual(result["money"]["paid"], "0.00")
        self.assertEqual(result["money"]["due_now"], "300.00")
        self.assertEqual(result["money"]["due_later"], "700.00")
        record = result["payments"][0]
        self.assertEqual(record["status"], "pending")
        self.assertEqual(len(record["previous_attempts"]), 1)
        self.assertEqual(record["previous_attempts"][0]["status"], "cancelled")
        self.assertNotIn("raw_response", record)

    def _recovery_attempt(self):
        with patch("apps.payments.views.client.order.create", return_value={"id": "order_lost"}):
            payment, _, _ = create_or_get_order_payment(self.order, self.customer)
        self.order.refresh_from_db()
        return payment

    @staticmethod
    def _capture_reply(**changes):
        return {"count": 1, "items": [{
            "id": "pay_lost", "order_id": "order_lost", "currency": "INR",
            "status": "captured", "captured": True, "amount": 30000,
            "amount_refunded": 0, **changes,
        }]}

    @override_settings(RAZORPAY_KEY_ID="test", RAZORPAY_KEY_SECRET="test")
    def test_only_owner_can_recover_lost_callback_and_capture_once(self):
        from rest_framework.test import APIClient

        payment = self._recovery_attempt()
        path = f"/api/v1/payments/{payment.pk}/check/"
        api = APIClient()
        with patch("apps.payments.recovery.razorpay.Client") as gateway, patch(
            "apps.bookings.dispatcher.DispatcherService.dispatch_order"
        ) as dispatch:
            gateway.return_value.order.payments.return_value = self._capture_reply()
            api.force_authenticate(self.worker.user)
            self.assertEqual(api.post(path).status_code, 404)
            gateway.assert_not_called()
            api.force_authenticate(self.customer)
            for _ in range(2):
                response = api.post(path, {"amount": "1", "razorpay_payment_id": "untrusted"})
                self.assertEqual(response.status_code, 200, response.data)
                self.assertEqual(response.data["state"], "paid")
            gateway.return_value.order.payments.assert_called_once_with("order_lost", timeout=8)
            dispatch.assert_called_once()
        payment.refresh_from_db()
        self.assertEqual(payment.razorpay_payment_id, "pay_lost")
        self.assertEqual(payment.amount, Decimal("300.00"))

    @override_settings(RAZORPAY_KEY_ID="test", RAZORPAY_KEY_SECRET="test", PAYMENT_TIMEOUT_MINUTES=5)
    def test_provider_outage_does_not_expire_checkout_or_extend_window(self):
        from apps.bookings.tasks import expire_unpaid_checkouts, timeout_pending_payments
        from apps.payments.customer_money import order_money

        payment = self._recovery_attempt()
        past = timezone.now() - timedelta(hours=1)
        Order.objects.filter(pk=self.order.pk).update(created_at=past)
        Payment.objects.filter(pk=payment.pk).update(updated_at=past)
        with patch("apps.payments.recovery._lookup", side_effect=TimeoutError):
            self.assertEqual(timeout_pending_payments(), 0)
            self.assertEqual(expire_unpaid_checkouts(), 0)
        payment.refresh_from_db()
        self.order.refresh_from_db()
        self.assertEqual(payment.updated_at, past)
        self.assertEqual(payment.status, Payment.Status.PENDING)
        summary, _ = order_money(self.order, detail=True)
        self.assertFalse(summary["ready_for_advance"])
        self.assertEqual(summary["money"]["checking"], "300.00")
        self.assertEqual(summary["money"]["due_now"], "0.00")
        self.assertEqual(summary["money"]["due_later"], "700.00")
        self.assertEqual(summary["payments"][0]["check_state"], "unavailable")
        self.assertNotIn("raw_response", summary["payments"][0])

    @override_settings(RAZORPAY_KEY_ID="test", RAZORPAY_KEY_SECRET="test")
    def test_mismatched_capture_is_blocked_for_review(self):
        from apps.payments.recovery import check_payment

        payment = self._recovery_attempt()
        with patch("apps.payments.recovery.razorpay.Client") as gateway:
            gateway.return_value.order.payments.return_value = self._capture_reply(amount=1)
            self.assertEqual(check_payment(payment.pk), ("review", None))
            with self.assertRaisesMessage(ValueError, "being checked"):
                create_or_get_order_payment(self.order, self.customer)
        self.assertFalse(self.order.payments.filter(status=Payment.Status.PAID).exists())

    @override_settings(RAZORPAY_KEY_ID="test", RAZORPAY_KEY_SECRET="test")
    def test_dispatch_failure_does_not_undo_capture_and_can_be_recovered(self):
        from apps.bookings.tasks import retry_failed_dispatches
        from apps.payments.recovery import check_payment

        payment = self._recovery_attempt()
        with patch("apps.payments.recovery.razorpay.Client") as gateway, patch(
            "apps.bookings.dispatcher.DispatcherService.dispatch_order", side_effect=RuntimeError
        ):
            gateway.return_value.order.payments.return_value = self._capture_reply()
            self.assertEqual(check_payment(payment.pk), ("paid", None))
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        with patch("apps.bookings.dispatcher.DispatcherService.dispatch_order", return_value=[1]) as dispatch:
            self.assertEqual(retry_failed_dispatches(), 1)
            dispatch.assert_called_once_with(self.order)

    def test_no_match_repeated_help_does_not_cancel_or_repeat_alerts(self):
        from rest_framework.test import APIClient
        from apps.bookings.follow_up import customer_follow_up, record_dispatch_gap
        from apps.bookings.models import BookingFollowUp
        from apps.notifications.models import Notification

        payment = self._recovery_attempt()
        Payment.objects.filter(pk=payment.pk).update(status=Payment.Status.PAID)
        self.booking.scheduled_at = timezone.now() - timedelta(minutes=1)
        self.booking.save(update_fields=["scheduled_at"])
        self.worker.user.is_staff = True
        self.worker.user.save(update_fields=["is_staff"])
        for _ in range(2):
            record_dispatch_gap(self.booking, self.order)
        self.assertEqual(customer_follow_up(self.booking, advance_paid=True), "slot_passed")
        api = APIClient()
        path = f"/api/v1/bookings/{self.booking.pk}/matching-help/"
        api.force_authenticate(self.worker.user)
        self.assertEqual(api.post(path).status_code, 404)
        api.force_authenticate(self.customer)
        self.assertEqual(api.post(path).status_code, 409)  # Expired visits cannot request matching.
        self.booking.scheduled_at = timezone.now() + timedelta(hours=2)
        self.booking.save(update_fields=["scheduled_at"])
        for _ in range(2):
            record_dispatch_gap(self.booking, self.order, first_offer=timezone.now() - timedelta(hours=3))
        self.assertEqual(customer_follow_up(self.booking, advance_paid=True), "no_match")
        for _ in range(2):
            self.assertEqual(api.post(path).status_code, 200)
        self.assertEqual(BookingFollowUp.objects.filter(booking=self.booking).count(), 1)
        self.assertEqual(Notification.objects.filter(
            user=self.worker.user, title="Customer requested booking assistance",
        ).count(), 1)
        self.booking.refresh_from_db()
        self.assertEqual(self.booking.status, Booking.Status.PENDING)
        self.assertEqual(customer_follow_up(self.booking, advance_paid=True), "help_requested")
        Booking.objects.filter(pk=self.booking.pk).update(status=Booking.Status.ASSIGNED)
        self.assertEqual(api.post(path).status_code, 409)

    def test_cancelled_booking_survives_lost_callback_and_ambiguous_refund(self):
        from apps.bookings.follow_up import queue_refund, customer_follow_up
        from apps.bookings.models import BookingFollowUp
        from apps.bookings.tasks import recover_cancellation_refunds
        from apps.payments.models import PaymentRefund

        payment = self._recovery_attempt()
        Payment.objects.filter(pk=payment.pk).update(
            status=Payment.Status.PAID, razorpay_payment_id="pay_lost", paid_at=timezone.now(),
        )
        self.booking.status = Booking.Status.CANCELLED
        self.booking.cancelled_at = timezone.now()
        self.booking.save(update_fields=["status", "cancelled_at"])
        queue_refund(self.booking, platform=True)
        queue_refund(self.booking, platform=True)
        self.assertEqual(customer_follow_up(self.booking, advance_paid=True), "checking_refund")
        with patch("apps.payments.refunds.razorpay.Client") as gateway:
            gateway.return_value.payment.refund.side_effect = TimeoutError
            self.assertEqual(recover_cancellation_refunds(), 1)
            case = BookingFollowUp.objects.get(booking=self.booking)
            self.assertEqual(case.state, BookingFollowUp.State.REVIEW)
            # Replay a crashed claim after its lease ends.
            BookingFollowUp.objects.filter(pk=case.pk).update(
                state=BookingFollowUp.State.WORKING, next_attempt_at=timezone.now() - timedelta(seconds=1),
            )
            self.assertEqual(recover_cancellation_refunds(), 1)
            gateway.return_value.payment.refund.assert_called_once()
        refund = PaymentRefund.objects.get(booking=self.booking)
        self.assertEqual(refund.amount, Decimal("300.00"))
        self.assertEqual(refund.reason, PaymentRefund.Reason.PLATFORM_UNFULFILLED)
        self.assertEqual(refund.gateway_component_status, PaymentRefund.ComponentStatus.UNCERTAIN)
        self.assertEqual(customer_follow_up(self.booking, advance_paid=True), "refund_review")
        from apps.payments.refunds import reconcile_gateway_refund
        with self.captureOnCommitCallbacks(execute=True):
            reconcile_gateway_refund("rfnd_late", "refund.processed", "processed", 30000, refund.pk)
        case.refresh_from_db()
        self.assertEqual(case.state, BookingFollowUp.State.DONE)
        self.assertIsNone(customer_follow_up(self.booking, advance_paid=True))

    def test_split_refund_counts_only_returned_components(self):
        from apps.payments.customer_money import order_money
        from apps.payments.models import PaymentRefund
        from apps.payments.refunds import cancellation_estimate

        payment = Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.ADVANCE,
            amount=Decimal("220.00"), wallet_amount=Decimal("80.00"),
            method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
            raw_response={"service_allocation_v1": [{
                "order_item_id": self.item.pk, "booking_id": self.booking.pk,
                "total": "300.00", "wallet_amount": "80.00", "gateway_amount": "220.00",
            }]},
        )
        estimate = cancellation_estimate(self.booking, [payment], late_fee_percent=30)
        self.assertEqual(estimate, {
            "amount": "210.00", "fee": "90.00", "wallet_amount": "56.00", "gateway_amount": "154.00",
        })
        self.booking.status = Booking.Status.CANCELLED
        self.booking.save(update_fields=["status"])
        refund = PaymentRefund.objects.create(
            payment=payment, booking=self.booking, reason=PaymentRefund.Reason.CUSTOMER_CANCELLATION,
            amount=Decimal("210.00"), wallet_amount=Decimal("56.00"), gateway_amount=Decimal("154.00"),
            status=PaymentRefund.Status.PENDING,
            wallet_component_status=PaymentRefund.ComponentStatus.CREDITED,
            gateway_component_status=PaymentRefund.ComponentStatus.SUBMITTED,
            admin_note="internal-only",
        )
        details, _ = order_money(self.order, detail=True)
        summary, _ = order_money(self.order)
        self.assertEqual(details["money"], summary["money"])
        self.assertEqual(summary["money"]["net_paid"], "244.00")
        self.assertEqual(summary["money"]["refund_pending"], "154.00")
        self.assertEqual(summary["money"]["refunded"], "56.00")
        self.assertEqual(summary["money"]["due_now"], "0.00")
        self.assertFalse(summary["money"]["fully_paid"])
        self.assertNotIn("internal-only", str(details))
        refund.status = PaymentRefund.Status.FAILED
        refund.gateway_component_status = PaymentRefund.ComponentStatus.FAILED
        refund.save()
        failed, _ = order_money(self.order)
        self.assertEqual(failed["money"]["refund_review"], "154.00")
        self.assertEqual(failed["money"]["refund_pending"], "0.00")
        refund.status = PaymentRefund.Status.PROCESSED
        refund.gateway_component_status = PaymentRefund.ComponentStatus.PROCESSED
        refund.save()
        complete, _ = order_money(self.order)
        self.assertEqual(complete["money"]["net_paid"], "90.00")
        self.assertEqual(complete["money"]["refunded"], "210.00")

    def test_reversal_follows_previous_attempt_without_reducing_current_payment(self):
        from apps.payments.customer_money import order_money
        from apps.payments.verify_view import _update_automatic_reversal

        payment = Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.ADVANCE,
            amount=Decimal("300.00"), method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
            raw_response={"previous_attempts_v1": [{
                "status": "refunded", "transaction_id": "pay_previous", "online_amount": "298.00",
                "reversal_reference": "rfnd_previous", "reversal_status": "pending",
            }]},
        )
        event = {"notes": {"airway_payment_id": str(payment.pk)}, "payment_id": "pay_previous",
                 "id": "rfnd_previous", "amount": 29800}
        _update_automatic_reversal(event, "refund.processed")
        _update_automatic_reversal(event, "refund.failed")
        result, _ = order_money(self.order)
        self.assertEqual(result["money"]["reversed"], "298.00")
        self.assertEqual(result["money"]["reversal_pending"], "0.00")
        self.assertEqual(result["money"]["net_paid"], "300.00")

    def test_offer_rounding_does_not_over_allocate_across_small_lines(self):
        from apps.bookings.campaigns import _allocate_discount

        lines = [{"key": str(i), "remaining": Decimal("0.01")} for i in range(6)]
        allocated = _allocate_discount(lines, Decimal("0.03"))
        self.assertEqual(sum(allocated.values()), Decimal("0.03"))
        self.assertTrue(all(Decimal("0") <= value <= Decimal("0.01") for value in allocated.values()))

    def test_cod_balance_offsets_cash_retained_and_leaves_only_remaining_payout_withdrawable(self):
        from apps.bookings.models import BookingAssignment
        from apps.finance.models import FinanceJournal
        from apps.finance.services import (
            record_cod_cash_allocation,
            record_payment_capture,
            record_worker_earning_payout,
            settle_cod_cash_allocation,
        )
        from apps.workers.models import WorkerEarning

        now = timezone.now()
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = now
        self.booking.save(update_fields=["status", "completed_at", "updated_at"])
        BookingAssignment.objects.create(
            booking=self.booking,
            worker=self.worker,
            accepted_at=now,
        )
        Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal("300.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=now,
        )
        cod_payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("100.00"),
            method=Payment.Method.COD,
            status=Payment.Status.PAID,
            paid_at=now,
        )
        record_payment_capture(cod_payment, source="worker_cash_collection")
        earning = WorkerEarning.objects.create(
            worker=self.worker,
            booking=self.booking,
            payment=cod_payment,
            gross_amount=Decimal("1000.00"),
            net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.ON_HOLD,
            hold_reason="COD cash requires allocation.",
        )

        allocation = record_cod_cash_allocation(
            payment=cod_payment,
            worker=self.worker,
            earnings=[earning],
        )
        self.assertEqual(allocation.worker_cash_retained, Decimal("100.00"))
        self.assertEqual(allocation.airway_remittance_due, Decimal("0.00"))
        self.assertEqual(allocation.additional_worker_payout_due, Decimal("100.00"))

        settlement = settle_cod_cash_allocation(allocation=allocation)
        earning.refresh_from_db()
        self.assertEqual(earning.net_amount, Decimal("100.00"))
        self.assertEqual(earning.status, WorkerEarning.Status.AVAILABLE)
        self.assertEqual(earning.hold_reason, "")
        self.assertEqual(
            settle_cod_cash_allocation(allocation=allocation).pk,
            settlement.pk,
        )

        entries = list(settlement.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            sum((row.debit for row in entries), Decimal("0.00")),
            sum((row.credit for row in entries), Decimal("0.00")),
        )
        payout = record_worker_earning_payout(
            earning,
            payout_reference="UTR-COD-REMAINDER-1",
            paid_at=now,
        )
        self.assertIsNotNone(payout)
        self.assertEqual(
            FinanceJournal.objects.filter(
                idempotency_key=f"worker-earning:{earning.pk}:payout"
            ).count(),
            1,
        )
        # A replay after the earning is paid must not reapply its COD offset.
        self.assertEqual(
            settle_cod_cash_allocation(allocation=allocation).pk,
            settlement.pk,
        )

    def _verify_completion(self, booking):
        from apps.bookings.models import BookingCompletionOTP
        BookingCompletionOTP.objects.create(
            booking=booking, code_hash="unused", last_sent_at=timezone.now(),
            expires_at=timezone.now() + timedelta(minutes=5), verified_at=timezone.now(),
        )

    @override_settings(UNPAID_CHECKOUT_TIMEOUT_MINUTES=15)
    @patch("apps.payments.views.client.order.create")
    def test_expired_unpaid_order_cannot_open_gateway_before_cleanup_runs(self, gateway):
        from apps.payments.customer_money import order_money

        self.order.created_at = timezone.now() - timedelta(minutes=16)
        self.order.save(update_fields=["created_at"])
        with self.assertRaisesMessage(ValueError, "checkout expired"):
            create_or_get_order_payment(self.order, self.customer)
        gateway.assert_not_called()
        self.order.refresh_from_db()
        summary, _ = order_money(self.order)
        self.assertTrue(summary["checkout_expired"])
        self.assertFalse(summary["ready_for_advance"])
        self.assertEqual(summary["money"]["due_now"], "0.00")

    @override_settings(PAYMENT_TIMEOUT_MINUTES=5)
    @patch("apps.payments.views.client.order.create")
    def test_expired_attempt_waits_for_reconciliation(self, gateway):
        gateway.return_value = {"id": "order_timed_out"}
        advance, _, _ = create_or_get_order_payment(self.order, self.customer)
        Payment.objects.filter(pk=advance.pk).update(updated_at=timezone.now() - timedelta(minutes=6))
        with self.assertRaisesMessage(ValueError, "attempt timed out"):
            create_or_get_order_payment(self.order, self.customer)
        advance.refresh_from_db()
        self.assertEqual(advance.status, Payment.Status.PENDING)
        self.assertEqual(gateway.call_count, 1)

    def test_cancellation_terms_survive_config_changes_and_review_detects_a_new_fee(self):
        from apps.bookings.cancellation import booking_terms, applicable_percent
        from apps.payments.refunds import cancellation_review_matches

        terms = {"late_window_hours": 2, "late_fee_percent": 20}
        self.booking.pricing_snapshot["cancellation_policy_v1"] = terms
        self.assertEqual(booking_terms(self.booking, fallback={"late_fee_percent": 99}), terms)
        boundary = self.booking.scheduled_at - timedelta(hours=2)
        self.assertEqual(applicable_percent(terms, self.booking.scheduled_at, at=boundary), 20)
        self.assertEqual(applicable_percent(terms, self.booking.scheduled_at, at=boundary - timedelta(seconds=1)), 0)
        Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.ADVANCE,
            amount="300.00", method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
            raw_response={"service_allocation_v1": [{
                "booking_id": self.booking.pk, "order_item_id": self.item.pk, "total": "300.00",
                "gateway_amount": "300.00", "wallet_amount": "0.00",
            }]},
        )
        review = {str(self.booking.pk): {
            "amount": "300.00", "wallet_amount": "0.00", "gateway_amount": "300.00", "fee": "0.00",
        }}
        self.assertTrue(cancellation_review_matches(
            self.order, [self.booking], review, at=boundary - timedelta(seconds=1),
        ))
        self.assertFalse(cancellation_review_matches(self.order, [self.booking], review, at=boundary))

    @patch("apps.payments.views.client.order.create")
    def test_advance_is_30_percent_and_balance_is_locked_until_advance_and_completion(self, create_gateway_order):
        create_gateway_order.return_value = {"id": "order_advance_test"}
        advance, gateway_id, existed = create_or_get_order_payment(
            self.order, self.customer
        )
        self.assertFalse(existed)
        self.assertEqual(gateway_id, "order_advance_test")
        self.assertEqual(advance.stage, Payment.Stage.ADVANCE)
        self.assertEqual(advance.amount, Decimal("300.00"))
        self.assertEqual(
            self.order.metadata["payment_allocation_v1"]["balance_total"],
            "700.00",
        )

        with self.assertRaisesMessage(ValueError, "advance payment must be completed first"):
            create_or_get_order_payment(
                self.order,
                self.customer,
                stage=Payment.Stage.BALANCE,
            )

        advance.status = Payment.Status.PAID
        advance.save(update_fields=["status"])
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = timezone.now()
        self.booking.save(update_fields=["status", "completed_at"])
        with self.assertRaisesMessage(ValueError, "OTP verified"):
            create_or_get_order_payment(self.order, self.customer, stage=Payment.Stage.BALANCE)
        self._verify_completion(self.booking)

        create_gateway_order.return_value = {"id": "order_balance_test"}
        balance, balance_gateway_id, balance_existed = create_or_get_order_payment(
            self.order,
            self.customer,
            stage=Payment.Stage.BALANCE,
        )
        self.assertFalse(balance_existed)
        self.assertEqual(balance_gateway_id, "order_balance_test")
        self.assertEqual(balance.stage, Payment.Stage.BALANCE)
        self.assertEqual(balance.amount, Decimal("700.00"))

    @patch("apps.payments.views.client.order.create")
    @patch("razorpay.Client")
    @patch("apps.bookings.dispatcher.DispatcherService.dispatch_order")
    @override_settings(RAZORPAY_KEY_ID="rzp_test_airway", RAZORPAY_KEY_SECRET="test_payment_secret")
    def test_checkout_advance_amount_matches_discounted_order_through_verified_capture(
        self, dispatch_order, razorpay_client, create_gateway_order
    ):
        import hashlib
        import hmac
        from rest_framework.test import APIClient
        from apps.bookings.models import CustomerCampaign, CampaignRedemption

        # Checkout applies the campaign before calculating the staged payment:
        # ₹1,000 subtotal - ₹50 offer = ₹950 payable total.
        self.order.discount_amount = Decimal("50.00")
        self.order.total_amount = Decimal("950.00")
        self.item.line_total = Decimal("950.00")
        self.item.save(update_fields=["line_total", "updated_at"])
        self.order.save(update_fields=["discount_amount", "total_amount", "updated_at"])

        campaign = CustomerCampaign.objects.create(
            name="End-to-end checkout offer",
            is_active=True,
            booking_sequence=CustomerCampaign.BookingSequence.FIRST,
            discount_type=CustomerCampaign.DiscountType.FIXED,
            discount_value=Decimal("50.00"),
            minimum_subtotal=Decimal("0.00"),
            budget_amount=Decimal("100.00"),
            budget_reserved=Decimal("50.00"),
            max_redemptions_per_customer=1,
        )
        redemption = CampaignRedemption.objects.create(
            campaign=campaign,
            customer=self.customer,
            order=self.order,
            discount_amount=Decimal("50.00"),
            status=CampaignRedemption.Status.RESERVED,
        )

        create_gateway_order.return_value = {"id": "order_checkout_advance_950"}
        api_client = APIClient()
        api_client.force_authenticate(user=self.customer)
        create_response = api_client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.pk},
            format="json",
        )

        self.assertEqual(create_response.status_code, 200, create_response.data)
        self.assertEqual(create_response.data["payment_stage"], Payment.Stage.ADVANCE)
        self.assertEqual(create_response.data["total_amount"], "950.00")
        self.assertEqual(create_response.data["stage_amount"], "285.00")
        self.assertEqual(create_response.data["amount"], 28500)
        self.assertEqual(create_response.data["key_id"], "rzp_test_airway")
        self.assertEqual(create_gateway_order.call_args.kwargs["data"]["amount"], 28500)

        payment = Payment.objects.get(pk=create_response.data["payment_id"])
        self.assertEqual(payment.amount, Decimal("285.00"))
        self.order.refresh_from_db()
        self.assertEqual(
            self.order.metadata["payment_allocation_v1"]["balance_total"],
            "665.00",
        )

        razorpay_client.return_value.payment.fetch.return_value = {
            "id": "pay_checkout_advance_950",
            "order_id": "order_checkout_advance_950",
            "amount": 28500,
            "currency": "INR",
            "status": "captured",
            "fee": 590,
            "tax": 106,
        }
        message = "order_checkout_advance_950|pay_checkout_advance_950"
        signature = hmac.new(
            b"test_payment_secret",
            message.encode(),
            hashlib.sha256,
        ).hexdigest()
        verify_response = api_client.post(
            "/api/v1/payments/verify/",
            {
                "razorpay_order_id": "order_checkout_advance_950",
                "razorpay_payment_id": "pay_checkout_advance_950",
                "razorpay_signature": signature,
            },
            format="json",
        )

        self.assertEqual(verify_response.status_code, 200, verify_response.data)
        payment.refresh_from_db()
        self.order.refresh_from_db()
        campaign.refresh_from_db()
        redemption.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(payment.amount, Decimal("285.00"))
        self.assertEqual(payment.gateway_fee_amount, Decimal("5.90"))
        self.assertEqual(payment.gateway_fee_tax_amount, Decimal("1.06"))
        self.assertEqual(self.order.status, Order.Status.AWAITING_ASSIGNMENT)
        self.assertEqual(campaign.budget_reserved, Decimal("0.00"))
        self.assertEqual(campaign.budget_spent, Decimal("50.00"))
        self.assertEqual(redemption.status, CampaignRedemption.Status.REDEEMED)
        dispatch_order.assert_called_once()

        from apps.finance.models import FinanceJournal
        capture_journal = FinanceJournal.objects.get(idempotency_key=f"payment:{payment.pk}:capture")
        capture_lines = {row.account.code: (row.debit, row.credit) for row in capture_journal.entries.select_related("account")}
        self.assertEqual(capture_lines["1010"], (Decimal("285.00"), Decimal("0.00")))
        self.assertEqual(capture_lines["2030"], (Decimal("0.00"), Decimal("285.00")))
        fee_journal = FinanceJournal.objects.get(idempotency_key=f"payment:{payment.pk}:gateway-fee")
        fee_lines = {row.account.code: (row.debit, row.credit) for row in fee_journal.entries.select_related("account")}
        self.assertEqual(fee_lines["5000"], (Decimal("5.90"), Decimal("0.00")))
        self.assertEqual(fee_lines["1030"], (Decimal("1.06"), Decimal("0.00")))
        self.assertEqual(fee_lines["1010"], (Decimal("0.00"), Decimal("6.96")))

        duplicate_response = api_client.post(
            "/api/v1/payments/verify/",
            {"razorpay_order_id": "order_checkout_advance_950", "razorpay_payment_id": "pay_checkout_advance_950", "razorpay_signature": signature},
            format="json",
        )
        self.assertEqual(duplicate_response.status_code, 200)
        self.assertEqual(FinanceJournal.objects.filter(idempotency_key=f"payment:{payment.pk}:capture").count(), 1)
        self.assertEqual(FinanceJournal.objects.filter(idempotency_key=f"payment:{payment.pk}:gateway-fee").count(), 1)

    @patch("apps.payments.views.client.order.create")
    @patch("apps.bookings.dispatcher.DispatcherService.dispatch_order")
    def test_advance_payment_redeems_campaign_reservation(self, dispatch_order, create_gateway_order):
        from apps.bookings.models import CustomerCampaign, CampaignRedemption
        from apps.payments.verify_view import _process_verified_payment

        create_gateway_order.return_value = {"id": "order_campaign_advance"}
        advance, gateway_order_id, _ = create_or_get_order_payment(
            self.order, self.customer
        )
        campaign = CustomerCampaign.objects.create(
            name="Payment lifecycle offer",
            is_active=True,
            booking_sequence=CustomerCampaign.BookingSequence.FIRST,
            discount_type=CustomerCampaign.DiscountType.FIXED,
            discount_value=Decimal("50.00"),
            minimum_subtotal=Decimal("0.00"),
            budget_amount=Decimal("100.00"),
            budget_reserved=Decimal("50.00"),
            max_redemptions_per_customer=1,
        )
        redemption = CampaignRedemption.objects.create(
            campaign=campaign,
            customer=self.customer,
            order=self.order,
            discount_amount=Decimal("50.00"),
            status=CampaignRedemption.Status.RESERVED,
        )

        response = _process_verified_payment(
            advance, "pay_campaign_advance", gateway_order_id, self.customer, "test"
        )

        self.assertEqual(response.status_code, 200)
        advance.refresh_from_db()
        campaign.refresh_from_db()
        redemption.refresh_from_db()
        self.assertEqual(advance.status, Payment.Status.PAID)
        self.assertEqual(campaign.budget_reserved, Decimal("0.00"))
        self.assertEqual(campaign.budget_spent, Decimal("50.00"))
        self.assertEqual(redemption.status, CampaignRedemption.Status.REDEEMED)
        self.assertIsNotNone(redemption.redeemed_at)
        dispatch_order.assert_called_once()

    @patch("apps.payments.views.client.order.create")
    def test_completed_appointment_group_can_pay_balance_while_another_group_is_pending(self, create_gateway_order):
        create_gateway_order.side_effect = [
            {"id": "order_group_advance"},
            {"id": "order_group_a_balance"},
            {"id": "order_group_b_balance"},
        ]
        second_scheduled_at = timezone.localtime(
            timezone.now() + timedelta(days=2)
        ).replace(hour=12, minute=0, second=0, microsecond=0)
        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=second_scheduled_at,
            status=Booking.Status.PENDING,
            pricing_snapshot={"total": "1000.00"},
        )
        second_item = OrderItem.objects.create(
            order=self.order,
            booking=second_booking,
            quantity=1,
            line_total=Decimal("1000.00"),
        )
        self.order.subtotal = Decimal("2000.00")
        self.order.total_amount = Decimal("2000.00")
        self.order.save(update_fields=["subtotal", "total_amount", "updated_at"])
        group_a = AppointmentGroup.objects.create(
            order=self.order, group_number=1, scheduled_at=self.booking.scheduled_at
        )
        group_b = AppointmentGroup.objects.create(
            order=self.order, group_number=2, scheduled_at=second_booking.scheduled_at
        )
        self.booking.appointment_group = group_a
        self.booking.save(update_fields=["appointment_group", "updated_at"])
        second_booking.appointment_group = group_b
        second_booking.save(update_fields=["appointment_group", "updated_at"])

        advance, _, _ = create_or_get_order_payment(self.order, self.customer)
        advance.status = Payment.Status.PAID
        advance.save(update_fields=["status"])

        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = timezone.now()
        self.booking.save(update_fields=["status", "completed_at"])
        self._verify_completion(self.booking)

        group_a_balance, group_a_order_id, _ = create_or_get_order_payment(
            self.order,
            self.customer,
            stage=Payment.Stage.BALANCE,
            appointment_group=group_a,
        )
        self.assertEqual(group_a_order_id, "order_group_a_balance")
        self.assertEqual(group_a_balance.appointment_group_id, group_a.pk)
        self.assertEqual(group_a_balance.amount, Decimal("700.00"))

        with self.assertRaisesMessage(ValueError, "every active service in the appointment"):
            create_or_get_order_payment(
                self.order,
                self.customer,
                stage=Payment.Stage.BALANCE,
                appointment_group=group_b,
            )

        from apps.payments.verify_view import _process_verified_payment
        result = _process_verified_payment(
            group_a_balance,
            "pay_group_a",
            group_a_order_id,
            self.customer,
            "test",
        )
        self.assertEqual(result.status_code, 200)
        group_a_balance.refresh_from_db()
        self.assertEqual(group_a_balance.status, Payment.Status.PAID)
        self.order.refresh_from_db()
        self.assertNotEqual(self.order.status, Order.Status.PAID)
        from apps.payments.customer_money import order_money

        summary, per_group = order_money(self.order)
        self.assertFalse(summary["money"]["fully_paid"])
        self.assertFalse(summary["balance_paid"])
        self.assertEqual(summary["money"]["due_now"], "0.00")
        self.assertEqual(summary["money"]["due_later"], "700.00")
        self.assertTrue(per_group[group_a.pk]["balance_paid"])
        self.assertFalse(per_group[group_b.pk]["ready_for_balance"])

        second_booking.status = Booking.Status.COMPLETED
        second_booking.completed_at = timezone.now()
        second_booking.save(update_fields=["status", "completed_at"])
        self._verify_completion(second_booking)
        group_b_balance, group_b_order_id, _ = create_or_get_order_payment(
            self.order,
            self.customer,
            stage=Payment.Stage.BALANCE,
            appointment_group=group_b,
        )
        self.assertEqual(group_b_order_id, "order_group_b_balance")
        self.assertEqual(group_b_balance.appointment_group_id, group_b.pk)
        self.assertEqual(group_b_balance.amount, Decimal("700.00"))

    @patch("apps.payments.views.client.order.create")
    def test_balance_is_rejected_until_every_active_service_is_completed(self, create_gateway_order):
        create_gateway_order.return_value = {"id": "order_advance_pending"}
        advance, _, _ = create_or_get_order_payment(self.order, self.customer)
        advance.status = Payment.Status.PAID
        advance.save(update_fields=["status"])
        with self.assertRaisesMessage(ValueError, "every active service is completed"):
            create_or_get_order_payment(
                self.order,
                self.customer,
                stage=Payment.Stage.BALANCE,
            )

    def test_future_online_earning_offsets_prior_cod_cash_due_before_withdrawable_balance(self):
        from apps.bookings.models import BookingAssignment
        from apps.finance.models import CODCashAllocation, CODCashRemittanceOffset, FinanceJournal
        from apps.finance.services import (
            apply_worker_cod_remittance_offsets,
            record_cod_cash_allocation,
            record_payment_capture,
            record_worker_earning_payable,
            settle_cod_cash_allocation,
        )
        from apps.workers.models import WorkerEarning

        now = timezone.now()
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = now
        self.booking.save(update_fields=["status", "completed_at", "updated_at"])
        BookingAssignment.objects.create(booking=self.booking, worker=self.worker, accepted_at=now)
        cod_payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("300.00"),
            method=Payment.Method.COD,
            status=Payment.Status.PAID,
            paid_at=now,
        )
        cod_earning = WorkerEarning.objects.create(
            worker=self.worker,
            booking=self.booking,
            payment=cod_payment,
            gross_amount=Decimal("1000.00"),
            net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.ON_HOLD,
            hold_reason="Awaiting COD allocation",
        )
        record_payment_capture(cod_payment, source="worker_cash_collection")
        allocation = record_cod_cash_allocation(
            payment=cod_payment, worker=self.worker, earnings=[cod_earning],
        )
        settle_cod_cash_allocation(allocation=allocation)
        allocation.refresh_from_db()
        self.assertEqual(allocation.airway_remittance_due, Decimal("100.00"))
        self.assertEqual(allocation.status, CODCashAllocation.Status.PENDING)

        future_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            scheduled_at=self.booking.scheduled_at + timedelta(days=2),
            status=Booking.Status.COMPLETED,
            completed_at=now + timedelta(days=2),
            pricing_snapshot={"total": "1000.00"},
            worker_payout_snapshot={
                "pricing_model": "fixed_service_payout_v1",
                "total": "500.00",
                "configured": True,
                "currency": "INR",
            },
        )
        online_payment = Payment.objects.create(
            booking=future_booking,
            customer=self.customer,
            stage=Payment.Stage.LEGACY,
            amount=Decimal("500.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=now + timedelta(days=2),
        )
        future_earning = WorkerEarning.objects.create(
            worker=self.worker,
            booking=future_booking,
            payment=online_payment,
            gross_amount=Decimal("1000.00"),
            net_amount=Decimal("500.00"),
            status=WorkerEarning.Status.AVAILABLE,
            available_at=now + timedelta(days=2),
        )
        from django.core.exceptions import ValidationError
        from apps.workers.earnings import create_worker_withdrawal_request
        with self.assertRaises(ValidationError):
            create_worker_withdrawal_request(self.worker.pk)

        record_payment_capture(online_payment, source="test")
        record_worker_earning_payable(future_earning)
        apply_worker_cod_remittance_offsets(earning=future_earning)

        future_earning.refresh_from_db()
        allocation.refresh_from_db()
        self.assertEqual(future_earning.net_amount, Decimal("400.00"))
        self.assertEqual(future_earning.status, WorkerEarning.Status.AVAILABLE)
        self.assertEqual(allocation.status, CODCashAllocation.Status.RECONCILED)
        self.assertEqual(
            CODCashRemittanceOffset.objects.filter(allocation=allocation, earning=future_earning).count(),
            1,
        )
        offset = CODCashRemittanceOffset.objects.get(allocation=allocation, earning=future_earning)
        self.assertEqual(offset.amount, Decimal("100.00"))
        self.assertEqual(
            list(offset.journal.entries.select_related("account").order_by("line_number").values_list(
                "account__code", "debit", "credit"
            )),
            [("2000", Decimal("100.00"), Decimal("0.00")),
             ("1020", Decimal("0.00"), Decimal("100.00"))],
        )
        apply_worker_cod_remittance_offsets(earning=future_earning)
        self.assertEqual(
            CODCashRemittanceOffset.objects.filter(allocation=allocation, earning=future_earning).count(),
            1,
        )
        self.assertEqual(
            FinanceJournal.objects.filter(
                idempotency_key=f"cod-remittance-offset:{allocation.pk}:earning:{future_earning.pk}"
            ).count(),
            1,
        )

        from rest_framework.test import APIClient
        client = APIClient()
        client.force_authenticate(user=self.worker.user)
        earnings_response = client.get("/api/v1/workers/earnings/")
        self.assertEqual(earnings_response.status_code, 200)
        self.assertEqual(earnings_response.data["summary"]["earned"], "700.00")
        self.assertEqual(earnings_response.data["summary"]["available"], "400.00")
        self.assertEqual(earnings_response.data["summary"]["paid"], "200.00")
        self.assertEqual(earnings_response.data["summary"]["cod_remittance_due"], "0.00")
        self.assertEqual(earnings_response.data["summary"]["cod_remittance_adjusted"], "100.00")

    def test_future_cod_worker_payout_also_clears_older_cod_due_without_becoming_withdrawable(self):
        from apps.bookings.models import BookingAssignment
        from apps.finance.models import CODCashAllocation, CODCashRemittanceOffset
        from apps.finance.services import (
            record_cod_cash_allocation,
            record_payment_capture,
            settle_cod_cash_allocation,
        )
        from apps.workers.earnings import sync_worker_earning
        from apps.workers.models import WorkerEarning

        now = timezone.now()
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = now
        self.booking.save(update_fields=["status", "completed_at", "updated_at"])
        BookingAssignment.objects.create(booking=self.booking, worker=self.worker, accepted_at=now)
        first_payment = Payment.objects.create(
            order=self.order, customer=self.customer,
            stage=Payment.Stage.BALANCE, amount=Decimal("300.00"),
            method=Payment.Method.COD, status=Payment.Status.PAID, paid_at=now,
        )
        first_earning = WorkerEarning.objects.create(
            worker=self.worker, booking=self.booking, payment=first_payment,
            gross_amount=Decimal("1000.00"), net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.ON_HOLD, hold_reason="Awaiting COD allocation",
        )
        record_payment_capture(first_payment, source="worker_cash_collection")
        old_allocation = record_cod_cash_allocation(
            payment=first_payment, worker=self.worker, earnings=[first_earning],
        )
        settle_cod_cash_allocation(allocation=old_allocation)
        old_allocation.refresh_from_db()
        self.assertEqual(old_allocation.airway_remittance_due, Decimal("100.00"))

        future_booking = Booking.objects.create(
            customer=self.customer, address=self.address, service=self.service,
            variant=self.variant,
            scheduled_at=self.booking.scheduled_at + timedelta(days=2),
            status=Booking.Status.COMPLETED, completed_at=now + timedelta(days=2),
            pricing_snapshot={"total": "1000.00"},
            worker_payout_snapshot={
                "pricing_model": "fixed_service_payout_v1", "total": "200.00",
                "configured": True, "currency": "INR",
            },
        )
        future_order = Order.objects.create(
            customer=self.customer, address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            subtotal=Decimal("1000.00"), total_amount=Decimal("1000.00"),
        )
        OrderItem.objects.create(
            order=future_order, booking=future_booking, quantity=1,
            line_subtotal=Decimal("1000.00"), line_total=Decimal("1000.00"),
        )
        BookingAssignment.objects.create(
            booking=future_booking, worker=self.worker, accepted_at=now + timedelta(days=2),
        )
        future_payment = Payment.objects.create(
            order=future_order, customer=self.customer,
            stage=Payment.Stage.BALANCE, amount=Decimal("100.00"),
            method=Payment.Method.COD, status=Payment.Status.PAID,
            paid_at=now + timedelta(days=2),
        )
        future_earning = WorkerEarning.objects.create(
            worker=self.worker, booking=future_booking, payment=future_payment,
            gross_amount=Decimal("1000.00"), net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.ON_HOLD, hold_reason="Awaiting COD allocation",
        )
        record_payment_capture(future_payment, source="worker_cash_collection")
        new_allocation = record_cod_cash_allocation(
            payment=future_payment, worker=self.worker, earnings=[future_earning],
        )
        settle_cod_cash_allocation(allocation=new_allocation)

        future_earning.refresh_from_db()
        old_allocation.refresh_from_db()
        self.assertEqual(future_earning.net_amount, Decimal("0.00"))
        self.assertEqual(future_earning.status, WorkerEarning.Status.PAID)
        self.assertEqual(old_allocation.status, CODCashAllocation.Status.RECONCILED)
        self.assertEqual(
            CODCashRemittanceOffset.objects.filter(
                allocation=old_allocation, earning=future_earning,
            ).values_list("amount", flat=True).get(),
            Decimal("100.00"),
        )

        # A repeated completion/payment sync must not restore the original COD payout.
        replay = sync_worker_earning(future_booking.pk, future_payment.pk)
        replay.refresh_from_db()
        self.assertEqual(replay.net_amount, Decimal("0.00"))
        self.assertEqual(replay.status, WorkerEarning.Status.PAID)
        replayed_allocation = record_cod_cash_allocation(
            payment=future_payment, worker=self.worker, earnings=[replay],
        )
        self.assertEqual(replayed_allocation.pk, new_allocation.pk)
        self.assertEqual(
            CODCashRemittanceOffset.objects.filter(
                allocation=old_allocation, earning=future_earning,
            ).count(),
            1,
        )

    def test_admin_cod_cash_remittance_supports_partial_full_and_idempotent_receipts(self):
        from apps.bookings.models import BookingAssignment
        from apps.finance.models import CODCashAllocation, CODCashRemittance, FinanceJournal
        from apps.finance.services import (
            IdempotencyConflict, InvalidJournal, get_worker_cod_remittance_due,
            record_cod_cash_allocation, record_cod_cash_remittance,
            record_payment_capture, settle_cod_cash_allocation,
        )
        from apps.workers.models import WorkerEarning

        now = timezone.now()
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = now
        self.booking.save(update_fields=["status", "completed_at", "updated_at"])
        BookingAssignment.objects.create(booking=self.booking, worker=self.worker, accepted_at=now)
        cod_payment = Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.BALANCE,
            amount=Decimal("250.00"), method=Payment.Method.COD,
            status=Payment.Status.PAID, paid_at=now,
        )
        earning = WorkerEarning.objects.create(
            worker=self.worker, booking=self.booking, payment=cod_payment,
            gross_amount=Decimal("1000.00"), net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.ON_HOLD, hold_reason="Awaiting COD allocation",
        )
        record_payment_capture(cod_payment, source="worker_cash_collection")
        allocation = record_cod_cash_allocation(
            payment=cod_payment, worker=self.worker, earnings=[earning],
        )
        settle_cod_cash_allocation(allocation=allocation)
        allocation.refresh_from_db()
        self.assertEqual(allocation.airway_remittance_due, Decimal("50.00"))
        self.assertEqual(get_worker_cod_remittance_due(worker_id=self.worker.pk), Decimal("50.00"))

        admin_user = User.objects.create_user(
            phone="+919876543299", password="password123", is_staff=True,
        )
        first = record_cod_cash_remittance(
            allocation=allocation, amount="20.00", reference="utr-cod-remit-001",
            recorded_by=admin_user, received_at=now, note="First partial transfer",
        )
        self.assertEqual(first.reference, "UTR-COD-REMIT-001")
        self.assertEqual(get_worker_cod_remittance_due(worker_id=self.worker.pk), Decimal("30.00"))

        from rest_framework.test import APIClient
        client = APIClient()
        client.force_authenticate(user=self.worker.user)
        earnings_response = client.get("/api/v1/workers/earnings/")
        self.assertEqual(earnings_response.status_code, 200)
        self.assertEqual(earnings_response.data["summary"]["cod_remittance_due"], "30.00")
        self.assertEqual(earnings_response.data["summary"]["cod_cash_remitted"], "20.00")

        from django.core.exceptions import ValidationError
        first.note = "Tampered note"
        with self.assertRaises(ValidationError):
            first.save()
        with self.assertRaises(ValidationError):
            CODCashRemittance.objects.filter(pk=first.pk).update(note="Tampered")
        with self.assertRaises(ValidationError):
            first.delete()

        non_staff = User.objects.create_user(phone="+919876543298", password="password123")
        with self.assertRaises(InvalidJournal):
            record_cod_cash_remittance(
                allocation=allocation, amount="1.00", reference="UTR-NON-STAFF",
                recorded_by=non_staff,
            )

        allocation.refresh_from_db()
        self.assertEqual(allocation.status, CODCashAllocation.Status.PARTIALLY_REMITTED)

        replay = record_cod_cash_remittance(
            allocation=allocation, amount="20.00", reference="UTR-COD-REMIT-001",
            recorded_by=admin_user, received_at=now, note="Replay",
        )
        self.assertEqual(replay.pk, first.pk)
        self.assertEqual(CODCashRemittance.objects.filter(allocation=allocation).count(), 1)
        with self.assertRaises(InvalidJournal):
            record_cod_cash_remittance(
                allocation=allocation, amount="31.00", reference="UTR-COD-REMIT-OVER",
                recorded_by=admin_user,
            )

        second = record_cod_cash_remittance(
            allocation=allocation, amount="30.00", reference="UTR-COD-REMIT-002",
            recorded_by=admin_user, received_at=now + timedelta(minutes=5),
            note="Final settlement",
        )
        allocation.refresh_from_db()
        self.assertEqual(allocation.status, CODCashAllocation.Status.REMITTED)
        self.assertEqual(get_worker_cod_remittance_due(worker_id=self.worker.pk), Decimal("0.00"))
        self.assertEqual(CODCashRemittance.objects.filter(allocation=allocation).count(), 2)
        self.assertEqual(
            list(second.journal.entries.select_related("account").order_by("line_number").values_list(
                "account__code", "debit", "credit"
            )),
            [("1000", Decimal("30.00"), Decimal("0.00")),
             ("1020", Decimal("0.00"), Decimal("30.00"))],
        )
        self.assertEqual(
            FinanceJournal.objects.filter(
                idempotency_key=f"cod-cash-remittance:{allocation.pk}:UTR-COD-REMIT-002"
            ).count(),
            1,
        )
        with self.assertRaises(IdempotencyConflict):
            record_cod_cash_remittance(
                allocation=allocation, amount="19.00", reference="UTR-COD-REMIT-001",
                recorded_by=admin_user,
            )


    def test_refund_pauses_before_customer_credit_when_cod_cash_was_allocated(self):
        from apps.finance.models import CODCashAllocation, CODCashAllocationItem
        from apps.payments.models import PaymentRefund, RefundFinanceReview
        from apps.payments.refunds import process_payment_refund
        from apps.workers.models import WorkerEarning
        from apps.wallet.models import Wallet, WalletTransaction

        now = timezone.now()
        payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("100.00"),
            method=Payment.Method.COD,
            status=Payment.Status.PAID,
            paid_at=now,
        )
        earning = WorkerEarning.objects.create(
            worker=self.worker,
            booking=self.booking,
            payment=payment,
            gross_amount=Decimal("1000.00"),
            net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.AVAILABLE,
        )
        allocation = CODCashAllocation.objects.create(
            payment=payment,
            worker=self.worker,
            cash_collected=Decimal("100.00"),
            worker_cash_retained=Decimal("100.00"),
            airway_remittance_due=Decimal("0.00"),
            additional_worker_payout_due=Decimal("100.00"),
            cash_received_at=now,
        )
        CODCashAllocationItem.objects.create(
            allocation=allocation,
            earning=earning,
            worker_payout=Decimal("200.00"),
            worker_cash_retained=Decimal("100.00"),
            additional_worker_payout_due=Decimal("100.00"),
        )
        refund = PaymentRefund.objects.create(
            payment=payment,
            booking=self.booking,
            amount=Decimal("20.00"),
            wallet_amount=Decimal("20.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )

        wallet, _ = Wallet.objects.get_or_create(user=self.customer)
        balance_before = wallet.balance
        result = process_payment_refund(refund.pk)
        result.refresh_from_db()
        earning.refresh_from_db()
        wallet.refresh_from_db()
        self.assertEqual(result.status, PaymentRefund.Status.PENDING)
        self.assertIn("COD cash/offset history", result.failure_reason)
        self.assertEqual(wallet.balance, balance_before)
        self.assertFalse(WalletTransaction.objects.filter(
            wallet=wallet, reference_id=f"payment-refund:{refund.pk}:wallet",
            type=WalletTransaction.Type.REFUND,
            status=WalletTransaction.Status.COMPLETED,
        ).exists())
        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertIn("finance review", earning.hold_reason)
        review = RefundFinanceReview.objects.get(refund=refund)
        self.assertEqual(review.status, RefundFinanceReview.Status.OPEN)
        self.assertEqual(review.context_snapshot["cod_allocation_items"][0]["worker_cash_retained"], "100.00")

    def test_refund_pauses_before_customer_credit_when_worker_earning_is_paid(self):
        from apps.payments.models import PaymentRefund, RefundFinanceReview
        from apps.payments.refunds import process_payment_refund
        from apps.workers.models import WorkerEarning
        from apps.wallet.models import Wallet, WalletTransaction

        payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("100.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            razorpay_payment_id="pay_refund_finance_safety",
            paid_at=timezone.now(),
        )
        WorkerEarning.objects.create(
            worker=self.worker,
            booking=self.booking,
            payment=payment,
            gross_amount=Decimal("1000.00"),
            net_amount=Decimal("200.00"),
            status=WorkerEarning.Status.PAID,
            paid_at=timezone.now(),
            payout_reference="UTR-ALREADY-PAID",
        )
        refund = PaymentRefund.objects.create(
            payment=payment,
            booking=self.booking,
            amount=Decimal("20.00"),
            wallet_amount=Decimal("20.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )

        wallet, _ = Wallet.objects.get_or_create(user=self.customer)
        balance_before = wallet.balance
        result = process_payment_refund(refund.pk)
        result.refresh_from_db()
        wallet.refresh_from_db()
        self.assertEqual(result.status, PaymentRefund.Status.PENDING)
        self.assertIn("already reserved/paid", result.failure_reason)
        self.assertEqual(wallet.balance, balance_before)
        self.assertFalse(WalletTransaction.objects.filter(
            wallet=wallet, reference_id=f"payment-refund:{refund.pk}:wallet",
            type=WalletTransaction.Type.REFUND,
            status=WalletTransaction.Status.COMPLETED,
        ).exists())
        review = RefundFinanceReview.objects.get(refund=refund)
        self.assertEqual(review.status, RefundFinanceReview.Status.OPEN)
        self.assertEqual(review.context_snapshot["earnings"][0]["status"], WorkerEarning.Status.PAID)


class GatewayFeeSnapshotTests(TestCase):
    def test_records_confirmed_gateway_fee_and_fee_gst_in_rupees(self):
        from types import SimpleNamespace
        from apps.payments.verify_view import _record_gateway_fee_snapshot

        payment = SimpleNamespace(
            amount=Decimal("300.00"), gateway_fee_amount=None,
            gateway_fee_tax_amount=None, gateway_fee_recorded_at=None,
        )
        self.assertTrue(_record_gateway_fee_snapshot(payment, 590, 106))
        self.assertEqual(payment.gateway_fee_amount, Decimal("5.90"))
        self.assertEqual(payment.gateway_fee_tax_amount, Decimal("1.06"))
        recorded_at = payment.gateway_fee_recorded_at
        self.assertIsNotNone(recorded_at)
        self.assertFalse(_record_gateway_fee_snapshot(payment, 999, 999))
        self.assertEqual(payment.gateway_fee_amount, Decimal("5.90"))
        self.assertEqual(payment.gateway_fee_tax_amount, Decimal("1.06"))
        self.assertEqual(payment.gateway_fee_recorded_at, recorded_at)

    def test_missing_gateway_fee_is_not_misreported_as_zero(self):
        from types import SimpleNamespace
        from apps.payments.verify_view import _record_gateway_fee_snapshot

        payment = SimpleNamespace(
            amount=Decimal("300.00"), gateway_fee_amount=None,
            gateway_fee_tax_amount=None, gateway_fee_recorded_at=None,
        )
        self.assertFalse(_record_gateway_fee_snapshot(payment, None, None))
        self.assertIsNone(payment.gateway_fee_amount)
        self.assertIsNone(payment.gateway_fee_tax_amount)

    def test_wallet_only_payment_records_zero_gateway_cost(self):
        from types import SimpleNamespace
        from apps.payments.verify_view import _record_gateway_fee_snapshot

        payment = SimpleNamespace(
            amount=Decimal("0.00"), gateway_fee_amount=None,
            gateway_fee_tax_amount=None, gateway_fee_recorded_at=None,
        )
        self.assertTrue(_record_gateway_fee_snapshot(payment))
        self.assertEqual(payment.gateway_fee_amount, Decimal("0.00"))
        self.assertEqual(payment.gateway_fee_tax_amount, Decimal("0.00"))
