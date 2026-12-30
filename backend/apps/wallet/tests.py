import hashlib
import hmac
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from apps.wallet.models import Wallet, WalletTransaction, WalletReservation
from apps.accounts.models import Address
from apps.bookings.models import Booking, Order, OrderItem
from apps.catalog.models import Category, Service
from apps.core.models import City, Zone
from apps.payments.models import Payment
from apps.workers.models import WorkerProfile, WorkerService, WorkerZone, WorkerSchedule

User = get_user_model()


class WalletModelTest(TestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="9876543210", password="test123456")

    def test_wallet_created_automatically(self):
        wallet = Wallet.objects.get(user=self.user)
        self.assertEqual(wallet.balance, 0)
        self.assertEqual(wallet.pending_balance, 0)

    def test_deposit_increases_balance(self):
        wallet = Wallet.objects.get(user=self.user)
        wallet.deposit(500, description="Top-up")
        wallet.refresh_from_db()
        self.assertEqual(wallet.balance, 500)
        self.assertEqual(wallet.transactions.count(), 1)
        self.assertEqual(wallet.transactions.first().type, WalletTransaction.Type.CREDIT)

    def test_debit_decreases_balance(self):
        wallet = Wallet.objects.get(user=self.user)
        wallet.deposit(1000)
        wallet.debit(300, description="Payment")
        wallet.refresh_from_db()
        self.assertEqual(wallet.balance, 700)
        self.assertEqual(wallet.transactions.count(), 2)
        self.assertEqual(wallet.transactions.first().type, WalletTransaction.Type.DEBIT)


class WalletAPITest(TestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="9876543210", password="test123456")
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_balance_requires_authentication(self):
        client = APIClient()
        response = client.get("/api/v1/wallet/balance/")
        self.assertEqual(response.status_code, 401)

    def test_balance_returns_default_zero(self):
        response = self.client.get("/api/v1/wallet/balance/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["balance"], "0.00")

    @patch("apps.wallet.views.razorpay_client.order.create")
    def test_top_up_creates_server_side_razorpay_order(self, create_order):
        create_order.return_value = {"id": "order_wallet_123"}
        response = self.client.post(
            "/api/v1/wallet/top-up/",
            {"amount": "500.00", "reference_id": "client_cannot_choose_order"},
            format="json",
        )
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data["type"], "credit")
        self.assertEqual(response.data["status"], "pending")
        self.assertEqual(response.data["amount"], "500.00")
        self.assertEqual(response.data["amount_paise"], 50000)
        self.assertEqual(response.data["order_id"], "order_wallet_123")
        self.assertEqual(response.data["reference_id"], "order_wallet_123")
        create_order.assert_called_once()
        self.assertEqual(create_order.call_args.kwargs["data"]["amount"], 50000)

    @patch("apps.wallet.views.razorpay_client.order.create")
    def test_top_up_does_not_create_pending_credit_if_gateway_fails(self, create_order):
        create_order.side_effect = RuntimeError("gateway unavailable")
        response = self.client.post(
            "/api/v1/wallet/top-up/", {"amount": 500}, format="json"
        )
        self.assertEqual(response.status_code, 502)
        self.assertFalse(WalletTransaction.objects.filter(wallet__user=self.user).exists())

    def test_top_up_rejects_more_than_two_decimal_places(self):
        response = self.client.post(
            "/api/v1/wallet/top-up/", {"amount": "10.999"}, format="json"
        )
        self.assertEqual(response.status_code, 400)

    def test_top_up_rejects_invalid_amount(self):
        response = self.client.post(
            "/api/v1/wallet/top-up/",
            {"amount": -100},
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_top_up_requires_amount(self):
        response = self.client.post(
            "/api/v1/wallet/top-up/",
            {},
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_customer_wallet_has_no_cash_withdrawal_or_transfer_action(self):
        wallet = Wallet.objects.get(user=self.user)
        wallet.deposit(Decimal("250.00"))
        for action in ("withdraw", "cash-out", "transfer"):
            response = self.client.post(f"/api/v1/wallet/{action}/", {"amount": "100.00"}, format="json")
            self.assertIn(response.status_code, (403, 404, 405))
        wallet.refresh_from_db()
        self.assertEqual(wallet.balance, Decimal("250.00"))

    def test_customer_cannot_mint_wallet_refund_credit(self):
        response = self.client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": 42, "amount": 250, "reason": "Cancelled booking"},
            format="json",
        )
        self.assertEqual(response.status_code, 403)
        self.assertEqual(Wallet.objects.get(user=self.user).balance, Decimal("0.00"))

    def test_transactions_list_returns_user_transactions(self):
        wallet = Wallet.objects.get(user=self.user)
        wallet.deposit(100, description="Deposit")
        wallet.debit(50, description="Payment")

        response = self.client.get("/api/v1/wallet/transactions/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data), 2)

    def test_credit_endpoint_requires_admin(self):
        """Non-admin users should not be able to credit wallets."""
        response = self.client.post(
            "/api/v1/wallet/credit/",
            {"user_id": self.user.id, "amount": 300, "description": "Bonus", "reference_id": "bonus_1"},
            format="json",
        )
        self.assertEqual(response.status_code, 403)  # Forbidden for non-admin


class WalletCreditViewAdminTest(TestCase):
    """Test wallet credit functionality for admin users only."""

    def setUp(self):
        # Regular user
        self.customer = User.objects.create_user(phone="9876543211", password="test123456")
        # Admin user (is_staff=True)
        self.admin = User.objects.create_user(phone="9876543212", password="test123456", is_staff=True)
        from django.contrib.auth.models import Permission
        self.admin.user_permissions.add(Permission.objects.get(
            content_type__app_label="wallet", codename="add_wallettransaction",
        ))
        self.admin_client = APIClient()
        self.admin_client.force_authenticate(user=self.admin)

    def test_admin_can_credit_wallet(self):
        """Admin users should be able to credit wallets."""
        response = self.admin_client.post(
            "/api/v1/wallet/credit/",
            {"user_id": self.customer.id, "amount": 500, "description": "Bonus credit", "reference_id": "bonus_1"},
            format="json",
        )
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data["type"], "credit")
        self.assertEqual(response.data["status"], "completed")
        self.assertEqual(response.data["amount"], "500.00")

        wallet = Wallet.objects.get(user=self.customer)
        wallet.refresh_from_db()
        self.assertEqual(wallet.balance, 500)

    def test_manual_credit_is_idempotent_and_has_an_actor(self):
        from django.contrib.admin.models import LogEntry
        url = "/api/v1/wallet/credit/"
        data = {"user_id": self.customer.pk, "amount": "75.00", "description": "Adjustment", "reference_id": "req-42"}
        created = self.admin_client.post(url, data, format="json")
        self.assertEqual(created.status_code, 201)
        self.assertEqual(self.admin_client.post(url, data, format="json").status_code, 200)
        conflict = self.admin_client.post(url, {**data, "amount": "80.00"}, format="json")
        self.assertEqual(conflict.status_code, 409)
        self.assertEqual(Wallet.objects.get(user=self.customer).balance, Decimal("75.00"))
        self.assertEqual(LogEntry.objects.filter(user=self.admin, change_message__contains="req-42").count(), 1)

    def test_staff_without_wallet_permission_cannot_credit(self):
        staff = User.objects.create_user(phone="9876543299", password="test123456", is_staff=True)
        self.admin_client.force_authenticate(user=staff)
        response = self.admin_client.post("/api/v1/wallet/credit/", {
            "user_id": self.customer.pk, "amount": "75", "description": "Adjustment", "reference_id": "req-43",
        }, format="json")
        self.assertEqual(response.status_code, 403)

    def test_admin_cannot_credit_nonexistent_user(self):
        """Admin should get 404 when crediting non-existent user."""
        response = self.admin_client.post(
            "/api/v1/wallet/credit/",
            {"user_id": 99999, "amount": 300, "description": "Bonus", "reference_id": "bonus_2"},
            format="json",
        )
        self.assertEqual(response.status_code, 404)

    def test_credit_rejects_invalid_amount(self):
        """Admin credit should reject invalid amounts."""
        response = self.admin_client.post(
            "/api/v1/wallet/credit/",
            {"user_id": self.customer.id, "amount": -100, "description": "Bonus", "reference_id": "bonus_3"},
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_credit_requires_amount(self):
        """Admin credit requires amount field."""
        response = self.admin_client.post(
            "/api/v1/wallet/credit/",
            {"user_id": self.customer.id, "description": "Bonus", "reference_id": "bonus_4"},
            format="json",
        )
        self.assertEqual(response.status_code, 400)


@override_settings(RAZORPAY_KEY_SECRET="wallet-test-secret")
class WalletTopUpConfirmTest(TestCase):
    """Top-up confirmation must be owner-scoped and signature-verified."""

    def setUp(self):
        self.user = User.objects.create_user(phone="9876543213", password="test123456")
        self.other_user = User.objects.create_user(phone="9876543214", password="test123456")
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)
        self.wallet = Wallet.objects.get(user=self.user)
        self.pending = WalletTransaction.objects.create(
            wallet=self.wallet,
            type=WalletTransaction.Type.CREDIT,
            amount=Decimal("1000.00"),
            description="Wallet top-up",
            status=WalletTransaction.Status.PENDING,
            reference_id="order_wallet_abc",
        )

    def _signature(self, order_id="order_wallet_abc", payment_id="pay_xyz"):
        message = f"{order_id}|{payment_id}".encode()
        return hmac.new(b"wallet-test-secret", message, hashlib.sha256).hexdigest()

    def _confirm(self, client=None, **overrides):
        data = {
            "razorpay_order_id": "order_wallet_abc",
            "razorpay_payment_id": "pay_xyz",
            "razorpay_signature": self._signature(),
        }
        data.update(overrides)
        return (client or self.client).post(
            f"/api/v1/wallet/top-up/{self.pending.id}/confirm/",
            data,
            format="json",
        )

    def _capture(self, **overrides):
        return {
            "id": "pay_xyz", "order_id": "order_wallet_abc", "amount": 100000,
            "currency": "INR", "status": "captured", **overrides,
        }

    @patch("apps.wallet.views.razorpay_client.payment.fetch")
    def test_confirmation_requires_matching_capture(self, fetch):
        for changes in (
            {"amount": 99000}, {"currency": "USD"}, {"status": "authorized"},
            {"order_id": "order_other"}, {"id": "pay_other"}, {"amount_refunded": 100},
        ):
            with self.subTest(changes=changes):
                fetch.return_value = self._capture(**changes)
                self.assertEqual(self._confirm().status_code, 409)
                self.wallet.refresh_from_db()
                self.assertEqual(self.wallet.balance, Decimal("0.00"))
                self.pending.refresh_from_db()
                self.assertEqual(self.pending.status, WalletTransaction.Status.PENDING)

    @patch("apps.wallet.views.razorpay_client.order.create")
    def test_resume_reuses_only_own_pending_top_up_for_same_amount(self, create):
        data = {"amount": "1000.00", "resume_transaction_id": self.pending.id}
        response = self.client.post("/api/v1/wallet/top-up/", data, format="json")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["order_id"], self.pending.reference_id)
        self.assertEqual(response.data["id"], self.pending.id)
        changed = self.client.post("/api/v1/wallet/top-up/", {**data, "amount": "100.00"}, format="json")
        self.assertEqual(changed.status_code, 409)
        self.client.force_authenticate(user=self.other_user)
        denied = self.client.post("/api/v1/wallet/top-up/", data, format="json")
        self.assertEqual(denied.status_code, 409)
        create.assert_not_called()

    @patch("apps.wallet.views.razorpay_client.payment.fetch")
    def test_valid_signature_credits_wallet_once(self, fetch):
        fetch.return_value = self._capture()
        response = self._confirm()
        self.assertEqual(response.status_code, 200, response.data)
        self.wallet.refresh_from_db()
        self.pending.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("1000.00"))
        self.assertEqual(self.pending.status, WalletTransaction.Status.COMPLETED)
        self.assertEqual(self.pending.razorpay_payment_id, "pay_xyz")

        duplicate = self._confirm()
        self.assertEqual(duplicate.status_code, 200)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("1000.00"))
        fetch.assert_called_once_with("pay_xyz")

    def test_checkout_callback_is_idempotent_after_webhook_capture(self):
        from apps.wallet.views import complete_top_up_transaction

        completed = complete_top_up_transaction(
            self.pending.id,
            razorpay_payment_id="pay_xyz",
            user=self.user,
            razorpay_order_id="order_wallet_abc",
        )
        self.assertIsNotNone(completed)
        response = self._confirm()
        self.assertEqual(response.status_code, 200)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("1000.00"))

    def test_invalid_signature_does_not_credit_wallet(self):
        response = self._confirm(razorpay_signature="invalid")
        self.assertEqual(response.status_code, 400)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))
        self.pending.refresh_from_db()
        self.assertEqual(self.pending.status, WalletTransaction.Status.PENDING)

    def test_another_customer_cannot_confirm_top_up(self):
        other_client = APIClient()
        other_client.force_authenticate(user=self.other_user)
        response = self._confirm(client=other_client)
        self.assertEqual(response.status_code, 404)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))

    def test_wrong_razorpay_order_cannot_confirm_top_up(self):
        response = self._confirm(razorpay_order_id="order_someone_elses")
        self.assertEqual(response.status_code, 404)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))

    def test_confirm_requires_all_gateway_signature_fields(self):
        response = self.client.post(
            f"/api/v1/wallet/top-up/{self.pending.id}/confirm/",
            {"razorpay_payment_id": "pay_xyz"},
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_completed_credit_transaction_cannot_be_confirmed(self):
        self.pending.status = WalletTransaction.Status.COMPLETED
        self.pending.save(update_fields=["status"])
        response = self._confirm()
        self.assertEqual(response.status_code, 404)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))

@override_settings(RAZORPAY_WEBHOOK_SECRET="wallet-webhook-test-secret")
class WalletTopUpWebhookTest(TestCase):
    """Only a valid Razorpay capture webhook may settle a pending top-up."""

    def setUp(self):
        self.user = User.objects.create_user(phone="9876543215", password="test123456")
        self.wallet = Wallet.objects.get(user=self.user)
        self.wallet_tx = WalletTransaction.objects.create(
            wallet=self.wallet,
            type=WalletTransaction.Type.CREDIT,
            amount=Decimal("500.00"),
            description="Wallet top-up",
            status=WalletTransaction.Status.PENDING,
            reference_id="order_wallet_webhook",
        )

    def _post_capture(self, amount=50000, currency="INR"):
        import json
        from django.test import Client

        payload = {
            "event": "payment.captured",
            "payload": {
                "payment": {
                    "entity": {
                        "id": "pay_wallet_webhook",
                        "order_id": "order_wallet_webhook",
                        "amount": amount,
                        "currency": currency,
                        "status": "captured",
                    }
                }
            },
        }
        raw_body = json.dumps(payload).encode("utf-8")
        signature = hmac.new(
            b"wallet-webhook-test-secret", raw_body, hashlib.sha256
        ).hexdigest()
        return Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )

    def test_captured_webhook_credits_wallet(self):
        response = self._post_capture()
        self.assertEqual(response.status_code, 200)
        self.wallet.refresh_from_db()
        self.wallet_tx.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("500.00"))
        self.assertEqual(self.wallet_tx.status, WalletTransaction.Status.COMPLETED)
        self.assertEqual(self.wallet_tx.razorpay_payment_id, "pay_wallet_webhook")

    def test_wallet_webhook_amount_mismatch_does_not_credit(self):
        response = self._post_capture(amount=60000)
        self.assertEqual(response.status_code, 400)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))
        self.wallet_tx.refresh_from_db()
        self.assertEqual(self.wallet_tx.status, WalletTransaction.Status.PENDING)

    def test_wallet_webhook_currency_mismatch_does_not_credit(self):
        response = self._post_capture(currency="USD")
        self.assertEqual(response.status_code, 400)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("0.00"))

    def test_duplicate_wallet_capture_webhook_does_not_double_credit(self):
        first = self._post_capture()
        second = self._post_capture()
        self.assertEqual(first.status_code, 200)
        self.assertEqual(second.status_code, 200)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("500.00"))


class WalletRefundAdminTest(TestCase):
    """Admin refunds must be tied to a paid cancelled booking and its customer."""

    def setUp(self):
        self.customer = User.objects.create_user(phone="9876543216", password="test123456")
        self.admin = User.objects.create_user(
            phone="9876543217", password="test123456", is_staff=True
        )
        from django.contrib.auth.models import Permission
        self.admin.user_permissions.add(Permission.objects.get(
            content_type__app_label="wallet", codename="add_wallettransaction",
        ))
        self.admin_client = APIClient()
        self.admin_client.force_authenticate(user=self.admin)
        city = City.objects.create(name="Rawatbhata", state="Rajasthan")
        zone = Zone.objects.create(name="Test Zone", city=city, is_active=True)
        address = Address.objects.create(
            user=self.customer,
            label=Address.Label.HOME,
            house_details="House 1",
            landmark="Main road",
            full_address="Test address, Rawatbhata",
            zone=zone,
        )
        category = Category.objects.create(title="Cleaning", slug="refund-cleaning")
        service = Service.objects.create(category=category, title="Home Cleaning")
        self.booking = Booking.objects.create(
            customer=self.customer,
            address=address,
            service=service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CANCELLED,
            pricing_snapshot={"total": "250.00"},
        )
        Payment.objects.create(
            booking=self.booking,
            customer=self.customer,
            amount=Decimal("250.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
        )

    def test_admin_refund_credits_booking_customer_not_admin(self):
        response = self.admin_client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": self.booking.id, "amount": "200.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        customer_wallet = Wallet.objects.get(user=self.customer)
        admin_wallet = Wallet.objects.get(user=self.admin)
        self.assertEqual(customer_wallet.balance, Decimal("200.00"))
        self.assertEqual(admin_wallet.balance, Decimal("0.00"))
        self.assertFalse(admin_wallet.transactions.filter(
            type=WalletTransaction.Type.REFUND,
            status=WalletTransaction.Status.COMPLETED,
        ).exists())

    def test_refund_cannot_exceed_remaining_booking_amount(self):
        first = self.admin_client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": self.booking.id, "amount": "200.00"},
            format="json",
        )
        second = self.admin_client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": self.booking.id, "amount": "100.00"},
            format="json",
        )
        self.assertEqual(first.status_code, 201)
        self.assertEqual(second.status_code, 400)
        self.assertEqual(Wallet.objects.get(user=self.customer).balance, Decimal("200.00"))

    def test_order_refund_cannot_be_duplicated_through_direct_wallet_credit(self):
        from apps.bookings.models import Order, OrderItem

        order = Order.objects.create(
            customer=self.customer, address=self.booking.address, status=Order.Status.CANCELLED,
            subtotal=Decimal("250.00"), total_amount=Decimal("250.00"),
        )
        OrderItem.objects.create(order=order, booking=self.booking, line_total=Decimal("250.00"), quantity=1)
        response = self.admin_client.post(
            "/api/v1/wallet/refund/", {"booking_id": self.booking.pk, "amount": "100.00"}, format="json"
        )
        self.assertEqual(response.status_code, 409)
        self.assertEqual(Wallet.objects.get(user=self.customer).balance, Decimal("0.00"))

    def test_unpaid_booking_cannot_be_refunded(self):
        Payment.objects.filter(booking=self.booking).update(status=Payment.Status.FAILED)
        response = self.admin_client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": self.booking.id, "amount": "100.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertFalse(WalletTransaction.objects.filter(type=WalletTransaction.Type.REFUND).exists())

    def test_non_cancelled_booking_cannot_be_refunded(self):
        self.booking.status = Booking.Status.COMPLETED
        self.booking.save(update_fields=["status"])
        response = self.admin_client.post(
            "/api/v1/wallet/refund/",
            {"booking_id": self.booking.id, "amount": "100.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertFalse(WalletTransaction.objects.filter(type=WalletTransaction.Type.REFUND).exists())


class ParentOrderWalletPaymentTest(TestCase):
    """Wallet split payments must reserve, capture and release funds safely."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="9876543290", password="test123456"
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.customer)
        city = City.objects.create(name="Wallet City", state="Rajasthan", booking_enabled=True)
        zone = Zone.objects.create(name="Wallet Zone", city=city, is_active=True,
            coverage_polygon={"type": "Polygon", "coordinates": [[
                [72.8, 19], [72.95, 19], [72.95, 19.2], [72.8, 19.2], [72.8, 19],
            ]]})
        self.address = Address.objects.create(
            user=self.customer,
            label=Address.Label.HOME,
            house_details="House 1",
            landmark="Main road",
            full_address="Wallet test address", latitude=19.076, longitude=72.8777,
            zone=zone,
        )
        category = Category.objects.create(title="Wallet Services", slug="wallet-services")
        service = Service.objects.create(category=category, title="Wallet Test Service")
        scheduled_at = timezone.localtime(timezone.now() + timezone.timedelta(days=1)).replace(
            hour=12, minute=0, second=0, microsecond=0
        )
        self.booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=service,
            scheduled_at=scheduled_at,
            status=Booking.Status.PENDING,
            pricing_snapshot={"total": "1000.00"},
        )
        self.order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            subtotal=Decimal("1000.00"),
            total_amount=Decimal("1000.00"),
        )
        OrderItem.objects.create(
            order=self.order,
            booking=self.booking,
            quantity=1,
            line_subtotal=Decimal("1000.00"),
            line_total=Decimal("1000.00"),
        )
        self.wallet = Wallet.objects.get(user=self.customer)

        worker_user = User.objects.create_user(
            phone="9876543291", password="test123456"
        )
        worker = WorkerProfile.objects.create(
            user=worker_user, latitude=19.076, longitude=72.8777,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        WorkerService.objects.create(worker=worker, service=service)
        WorkerZone.objects.create(worker=worker, zone=zone)
        WorkerSchedule.objects.create(
            worker=worker,
            weekday=timezone.localtime(self.booking.scheduled_at).weekday(),
            is_active=True,
            start_time="00:00",
            end_time="23:59",
        )

    def _enable_balance(self):
        item = self.order.items.get()
        self.order.metadata = {"payment_allocation_v1": {
            "percentage": "30", "advance_total": "300.00", "balance_total": "700.00",
            "advance": [{"order_item_id": item.pk, "booking_id": self.booking.pk, "amount": "300.00"}],
            "balance": [{"order_item_id": item.pk, "booking_id": self.booking.pk, "amount": "700.00"}],
        }}
        self.order.save(update_fields=["metadata"])
        Payment.objects.create(
            order=self.order, customer=self.customer, stage=Payment.Stage.ADVANCE,
            amount=Decimal("300.00"), method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
            razorpay_order_id="order_prior_advance", razorpay_payment_id="pay_prior_advance",
            paid_at=timezone.now(),
        )
        self.booking.status = Booking.Status.COMPLETED
        self.booking.completed_at = timezone.now()
        self.booking.save(update_fields=["status", "completed_at"])
        from apps.bookings.models import BookingCompletionOTP
        BookingCompletionOTP.objects.create(
            booking=self.booking, code_hash="verified-fixture", verified_at=timezone.now(),
            last_sent_at=timezone.now(), expires_at=timezone.now() + timezone.timedelta(minutes=5),
        )

    @patch("apps.payments.views.client.order.create")
    def test_advance_wallet_requests_are_rejected_before_any_hold(self, create_order):
        self.wallet.deposit(Decimal("1000.00"))
        for params in (
            {"order_id": self.order.pk, "wallet_amount": "0.01"},
            {"order_id": self.order.pk, "wallet_amount": "300.00", "stage": "advance"},
            {"booking_id": self.booking.pk, "wallet_amount": "25.00"},
        ):
            with self.subTest(params=params):
                result = self.client.post("/api/v1/payments/create-order/", params, format="json")
                self.assertEqual(result.status_code, 400)
                self.assertIn("final balance", result.data["detail"])
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("1000.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))
        self.assertFalse(WalletReservation.objects.exists())
        self.assertFalse(Payment.objects.filter(order=self.order).exists())
        create_order.assert_not_called()

    def test_legacy_full_payment_cannot_consume_wallet(self):
        from apps.payments.views import create_or_get_order_payment

        with self.assertRaisesMessage(ValueError, "final balance"):
            create_or_get_order_payment(
                self.order, self.customer, wallet_amount="10.00", stage=Payment.Stage.LEGACY,
            )
        self.assertFalse(WalletReservation.objects.exists())

    @patch("razorpay.Client")
    def test_old_advance_callback_releases_hold_and_reverses_only_gateway_amount(self, gateway):
        from apps.payments.verify_view import _process_verified_payment
        from apps.wallet.services import reserve_wallet_amount

        self._enable_balance()
        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.ADVANCE)
        payment.status = Payment.Status.PENDING
        payment.razorpay_payment_id = ""
        payment.paid_at = None
        payment.amount = Decimal("200.00")
        payment.wallet_amount = Decimal("100.00")
        payment.save()
        with self.assertRaisesMessage(ValueError, "final balance"):
            reserve_wallet_amount(payment, Decimal("100.00"))
        self.wallet.balance = Decimal("400.00")
        self.wallet.pending_balance = Decimal("100.00")
        self.wallet.save()
        reservation = WalletReservation.objects.create(
            wallet=self.wallet, payment=payment, amount=Decimal("100.00"),
            status=WalletReservation.Status.RESERVED,
        )
        gateway.return_value.payment.fetch.return_value = {"amount_refunded": 0}
        gateway.return_value.payment.refund.return_value = {"id": "rfnd_old", "status": "processed"}
        for _ in range(2):
            result = _process_verified_payment(
                payment, "pay_old", payment.razorpay_order_id, self.customer, "webhook",
            )
            self.assertEqual(result.status_code, 200)
        self.wallet.refresh_from_db()
        payment.refresh_from_db()
        reservation.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.REFUNDED)
        self.assertEqual(reservation.status, WalletReservation.Status.RELEASED)
        self.assertEqual(self.wallet.balance, Decimal("500.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))
        gateway.return_value.payment.refund.assert_called_once()
        self.assertEqual(gateway.return_value.payment.refund.call_args.args[1]["amount"], 20000)

    @patch("apps.payments.views.client.order.create")
    def test_wallet_cannot_bypass_advance_by_requesting_balance_first(self, create_order):
        self.wallet.deposit(Decimal("1000.00"))
        result = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.pk, "stage": "balance", "wallet_amount": "700.00"},
            format="json",
        )
        self.assertEqual(result.status_code, 400)
        self.assertFalse(WalletReservation.objects.exists())
        self.assertFalse(self.order.payments.exists())
        create_order.assert_not_called()

    @patch("apps.payments.views.client.order.create")
    def test_single_booking_without_variant_charges_only_the_advance_once(self, create_order):
        self.assertIsNone(self.booking.variant_id)
        self.wallet.deposit(Decimal("1000.00"))
        create_order.return_value = {"id": "order_single_booking"}
        for _ in range(2):
            response = self.client.post(
                "/api/v1/payments/create-order/",
                {"booking_id": self.booking.pk},
                format="json",
            )
            self.assertEqual(response.status_code, 200, response.data)
            self.assertEqual(response.data["payment_stage"], Payment.Stage.ADVANCE)
            self.assertEqual(response.data["amount"], 30000)
            self.assertEqual(response.data["wallet_amount"], "0.00")
            self.assertEqual(response.data["airway_order_id"], self.order.pk)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("1000.00"))
        self.assertEqual(Payment.objects.filter(order=self.order).count(), 1)
        self.assertFalse(WalletReservation.objects.exists())
        create_order.assert_called_once()

    @patch("apps.payments.views.client.order.create")
    def test_zero_wallet_amount_preserves_full_razorpay_checkout(self, create_order):
        create_order.return_value = {"id": "order_wallet_zero"}
        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["amount"], 30000)
        self.assertEqual(response.data["wallet_amount"], "0.00")
        self.assertFalse(response.data["fully_paid_by_wallet"])
        payment = Payment.objects.get(order=self.order)
        self.assertEqual(payment.amount, Decimal("300.00"))
        self.assertEqual(payment.wallet_amount, Decimal("0.00"))
        self.assertFalse(WalletReservation.objects.filter(payment=payment).exists())
        create_order.assert_called_once()

    @patch("apps.payments.views.client.order.create")
    def test_partial_wallet_payment_reserves_only_requested_amount(self, create_order):
        create_order.return_value = {"id": "order_partial_wallet"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")

        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["amount"], 60000)
        self.assertEqual(response.data["wallet_amount"], "100.00")
        self.assertFalse(response.data["fully_paid_by_wallet"])
        create_order.assert_called_once()
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("100.00"))
        reservation = WalletReservation.objects.get(payment__order=self.order)
        self.assertEqual(reservation.status, WalletReservation.Status.RESERVED)
        self.assertEqual(reservation.amount, Decimal("100.00"))

    @patch("apps.payments.views.client.order.create")
    def test_insufficient_wallet_balance_rejects_without_creating_payment(self, create_order):
        self._enable_balance()
        self.wallet.deposit(Decimal("200.00"), description="Test top-up")
        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "250.00"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertFalse(Payment.objects.filter(order=self.order, stage=Payment.Stage.BALANCE).exists())
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("200.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))
        create_order.assert_not_called()

    @patch("apps.payments.views.client.order.create")
    def test_wallet_can_cover_entire_final_balance_once(self, create_order):
        self._enable_balance()
        self.wallet.deposit(Decimal("1000.00"), description="Test top-up")
        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "700.00"},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        self.assertTrue(response.data["fully_paid_by_wallet"])
        self.assertEqual(response.data["amount"], 0)
        create_order.assert_not_called()
        self.order.refresh_from_db()
        self.booking.refresh_from_db()
        self.wallet.refresh_from_db()
        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        reservation = WalletReservation.objects.get(payment=payment)
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(self.order.status, Order.Status.PAID)
        self.assertEqual(self.booking.status, Booking.Status.COMPLETED)
        self.assertEqual(reservation.status, WalletReservation.Status.CAPTURED)
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))


        duplicate = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "700.00"},
            format="json",
        )
        self.assertEqual(duplicate.status_code, 200, duplicate.data)
        self.assertTrue(duplicate.data["already_paid"])
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("300.00"))


    @override_settings(RAZORPAY_WEBHOOK_SECRET="order-wallet-webhook-secret")
    @patch("razorpay.Client")
    @patch("apps.payments.views.client.order.create")
    def test_late_capture_refunds_gateway_amount_if_released_wallet_funds_were_spent(
        self, create_order, razorpay_client
    ):
        import json
        from django.test import Client

        create_order.return_value = {"id": "order_wallet_refund_late"}
        gateway = razorpay_client.return_value
        gateway.payment.fetch.return_value = {"amount_refunded": 0}
        gateway.payment.refund.return_value = {"id": "rfnd_wallet_late"}
        self._enable_balance()
        self.wallet.deposit(Decimal("500.00"), description="Test top-up")
        started = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"},
            format="json",
        )
        self.assertEqual(started.status_code, 200, started.data)

        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        Payment.objects.filter(pk=payment.pk).update(
            updated_at=timezone.now() - timezone.timedelta(minutes=20)
        )
        from apps.bookings.tasks import timeout_pending_payments
        timeout_pending_payments()
        self.wallet.refresh_from_db()
        self.wallet.debit(Decimal("500.00"), description="Spent after reservation release")

        payload = {
            "event": "payment.captured",
            "payload": {"payment": {"entity": {
                "id": "pay_order_wallet_refund_late",
                "order_id": "order_wallet_refund_late",
                "amount": 60000,
                "currency": "INR",
                "status": "captured",
            }}},
        }
        raw_body = json.dumps(payload).encode("utf-8")
        signature = hmac.new(
            b"order-wallet-webhook-secret", raw_body, hashlib.sha256
        ).hexdigest()
        webhook_response = Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )

        self.assertEqual(webhook_response.status_code, 200)
        duplicate_webhook = Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )
        self.assertEqual(duplicate_webhook.status_code, 200)
        payment.refresh_from_db()
        self.order.refresh_from_db()
        self.wallet.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.REFUNDED)
        self.assertEqual(self.order.status, Order.Status.AWAITING_ASSIGNMENT)
        self.assertEqual(self.wallet.balance, Decimal("0.00"))
        gateway.payment.refund.assert_called_once()
        self.assertEqual(
            gateway.payment.refund.call_args.args[1]["amount"],
            60000,
        )

    @override_settings(RAZORPAY_WEBHOOK_SECRET="order-wallet-webhook-secret")
    @patch("apps.payments.views.client.order.create")
    def test_late_capture_re_reserves_released_wallet_funds_when_available(self, create_order):
        import json
        from django.test import Client

        create_order.return_value = {"id": "order_wallet_late_capture"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")
        started = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"},
            format="json",
        )
        self.assertEqual(started.status_code, 200, started.data)

        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        old_time = timezone.now() - timezone.timedelta(minutes=20)
        Payment.objects.filter(pk=payment.pk).update(updated_at=old_time)
        from apps.bookings.tasks import timeout_pending_payments
        timeout_pending_payments()

        payload = {
            "event": "payment.captured",
            "payload": {"payment": {"entity": {
                "id": "pay_order_wallet_late",
                "order_id": "order_wallet_late_capture",
                "amount": 60000,
                "currency": "INR",
                "status": "captured",
            }}},
        }
        raw_body = json.dumps(payload).encode("utf-8")
        signature = hmac.new(
            b"order-wallet-webhook-secret", raw_body, hashlib.sha256
        ).hexdigest()
        webhook_response = Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )

        self.assertEqual(webhook_response.status_code, 200)
        payment.refresh_from_db()
        self.wallet.refresh_from_db()
        latest_reservation = WalletReservation.objects.filter(
            payment=payment
        ).order_by("-created_at").first()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(latest_reservation.status, WalletReservation.Status.CAPTURED)
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))

    @override_settings(RAZORPAY_WEBHOOK_SECRET="order-wallet-webhook-secret")
    @patch("apps.payments.views.client.order.create")
    def test_failed_gateway_attempt_keeps_wallet_reservation_for_retry(self, create_order):
        import json
        from django.test import Client

        create_order.return_value = {"id": "order_wallet_failed_attempt"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")
        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)

        payload = {
            "event": "payment.failed",
            "payload": {"payment": {"entity": {
                "id": "pay_order_wallet_failed",
                "order_id": "order_wallet_failed_attempt",
                "amount": 60000,
                "currency": "INR",
                "status": "failed",
            }}},
        }
        raw_body = json.dumps(payload).encode("utf-8")
        signature = hmac.new(
            b"order-wallet-webhook-secret", raw_body, hashlib.sha256
        ).hexdigest()
        webhook_response = Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )

        self.assertEqual(webhook_response.status_code, 200)
        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        reservation = WalletReservation.objects.get(payment=payment)
        self.wallet.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PENDING)
        self.assertEqual(reservation.status, WalletReservation.Status.RESERVED)
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("100.00"))

    @override_settings(RAZORPAY_WEBHOOK_SECRET="order-wallet-webhook-secret")
    @patch("apps.payments.views.client.order.create")
    def test_partial_wallet_reservation_is_captured_by_verified_webhook(self, create_order):
        import json
        from django.test import Client

        create_order.return_value = {"id": "order_wallet_capture"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")
        response = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)

        payload = {
            "event": "payment.captured",
            "payload": {"payment": {"entity": {
                "id": "pay_order_wallet_capture",
                "order_id": "order_wallet_capture",
                "amount": 60000,
                "currency": "INR",
                "status": "captured",
            }}},
        }
        raw_body = json.dumps(payload).encode("utf-8")
        signature = hmac.new(
            b"order-wallet-webhook-secret", raw_body, hashlib.sha256
        ).hexdigest()
        webhook_response = Client().post(
            "/api/v1/payments/webhook/",
            data=raw_body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
        )

        self.assertEqual(webhook_response.status_code, 200)
        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        reservation = WalletReservation.objects.get(payment=payment)
        self.wallet.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(reservation.status, WalletReservation.Status.CAPTURED)
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))

    @patch("apps.payments.views.client.order.create")
    def test_timeout_releases_reservation_and_retry_reserves_again(self, create_order):
        create_order.return_value = {"id": "order_wallet_timeout"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")
        payload = {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"}
        started = self.client.post("/api/v1/payments/create-order/", payload, format="json")
        self.assertEqual(started.status_code, 200, started.data)

        payment = Payment.objects.get(order=self.order, stage=Payment.Stage.BALANCE)
        old_time = timezone.now() - timezone.timedelta(minutes=20)
        Payment.objects.filter(pk=payment.pk).update(updated_at=old_time)

        from apps.bookings.tasks import timeout_pending_payments
        timeout_pending_payments()

        payment.refresh_from_db()
        self.wallet.refresh_from_db()
        reservation = WalletReservation.objects.get(payment=payment)
        self.assertEqual(payment.status, Payment.Status.FAILED)
        self.assertEqual(reservation.status, WalletReservation.Status.RELEASED)
        self.assertEqual(self.wallet.balance, Decimal("400.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("0.00"))

        retried = self.client.post("/api/v1/payments/create-order/", payload, format="json")
        self.assertEqual(retried.status_code, 200, retried.data)
        payment.refresh_from_db()
        self.wallet.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PENDING)
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("100.00"))
        self.assertEqual(
            WalletReservation.objects.filter(
                payment=payment,
                status=WalletReservation.Status.RESERVED,
            ).count(),
            1,
        )

    @patch("apps.payments.views.client.order.create")
    def test_duplicate_checkout_does_not_reserve_wallet_twice(self, create_order):
        create_order.return_value = {"id": "order_wallet_duplicate"}
        self._enable_balance()
        self.wallet.deposit(Decimal("400.00"), description="Test top-up")
        payload = {"order_id": self.order.id, "stage": "balance", "wallet_amount": "100.00"}

        first = self.client.post("/api/v1/payments/create-order/", payload, format="json")
        second = self.client.post("/api/v1/payments/create-order/", payload, format="json")

        self.assertEqual(first.status_code, 200, first.data)
        self.assertEqual(second.status_code, 200, second.data)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("300.00"))
        self.assertEqual(self.wallet.pending_balance, Decimal("100.00"))
        self.assertEqual(WalletReservation.objects.filter(payment__order=self.order).count(), 1)
        create_order.assert_called_once()
