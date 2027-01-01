from datetime import timedelta
from decimal import Decimal

from django.core.exceptions import ValidationError
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from apps.accounts.models import Address, User
from apps.catalog.models import Category, Service
from apps.bookings.models import AppointmentGroup, Booking, BookingAssignment, BookingExtraWork, Order, OrderItem
from apps.payments.models import Payment, PaymentRefund, RefundFinanceReview
from apps.finance.models import FinanceJournal
from apps.workers.bank_fixtures import confirmed_bank
from apps.workers.earnings import (
    calculate_worker_earning_net,
    create_weekly_worker_settlements,
    create_worker_withdrawal_request,
    mark_worker_payout_settlement_paid,
    mark_worker_withdrawal_paid,
    reject_worker_withdrawal_request,
    sync_worker_earning,
)
from apps.workers.models import WorkerEarning, WorkerPayoutSettlement, WorkerProfile, WorkerWithdrawalRequest
from apps.wallet.models import Wallet, WalletTransaction


class WorkerEarningNetCalculationTests(TestCase):
    def test_fixed_payout_above_customer_gross_is_preserved_on_release(self):
        earning = type("Earning", (), {
            "booking": type("BookingSnapshot", (), {
                "worker_payout_snapshot": {
                    "pricing_model": "fixed_service_payout_v1",
                    "total": "120.00",
                }
            })(),
            "adjustment_amount": Decimal("0.00"),
            "gross_amount": Decimal("100.00"),
            "commission_amount": Decimal("0.00"),
        })()
        self.assertEqual(calculate_worker_earning_net(earning), Decimal("120.00"))

    def test_fixed_payout_release_keeps_audited_adjustment(self):
        earning = type("Earning", (), {
            "booking": type("BookingSnapshot", (), {
                "worker_payout_snapshot": {
                    "pricing_model": "admin_approved_quote_payout_v1",
                    "total": "120.00",
                }
            })(),
            "adjustment_amount": Decimal("-10.00"),
            "gross_amount": Decimal("100.00"),
            "commission_amount": Decimal("0.00"),
        })()
        self.assertEqual(calculate_worker_earning_net(earning), Decimal("110.00"))

    def test_legacy_commission_earning_keeps_existing_calculation(self):
        earning = type("Earning", (), {
            "booking": type("BookingSnapshot", (), {"worker_payout_snapshot": {}})(),
            "adjustment_amount": Decimal("-5.00"),
            "gross_amount": Decimal("100.00"),
            "commission_amount": Decimal("20.00"),
        })()
        self.assertEqual(calculate_worker_earning_net(earning), Decimal("75.00"))


class WorkerEarningLedgerTests(TestCase):
    def setUp(self):
        self.customer = User.objects.create_user(phone="+919800000101", name="Customer")
        self.worker_user = User.objects.create_user(phone="+919800000102", name="Worker")
        self.admin_user = User.objects.create_user(phone="+919800000103", name="Finance admin", is_staff=True)
        self.worker = WorkerProfile.objects.create(
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
        )
        self.bank_version = confirmed_bank(self.worker)
        category = Category.objects.create(title="Earning tests", slug="earning-tests")
        service = Service.objects.create(category=category, title="Test service", is_active=True)
        address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="House 1",
            landmark="Near test park",
            full_address="Test address",
        )
        self.booking = Booking.objects.create(
            customer=self.customer,
            address=address,
            service=service,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timedelta(days=1),
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": "100.00"},
            completed_at=timezone.now(),
        )
        BookingAssignment.objects.create(
            booking=self.booking,
            worker=self.worker,
            completed_at=timezone.now(),
        )
        self.payment = Payment.objects.create(
            booking=self.booking,
            customer=self.customer,
            stage=Payment.Stage.LEGACY,
            amount=Decimal("100.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=timezone.now(),
        )

    def test_verified_settlement_creates_net_worker_earning_once(self):
        first = sync_worker_earning(self.booking.pk, self.payment.pk)
        second = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(first.pk, second.pk)
        self.assertEqual(WorkerEarning.objects.filter(booking=self.booking).count(), 1)
        self.assertEqual(first.gross_amount, Decimal("100.00"))
        self.assertEqual(first.commission_rate, Decimal("20.00"))
        self.assertEqual(first.commission_amount, Decimal("20.00"))
        self.assertEqual(first.net_amount, Decimal("80.00"))
        self.assertEqual(first.status, WorkerEarning.Status.AVAILABLE)
        self.assertIsNotNone(first.available_at)


    def test_weekly_settlement_groups_earnings_and_pays_them_once(self):
        first_earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.booking.address,
            service=self.booking.service,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timedelta(days=1),
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": "200.00"},
            completed_at=timezone.now(),
        )
        BookingAssignment.objects.create(
            booking=second_booking, worker=self.worker, completed_at=timezone.now(),
        )
        second_payment = Payment.objects.create(
            booking=second_booking, customer=self.customer,
            stage=Payment.Stage.LEGACY, amount=Decimal("200.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )
        second_earning = sync_worker_earning(second_booking.pk, second_payment.pk)

        batches = create_weekly_worker_settlements(
            [first_earning.pk, second_earning.pk], created_by=self.admin_user,
        )
        self.assertEqual(len(batches), 1)
        batch = batches[0]
        self.assertEqual(batch.worker, self.worker)
        self.assertEqual(batch.total_amount, first_earning.net_amount + second_earning.net_amount)
        self.assertEqual(batch.earnings.count(), 2)
        self.assertEqual(create_weekly_worker_settlements(
            [first_earning.pk, second_earning.pk], created_by=self.admin_user,
        ), [])

        mark_worker_payout_settlement_paid(batch.pk, "UPI-WEEK-001", self.admin_user)
        batch.refresh_from_db()
        first_earning.refresh_from_db()
        second_earning.refresh_from_db()
        self.assertEqual(batch.status, WorkerPayoutSettlement.Status.PAID)
        self.assertEqual(batch.payout_reference, "UPI-WEEK-001")
        self.assertEqual(first_earning.status, WorkerEarning.Status.PAID)
        self.assertEqual(second_earning.status, WorkerEarning.Status.PAID)
        self.assertEqual(first_earning.payout_reference, "UPI-WEEK-001")
        self.assertEqual(second_earning.payout_reference, "UPI-WEEK-001")
        retried = mark_worker_payout_settlement_paid(batch.pk, "UPI-WEEK-001", self.admin_user)
        self.assertEqual(retried.pk, batch.pk)


    def test_weekly_settlement_is_visible_in_worker_api_and_admin_report(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        batch = create_weekly_worker_settlements(
            [earning.pk], created_by=self.admin_user,
        )[0]

        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker_user)
        response = worker_client.get("/api/v1/workers/earnings/")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["results"][0]["settlement_batch_id"], batch.pk)
        self.assertEqual(response.data["summary"]["available"], "0.00")
        self.assertEqual(response.data["summary"]["weekly"], "80.00")
        self.assertEqual(response.data["summary"]["earned"], "80.00")
        replay = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(replay.settlement_batch_id, batch.pk)
        self.assertEqual(
            response.data["results"][0]["settlement_period_start"],
            batch.period_start.isoformat(),
        )

        from django.contrib.auth.models import Permission
        from django.test import Client
        from django.urls import reverse

        permission = Permission.objects.get(
            content_type__app_label="workers",
            codename="manage_worker_payouts",
        )
        self.admin_user.user_permissions.add(permission)
        admin_client = Client()
        admin_client.force_login(self.admin_user)
        admin_response = admin_client.get(
            reverse("admin:workers_workerpayoutsettlement_change", args=[batch.pk])
        )
        self.assertEqual(admin_response.status_code, 200)
        self.assertContains(admin_response, str(self.booking.pk))

    def test_worker_api_returns_calculated_ledger_not_customer_gross(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        client = APIClient()
        client.force_authenticate(user=self.worker_user)

        response = client.get("/api/v1/workers/earnings/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data["results"]), 1)
        self.assertIsNone(response.data["next_offset"])
        self.assertEqual(response.data["results"][0]["gross_amount"], "100.00")
        self.assertEqual(response.data["results"][0]["commission_amount"], "20.00")
        self.assertEqual(response.data["results"][0]["net_amount"], "80.00")
        self.assertEqual(response.data["results"][0]["status"], WorkerEarning.Status.AVAILABLE)

    def test_worker_earning_history_paginates_with_stable_order_and_no_duplicates(self):
        sync_worker_earning(self.booking.pk, self.payment.pk)
        for index in range(51):
            booking = Booking.objects.create(
                customer=self.customer,
                address=self.booking.address,
                service=self.booking.service,
                booking_mode=Booking.BookingMode.SCHEDULED,
                scheduled_at=timezone.now() + timedelta(days=index + 2),
                status=Booking.Status.COMPLETED,
                pricing_snapshot={"total": "100.00"},
                completed_at=timezone.now(),
            )
            BookingAssignment.objects.create(
                booking=booking, worker=self.worker, completed_at=timezone.now(),
            )
            status_for_row = (
                WorkerEarning.Status.PENDING if index < 20 else
                WorkerEarning.Status.ON_HOLD if index < 30 else
                WorkerEarning.Status.PAID if index < 40 else
                WorkerEarning.Status.AVAILABLE
            )
            WorkerEarning.objects.create(
                worker=self.worker, booking=booking,
                gross_amount=Decimal("100.00"),
                commission_rate=Decimal("20.00"),
                commission_amount=Decimal("20.00"),
                net_amount=Decimal("80.00"),
                status=status_for_row,
            )

        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        first_page = client.get("/api/v1/workers/earnings/")
        second_page = client.get("/api/v1/workers/earnings/?offset=50")

        self.assertEqual(first_page.status_code, 200)
        self.assertEqual(len(first_page.data["results"]), 50)
        self.assertEqual(first_page.data["next_offset"], 50)
        self.assertEqual(second_page.status_code, 200)
        self.assertEqual(len(second_page.data["results"]), 2)
        self.assertIsNone(second_page.data["next_offset"])
        first_ids = {row["id"] for row in first_page.data["results"]}
        second_ids = {row["id"] for row in second_page.data["results"]}
        self.assertFalse(first_ids & second_ids)
        self.assertEqual(len(first_ids | second_ids), 52)
        self.assertTrue(all(row["earning_reference"] for row in first_page.data["results"] + second_page.data["results"]))
        self.assertEqual(first_page.data["summary"], {
            "earned": "1760.00",  # 10 paid and 12 available, excluding estimates and holds.
            "on_hold": "800.00",
            "unpriced": 0,
            "weekly": "0.00",
            "cash_kept": "0.00",
            "bank_paid": "800.00",
            "available": "960.00",
            "reserved": "0.00",
            "pending": "1600.00",
            "on_hold_gross": "1000.00",
            "paid": "800.00",
            "cod_remittance_due": "0.00",
            "cod_remittance_adjusted": "0.00",
            "cod_cash_remitted": "0.00",
        })
        self.assertEqual(second_page.data["summary"], first_page.data["summary"])

    def _add_available_earning(self, amount):
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.booking.address,
            service=self.booking.service,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": str(amount)},
            completed_at=timezone.now(),
        )
        return WorkerEarning.objects.create(
            worker=self.worker,
            booking=booking,
            gross_amount=amount,
            commission_amount=Decimal("0.00"),
            net_amount=amount,
            status=WorkerEarning.Status.AVAILABLE,
        )

    def _add_withdrawable_balance(self):
        sync_worker_earning(self.booking.pk, self.payment.pk)
        self._add_available_earning(Decimal("100.00"))
        self._add_available_earning(Decimal("100.00"))
        self._add_available_earning(Decimal("100.00"))
        self._add_available_earning(Decimal("100.00"))
        self._add_available_earning(Decimal("100.00"))
        return Decimal("580.00")

    def _payout_request(self, amount, balance, *, demo=True, previous=0, **extra):
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        return client.post("/api/v1/workers/earnings/", {
            "amount": amount, "expected_amount": amount, "expected_balance": balance,
            "bank_version": self.bank_version, "instant_demo": demo,
            "reviewed_after": previous, **extra,
        }, format="json")

    def _wallet(self):
        client = APIClient()
        # Use a fresh auth user rather than the fixture's cached worker profile.
        client.force_authenticate(user=User.objects.get(pk=self.worker_user.pk))
        return client.get("/api/v1/workers/earnings/").data

    def test_multiple_partial_payouts_then_full_keep_exact_earning_and_journals(self):
        row = self._add_available_earning(Decimal("1200.00"))
        previous = 0
        for amount, balance, left, paid in [
            ("100.25", "1200.00", "1099.75", "100.25"),
            ("599.75", "1099.75", "500.00", "700.00"),
            ("500.00", "500.00", "0.00", "1200.00"),
        ]:
            response = self._payout_request(amount, balance, previous=previous)
            self.assertEqual(response.status_code, 201, response.data)
            self.assertEqual(response.data["withdrawal"]["amount"], amount)
            self.assertEqual(self._payout_request(amount, balance, previous=previous).status_code, 409)
            previous = response.data["withdrawal"]["id"]
            page = self._wallet()
            self.assertEqual(page["summary"]["available"], left)
            self.assertEqual(page["summary"]["reserved"], "0.00")
            self.assertEqual(page["summary"]["bank_paid"], paid)
            self.assertEqual(page["summary"]["earned"], "1200.00")
            self.assertEqual(page["results"][0]["payout_before_offsets"], "1200.00")
        row.refresh_from_db()
        self.assertEqual(row.status, WorkerEarning.Status.PAID)
        self.assertEqual(row.withdrawal_history.count(), 3)
        self.assertEqual(row.partial_paid_amount, Decimal("700.00"))
        journals = FinanceJournal.objects.filter(source_type="worker_earning_payout", source_id=str(row.pk))
        self.assertEqual(journals.count(), 3)
        self.assertEqual(sum(j.entries.get(account__code="1000").credit for j in journals), Decimal("1200.00"))
        self.assertEqual(FinanceJournal.objects.get(
            idempotency_key=f"worker-earning:{row.pk}:payable"
        ).entries.get(account__code="2000").credit, Decimal("1200.00"))

    def test_threshold_is_on_balance_and_one_paise_can_be_requested(self):
        self._add_available_earning(Decimal("500.00"))
        response = self._payout_request("0.01", "500.00")
        self.assertEqual(response.status_code, 201, response.data)
        page = self._wallet()
        self.assertEqual(page["summary"]["available"], "499.99")
        self.assertEqual(page["withdrawal"]["lock_reason"], "minimum")
        self.assertEqual(self._payout_request("1.00", "499.99", previous=response.data["withdrawal"]["id"]).status_code, 409)
        self.assertEqual(WorkerWithdrawalRequest.objects.count(), 1)

    def test_partial_reservation_release_restores_the_wallet_and_preserves_snapshots(self):
        self._add_withdrawable_balance()
        result = self._payout_request("135.50", "580.00", demo=False)
        self.assertEqual(result.status_code, 201, result.data)
        withdrawal = WorkerWithdrawalRequest.objects.get()
        self.assertEqual(list(withdrawal.items.values_list("amount", flat=True)), [Decimal("80"), Decimal("55.50")])
        page = self._wallet()
        self.assertEqual(page["summary"]["available"], "444.50")
        self.assertEqual(page["summary"]["reserved"], "135.50")
        self.assertEqual(page["summary"]["earned"], "580.00")
        self.assertEqual(page["withdrawal"]["lock_reason"], "requested")
        self.assertEqual(WorkerEarning.objects.filter(status="available").count(), 4)
        reject_worker_withdrawal_request(withdrawal.pk, "Bank review", self.admin_user)
        page = self._wallet()
        self.assertEqual(page["summary"]["available"], "580.00")
        self.assertEqual(page["summary"]["reserved"], "0.00")
        self.assertEqual(page["withdrawal"]["lock_reason"], "locked")
        self.assertFalse(WorkerEarning.objects.filter(reservation_remainder__gt=0).exists())
        self.assertEqual(withdrawal.items.count(), 2)

    def test_partial_payment_survives_callback_and_only_tail_enters_weekly_batch(self):
        self._add_withdrawable_balance()
        result = self._payout_request("30.50", "580.00", demo=False)
        self.assertEqual(result.status_code, 201, result.data)
        withdrawal = WorkerWithdrawalRequest.objects.get()
        for _ in range(2):
            mark_worker_withdrawal_paid(withdrawal.pk, "UTR-PART", self.admin_user)
        row = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(row.net_amount, Decimal("49.50"))
        self.assertEqual(calculate_worker_earning_net(row), Decimal("49.50"))
        self.assertIsNone(row.withdrawal_request_id)
        self.assertEqual(self._wallet()["summary"]["available"], "549.50")
        batch, = create_weekly_worker_settlements([row.pk], created_by=self.admin_user)
        self.assertEqual(batch.total_amount, Decimal("49.50"))
        mark_worker_payout_settlement_paid(batch.pk, "UTR-TAIL", self.admin_user)
        self.assertEqual(self._wallet()["summary"]["bank_paid"], "80.00")
        self.assertEqual(self._wallet()["summary"]["earned"], "580.00")

    def test_split_rejects_invalid_and_stale_amounts_without_side_effects(self):
        self._add_withdrawable_balance()
        for amount in [None, "", "NaN", "0.01e2", "-0.01", "0.00", "1.111", "580.01", True]:
            with self.subTest(amount=amount):
                self.assertIn(self._payout_request(amount, "580.00").status_code, (400, 409))
        self.assertEqual(self._payout_request("12.00", "581.00").status_code, 409)
        self.assertEqual(self._payout_request("12.00", "580.00", expected_amount="200.00").status_code, 409)
        self.assertEqual(self._payout_request("12.00", "580.00", bank_version="stale").status_code, 409)
        self.assertFalse(WorkerWithdrawalRequest.objects.exists())
        self.assertEqual(self._wallet()["summary"]["available"], "580.00")

    def test_partial_payout_freezes_remaining_balance_during_refund(self):
        from apps.payments.refunds import process_payment_refund
        from apps.finance.services import create_worker_recovery_case, InvalidJournal
        self._add_withdrawable_balance()
        self.assertEqual(self._payout_request("10.25", "580.00").status_code, 201)
        row = WorkerEarning.objects.get(booking=self.booking)
        refund = PaymentRefund.objects.create(
            payment=self.payment, booking=self.booking, amount=Decimal("20.00"),
            wallet_amount=Decimal("20.00"), gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT, status=PaymentRefund.Status.PENDING,
        )
        process_payment_refund(refund.pk)
        review = RefundFinanceReview.objects.get(refund=refund)
        row.refresh_from_db()
        self.assertEqual(row.status, WorkerEarning.Status.ON_HOLD)
        self.assertEqual(row.net_amount, Decimal("69.75"))
        self.assertEqual(self._wallet()["withdrawal"]["lock_reason"], "finance_review")
        self.assertEqual(review.context_snapshot["earnings"][0]["partial_paid_amount"], "10.25")
        def recovery(amount):
            return create_worker_recovery_case(
                refund_review=review, worker=self.worker, items=[{"earning_id": row.pk, "amount": amount}],
                created_by=self.admin_user, note="Verified partial transfer",
            )
        with self.assertRaises(InvalidJournal):
            recovery("10.26")
        self.assertEqual(recovery("10.25").total_amount, Decimal("10.25"))

    def test_request_must_match_reviewed_balance_and_excludes_zero_rows(self):
        self._add_withdrawable_balance()
        zero = self._add_available_earning(Decimal("0.00"))
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        path = "/api/v1/workers/earnings/"
        review = client.get(path).data
        self.assertTrue(review["withdrawal"]["can_request"])
        payload = {"bank_version": self.bank_version, "expected_amount": review["summary"]["available"]}
        self._add_available_earning(Decimal("0.01"))
        self.assertEqual(client.post(path, payload, format="json").status_code, 409)
        self.assertFalse(WorkerWithdrawalRequest.objects.exists())
        payload["expected_amount"] = "580.01"
        response = client.post(path, payload, format="json")
        self.assertIn(response.status_code, (200, 201), response.data)
        zero.refresh_from_db()
        self.assertIsNone(zero.withdrawal_request_id)
        review = client.get(path).data
        self.assertEqual(review["summary"]["reserved"], "580.01")
        self.assertEqual(review["summary"]["earned"], "580.01")
        self.assertEqual(review["withdrawal"]["lock_reason"], "requested")

    def test_cancelled_and_unassigned_estimates_leave_history(self):
        estimate = self._add_available_earning(Decimal("100.00"))
        estimate.status = WorkerEarning.Status.PENDING
        estimate.save()
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        path = "/api/v1/workers/earnings/"
        self.assertEqual(client.get(path).data["results"], [])
        BookingAssignment.objects.create(booking=estimate.booking, worker=self.worker)
        self.assertEqual(client.get(path).data["summary"]["pending"], "100.00")
        estimate.booking.status = Booking.Status.CANCELLED
        estimate.booking.save()
        self.assertEqual(client.get(path).data["summary"]["pending"], "0.00")

    def test_stale_bank_cannot_reserve_job_earnings(self):
        self._add_withdrawable_balance()
        with self.assertRaisesMessage(ValidationError, "Bank details changed"):
            create_worker_withdrawal_request(self.worker.pk, bank_version="old")
        self.assertFalse(WorkerWithdrawalRequest.objects.filter(worker=self.worker).exists())
        self.assertFalse(WorkerEarning.objects.filter(worker=self.worker, status="reserved").exists())

    def test_instant_demo_pays_once_and_leaves_next_balance_unlocked(self):
        self._add_withdrawable_balance()
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        path = "/api/v1/workers/earnings/"
        payload = {"instant_demo": True, "reviewed_after": 0, "bank_version": self.bank_version,
                   "expected_amount": "580.00"}
        with self.settings(AIRWAY_PRODUCTION=True):
            self.assertEqual(client.post(path, payload, format="json").status_code, 409)
        self.assertFalse(WorkerWithdrawalRequest.objects.exists())
        response = client.post(path, payload, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        payment = WorkerWithdrawalRequest.objects.get()
        self.assertEqual(payment.status, WorkerWithdrawalRequest.Status.PAID)
        self.assertTrue(payment.payout_reference.startswith("DEMO-JOB-"))
        self.assertFalse(payment.earnings.exclude(status=WorkerEarning.Status.PAID).exists())
        self.worker.refresh_from_db()
        self.assertFalse(self.worker.withdrawal_locked)
        self.assertEqual(client.get(path).data["summary"]["available"], "0.00")
        self._add_available_earning(Decimal("580.00"))
        self.assertEqual(client.post(path, payload, format="json").status_code, 409)
        self.assertEqual(WorkerWithdrawalRequest.objects.count(), 1)
        self.assertEqual(client.get(path).data["summary"]["available"], "580.00")

    def test_worker_withdrawal_requires_five_hundred_available(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        client = APIClient()
        client.force_authenticate(user=self.worker_user)

        response = client.post("/api/v1/workers/earnings/", {"bank_version": self.bank_version}, format="json")

        self.assertEqual(response.status_code, 409)
        self.assertIn("Minimum withdrawal balance", response.data["detail"])
        earning.refresh_from_db()
        self.worker.refresh_from_db()
        self.assertEqual(earning.status, WorkerEarning.Status.AVAILABLE)
        self.assertFalse(self.worker.withdrawal_locked)

    def test_worker_withdrawal_reserves_entire_balance_and_locks_repeat_request(self):
        self._add_withdrawable_balance()
        client = APIClient()
        client.force_authenticate(user=self.worker_user)

        response = client.post("/api/v1/workers/earnings/", {"bank_version": self.bank_version}, format="json")

        self.assertEqual(response.status_code, 201)
        withdrawal = WorkerWithdrawalRequest.objects.get(pk=response.data["withdrawal"]["id"])
        self.assertEqual(withdrawal.amount, Decimal("580.00"))
        self.assertEqual(withdrawal.status, WorkerWithdrawalRequest.Status.PENDING)
        self.assertIn("••2411", withdrawal.payout_destination)
        self.assertIn("DEMO", withdrawal.payout_destination)
        self.assertEqual(withdrawal.earnings.count(), 6)
        self.assertEqual(withdrawal.items.count(), 6)
        self.assertEqual(
            WorkerEarning.objects.filter(
                withdrawal_request=withdrawal,
                status=WorkerEarning.Status.RESERVED,
            ).count(),
            6,
        )
        self.worker.refresh_from_db()
        self.assertTrue(self.worker.withdrawal_locked)

        second_request = client.post("/api/v1/workers/earnings/", {"bank_version": self.bank_version}, format="json")
        self.assertEqual(second_request.status_code, 409)

        wallet = client.get("/api/v1/workers/earnings/")
        self.assertEqual(wallet.data["summary"]["available"], "0.00")
        self.assertEqual(wallet.data["summary"]["reserved"], "580.00")
        self.assertTrue(wallet.data["withdrawal"]["locked"])
        self.assertFalse(wallet.data["withdrawal"]["can_request"])

    def test_payment_sync_preserves_pending_withdrawal_reservation(self):
        self._add_withdrawable_balance()
        withdrawal = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)

        earning = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(earning.status, WorkerEarning.Status.RESERVED)
        self.assertEqual(earning.withdrawal_request_id, withdrawal.pk)
        self.assertEqual(withdrawal.amount, Decimal("580.00"))

    def test_refund_during_withdrawal_blocks_payment_and_rejection_keeps_earning_on_hold(self):
        from apps.payments.models import RefundFinanceReview

        self._add_withdrawable_balance()
        withdrawal = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)
        refund = PaymentRefund.objects.create(
            payment=self.payment,
            booking=self.booking,
            amount=Decimal("10.00"),
            wallet_amount=Decimal("10.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )
        RefundFinanceReview.objects.create(
            refund=refund,
            reason="Worker withdrawal overlaps a protected refund.",
            context_snapshot={"earnings": [{"earning_id": 1, "status": WorkerEarning.Status.RESERVED}]},
        )

        held_earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(held_earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertEqual(held_earning.withdrawal_request_id, withdrawal.pk)
        with self.assertRaises(ValidationError):
            mark_worker_withdrawal_paid(withdrawal.pk, "UTR-SHOULD-BLOCK", self.admin_user)

        reject_worker_withdrawal_request(
            withdrawal.pk, "Refund needs finance reconciliation.", self.admin_user,
        )
        held_earning.refresh_from_db()
        self.assertEqual(held_earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertIsNone(held_earning.withdrawal_request_id)
        self.assertEqual(
            WorkerEarning.objects.filter(worker=self.worker, status=WorkerEarning.Status.AVAILABLE).count(),
            5,
        )
        self.worker.refresh_from_db()
        self.assertTrue(self.worker.withdrawal_locked)
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        data = client.get("/api/v1/workers/earnings/").data
        self.assertEqual(data["withdrawal"]["lock_reason"], "finance_review")
        self.assertFalse(data["withdrawal"]["can_request"])

    def test_admin_paid_withdrawal_marks_reserved_earnings_paid_and_is_idempotent(self):
        self._add_withdrawable_balance()
        withdrawal = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)

        paid = mark_worker_withdrawal_paid(
            withdrawal.pk, "UTR-AIRWAY-001", self.admin_user,
        )
        paid_again = mark_worker_withdrawal_paid(
            withdrawal.pk, "UTR-AIRWAY-001", self.admin_user,
        )

        self.assertEqual(paid.pk, paid_again.pk)
        self.assertEqual(paid.status, WorkerWithdrawalRequest.Status.PAID)
        self.assertEqual(paid.payout_reference, "UTR-AIRWAY-001")
        self.assertIsNotNone(paid.paid_at)
        self.assertEqual(
            WorkerEarning.objects.filter(
                withdrawal_request=withdrawal,
                status=WorkerEarning.Status.PAID,
                payout_reference="UTR-AIRWAY-001",
            ).count(),
            6,
        )
        self.worker.refresh_from_db()
        self.assertTrue(self.worker.withdrawal_locked)
        with self.assertRaises(ValidationError):
            mark_worker_withdrawal_paid(withdrawal.pk, "DIFFERENT-UTR", self.admin_user)

    def test_rejected_withdrawal_restores_balance_but_stays_locked_until_admin_unlocks(self):
        self._add_withdrawable_balance()
        withdrawal = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)

        rejected = reject_worker_withdrawal_request(
            withdrawal.pk, "Bank details need verification.", self.admin_user,
        )

        self.assertEqual(rejected.status, WorkerWithdrawalRequest.Status.REJECTED)
        self.assertEqual(withdrawal.items.count(), 6)
        self.assertEqual(withdrawal.earnings.count(), 0)
        self.assertEqual(
            WorkerEarning.objects.filter(
                status=WorkerEarning.Status.AVAILABLE,
                withdrawal_request__isnull=True,
                worker=self.worker,
            ).count(),
            6,
        )
        self.worker.refresh_from_db()
        self.assertTrue(self.worker.withdrawal_locked)
        with self.assertRaises(ValidationError):
            create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)

        self.worker.withdrawal_locked = False
        self.worker.save(update_fields=["withdrawal_locked", "updated_at"])
        next_request = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)
        self.assertEqual(next_request.amount, Decimal("580.00"))

    def test_worker_earning_history_rejects_negative_offset(self):
        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        response = client.get("/api/v1/workers/earnings/?offset=-1")
        self.assertEqual(response.status_code, 400)

    def test_commission_snapshot_is_not_rewritten_after_rate_change(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.worker.commission_rate = Decimal("30.00")
        self.worker.save(update_fields=["commission_rate", "updated_at"])

        retried = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(retried.commission_rate, Decimal("20.00"))
        self.assertEqual(retried.commission_amount, Decimal("20.00"))
        self.assertEqual(retried.net_amount, Decimal("80.00"))

    def test_acceptance_retry_never_reopens_a_settled_earning(self):
        from apps.workers.earnings import snapshot_worker_earning_for_assignment
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        snapshot_worker_earning_for_assignment(self.booking, self.worker)
        earning.refresh_from_db()
        self.assertEqual(earning.status, WorkerEarning.Status.AVAILABLE)
        self.assertEqual(earning.net_amount, Decimal("80.00"))

    def test_manual_adjustment_is_preserved_on_idempotent_sync(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        earning.adjustment_amount = Decimal("-5.00")
        earning.adjustment_note = "Finance refund reconciliation"
        earning.save(update_fields=["adjustment_amount", "adjustment_note", "updated_at"])

        retried = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(retried.net_amount, Decimal("75.00"))
        self.assertEqual(retried.adjustment_amount, Decimal("-5.00"))
        retried.refresh_from_db()
        self.assertEqual(retried.net_amount, Decimal("75.00"))

    def test_recovery_settled_earning_is_not_reopened_or_marked_as_bank_paid(self):
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        earning.status = WorkerEarning.Status.RECOVERED
        earning.net_amount = Decimal("0.00")
        earning.payout_reference = ""
        earning.paid_at = None
        earning.paid_by = None
        earning.save(update_fields=[
            "status", "net_amount", "payout_reference", "paid_at", "paid_by", "updated_at",
        ])

        retried = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(retried.status, WorkerEarning.Status.RECOVERED)
        self.assertEqual(retried.net_amount, Decimal("0.00"))
        self.assertEqual(retried.payout_reference, "")
        self.assertIsNone(retried.paid_at)
        self.assertIsNone(retried.paid_by)

    def test_future_earning_offset_is_not_recorded_as_a_bank_payout(self):
        from apps.finance.services import create_worker_recovery_case, get_worker_recovery_due

        self.booking.pricing_snapshot = {"total": "1000.00"}
        self.booking.save(update_fields=["pricing_snapshot", "updated_at"])
        self.payment.amount = Decimal("1000.00")
        self.payment.save(update_fields=["amount", "updated_at"])
        original = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(original.net_amount, Decimal("800.00"))

        withdrawal = create_worker_withdrawal_request(self.worker.pk, bank_version=self.bank_version)
        self.assertEqual(withdrawal.amount, Decimal("800.00"))
        mark_worker_withdrawal_paid(
            withdrawal.pk, "UTR-RECOVERY-ORIGINAL-800", self.admin_user,
        )
        original.refresh_from_db()
        self.assertEqual(original.status, WorkerEarning.Status.PAID)

        refund = PaymentRefund.objects.create(
            payment=self.payment,
            booking=self.booking,
            amount=Decimal("100.00"),
            wallet_amount=Decimal("0.00"),
            gateway_amount=Decimal("100.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )
        review = RefundFinanceReview.objects.create(
            refund=refund,
            reason="Worker payout already settled.",
            context_snapshot={
                "earnings": [{
                    "earning_id": original.pk,
                    "worker_id": self.worker.pk,
                    "status": WorkerEarning.Status.PAID,
                    "net_amount": "800.00",
                    "gross_amount": "1000.00",
                    "payment_id": self.payment.pk,
                }],
                "cod_allocation_items": [],
                "cod_remittance_offsets": [],
            },
        )
        create_worker_recovery_case(
            refund_review=review,
            worker=self.worker,
            items=[{"earning_id": original.pk, "amount": "100.00"}],
            created_by=self.admin_user,
            note="Recover the already-paid worker amount for the approved customer refund.",
        )

        future_booking = Booking.objects.create(
            customer=self.customer,
            address=self.booking.address,
            service=self.booking.service,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": "100.00"},
            completed_at=timezone.now(),
        )
        BookingAssignment.objects.create(
            booking=future_booking,
            worker=self.worker,
            completed_at=timezone.now(),
        )
        future_payment = Payment.objects.create(
            booking=future_booking,
            customer=self.customer,
            stage=Payment.Stage.LEGACY,
            amount=Decimal("100.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=timezone.now(),
        )

        future_earning = sync_worker_earning(future_booking.pk, future_payment.pk)
        # Recovery offset locks and updates its own earning instance; refresh
        # the sync result before asserting the persisted ledger balance.
        future_earning.refresh_from_db()

        self.assertEqual(future_earning.net_amount, Decimal("0.00"))
        self.assertEqual(future_earning.status, WorkerEarning.Status.RECOVERED)
        self.assertEqual(future_earning.payout_reference, "")
        self.assertIsNone(future_earning.paid_at)
        self.assertIsNone(future_earning.paid_by)
        self.assertEqual(get_worker_recovery_due(worker_id=self.worker.pk), Decimal("20.00"))

        # The next ₹80 job offsets the last ₹20. A replay must not restore ₹80.
        future_booking.pk = None
        future_booking.save()
        BookingAssignment.objects.create(booking=future_booking, worker=self.worker, completed_at=timezone.now())
        future_payment.pk = None
        future_payment.booking = future_booking
        future_payment.save()
        for _ in range(2):
            partial = sync_worker_earning(future_booking.pk, future_payment.pk)
            partial.refresh_from_db()
            self.assertEqual(partial.net_amount, Decimal("60.00"))
            self.assertEqual(partial.recovery_offsets.count(), 1)
            self.assertEqual(calculate_worker_earning_net(partial), Decimal("60.00"))
        self.assertEqual(get_worker_recovery_due(worker_id=self.worker.pk), Decimal("0.00"))

    def test_missing_commission_rate_holds_earning_without_guessing_net(self):
        self.worker.commission_rate = None
        self.worker.save(update_fields=["commission_rate", "updated_at"])

        earning = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertIsNone(earning.net_amount)
        self.assertIn("Commission rate", earning.hold_reason)

    def test_refund_in_progress_holds_worker_earning(self):
        PaymentRefund.objects.create(
            payment=self.payment,
            booking=self.booking,
            amount=Decimal("10.00"),
            wallet_amount=Decimal("10.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )

        earning = sync_worker_earning(self.booking.pk, self.payment.pk)

        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertEqual(earning.net_amount, Decimal("80.00"))
        self.assertIn("refund", earning.hold_reason.lower())

    def test_commission_is_snapshotted_while_refund_hold_is_active(self):
        self.worker.commission_rate = None
        self.worker.save(update_fields=["commission_rate", "updated_at"])
        refund = PaymentRefund.objects.create(
            payment=self.payment,
            booking=self.booking,
            amount=Decimal("10.00"),
            wallet_amount=Decimal("10.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertIsNone(earning.commission_amount)

        self.worker.commission_rate = Decimal("20.00")
        self.worker.save(update_fields=["commission_rate", "updated_at"])
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertEqual(earning.commission_amount, Decimal("20.00"))
        self.assertEqual(earning.net_amount, Decimal("80.00"))

        refund.status = PaymentRefund.Status.FAILED
        refund.save(update_fields=["status", "updated_at"])
        earning = sync_worker_earning(self.booking.pk, self.payment.pk)
        self.assertEqual(earning.status, WorkerEarning.Status.AVAILABLE)
        self.assertEqual(earning.net_amount, Decimal("80.00"))

    def test_separately_paid_extra_work_gets_its_own_worker_earning(self):
        order = Order.objects.create(
            customer=self.customer,
            address=self.booking.address,
            total_amount=Decimal("118.00"),
        )
        OrderItem.objects.create(
            order=order,
            booking=self.booking,
            quantity=1,
            line_subtotal=Decimal("100.00"),
            tax_amount=Decimal("18.00"),
            line_total=Decimal("118.00"),
        )
        base_payment = Payment.objects.create(
            order=order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("118.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=timezone.now(),
        )
        service_earning = sync_worker_earning(self.booking.pk, base_payment.pk)
        self.assertEqual(service_earning.gross_amount, Decimal("100.00"))

        proposal = BookingExtraWork.objects.create(
            booking=self.booking,
            worker=self.worker,
            reason="Additional room cleaning",
            line_items=[{"description": "Extra room", "quantity": 1, "unit_price": "25.00", "line_total": "25.00"}],
            subtotal=Decimal("25.00"),
            tax_amount=Decimal("0.00"),
            total_amount=Decimal("25.00"),
            status=BookingExtraWork.Status.APPROVED,
            payment_choice=BookingExtraWork.PaymentChoice.SEPARATE,
            payment_status="pending",
        )
        extra_payment = Payment.objects.create(
            order=order,
            extra_work=proposal,
            customer=self.customer,
            stage=Payment.Stage.EXTRA_WORK,
            amount=Decimal("25.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            paid_at=timezone.now(),
        )
        proposal.payment_status = "paid"
        proposal.save(update_fields=["payment_status", "updated_at"])

        extra_earning = sync_worker_earning(self.booking.pk, extra_payment.pk)

        self.assertEqual(extra_earning.extra_work_id, proposal.pk)
        self.assertEqual(extra_earning.gross_amount, Decimal("25.00"))
        self.assertEqual(extra_earning.net_amount, Decimal("20.00"))
        self.assertEqual(
            WorkerEarning.objects.filter(booking=self.booking).count(),
            2,
        )


    def test_fixed_pricing_extra_work_uses_its_own_snapshotted_payout(self):
        order = Order.objects.create(
            customer=self.customer,
            address=self.booking.address,
            total_amount=Decimal("1180.00"),
        )
        OrderItem.objects.create(
            order=order,
            booking=self.booking,
            quantity=1,
            line_subtotal=Decimal("1000.00"),
            tax_amount=Decimal("180.00"),
            line_total=Decimal("1180.00"),
        )
        self.booking.worker_payout_snapshot = {
            "pricing_model": "fixed_service_payout_v1",
            "total": "600.00",
        }
        self.booking.save(update_fields=["worker_payout_snapshot", "updated_at"])
        base_payment = Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.BALANCE, amount=Decimal("1180.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )
        proposal = BookingExtraWork.objects.create(
            booking=self.booking,
            worker=self.worker,
            reason="Extra room",
            line_items=[{"description": "Extra room", "quantity": 1, "unit_price": "250.00", "line_total": "250.00"}],
            subtotal=Decimal("250.00"),
            worker_payout_amount=Decimal("150.00"),
            worker_payout_snapshot={
                "pricing_model": "booking_fixed_payout_ratio_v1",
                "payout_ratio": "0.6",
                "worker_payout_amount": "150.00",
            },
            total_amount=Decimal("250.00"),
            status=BookingExtraWork.Status.APPROVED,
            payment_choice=BookingExtraWork.PaymentChoice.SEPARATE,
            payment_status="paid",
        )
        extra_payment = Payment.objects.create(
            order=order, extra_work=proposal, customer=self.customer,
            stage=Payment.Stage.EXTRA_WORK, amount=Decimal("250.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )

        earning = sync_worker_earning(self.booking.pk, extra_payment.pk)

        self.assertEqual(earning.extra_work_id, proposal.pk)
        self.assertEqual(earning.gross_amount, Decimal("250.00"))
        self.assertEqual(earning.net_amount, Decimal("150.00"))
        self.assertEqual(earning.commission_amount, Decimal("100.00"))
        self.assertEqual(WorkerEarning.objects.filter(extra_work=proposal).count(), 1)


    def test_held_extra_work_release_uses_its_own_payout_snapshot(self):
        order = Order.objects.create(
            customer=self.customer,
            address=self.booking.address,
            total_amount=Decimal("1180.00"),
        )
        OrderItem.objects.create(
            order=order, booking=self.booking, quantity=1,
            line_subtotal=Decimal("1000.00"),
            tax_amount=Decimal("180.00"),
            line_total=Decimal("1180.00"),
        )
        self.booking.worker_payout_snapshot = {
            "pricing_model": "fixed_service_payout_v1",
            "total": "600.00",
        }
        self.booking.save(update_fields=["worker_payout_snapshot", "updated_at"])
        base_payment = Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.BALANCE, amount=Decimal("1180.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )
        proposal = BookingExtraWork.objects.create(
            booking=self.booking, worker=self.worker, reason="Extra room",
            line_items=[{"description": "Extra room", "quantity": 1, "unit_price": "250.00", "line_total": "250.00"}],
            subtotal=Decimal("250.00"), tax_amount=Decimal("45.00"),
            total_amount=Decimal("295.00"),
            worker_payout_amount=Decimal("150.00"),
            worker_payout_snapshot={"pricing_model": "booking_fixed_payout_ratio_v1"},
            status=BookingExtraWork.Status.APPROVED,
            payment_choice=BookingExtraWork.PaymentChoice.SEPARATE,
            payment_status="paid",
        )
        extra_payment = Payment.objects.create(
            order=order, extra_work=proposal, customer=self.customer,
            stage=Payment.Stage.EXTRA_WORK, amount=Decimal("295.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )
        PaymentRefund.objects.create(
            payment=extra_payment, booking=self.booking, extra_work=proposal,
            amount=Decimal("10.00"), wallet_amount=Decimal("10.00"),
            gateway_amount=Decimal("0.00"),
            reason=PaymentRefund.Reason.ADMIN_ADJUSTMENT,
            status=PaymentRefund.Status.PENDING,
        )

        earning = sync_worker_earning(self.booking.pk, extra_payment.pk)

        self.assertEqual(earning.status, WorkerEarning.Status.ON_HOLD)
        self.assertEqual(earning.net_amount, Decimal("150.00"))
        self.assertEqual(calculate_worker_earning_net(earning), Decimal("150.00"))

    def test_unpaid_or_incomplete_booking_does_not_create_earning(self):
        self.payment.status = Payment.Status.PENDING
        self.payment.save(update_fields=["status", "updated_at"])

        self.assertIsNone(sync_worker_earning(self.booking.pk, self.payment.pk))
        self.assertFalse(WorkerEarning.objects.filter(booking=self.booking).exists())

    def test_worker_cash_collection_requires_completion_otp_and_records_cod_balance(self):
        from apps.bookings.models import BookingCompletionOTP

        order = Order.objects.create(
            customer=self.customer,
            address=self.booking.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            subtotal=Decimal("100.00"),
            total_amount=Decimal("100.00"),
            metadata={
                "payment_allocation_v1": {
                    "balance": [{"order_item_id": 0, "booking_id": self.booking.pk, "amount": "70.00"}],
                    "advance": [{"order_item_id": 0, "booking_id": self.booking.pk, "amount": "30.00"}],
                    "balance_total": "70.00",
                }
            },
        )
        item = OrderItem.objects.create(
            order=order, booking=self.booking, quantity=1,
            line_subtotal=Decimal("100.00"), line_total=Decimal("100.00"),
        )
        order.metadata["payment_allocation_v1"]["balance"][0]["order_item_id"] = item.pk
        order.metadata["payment_allocation_v1"]["advance"][0]["order_item_id"] = item.pk
        order.save(update_fields=["metadata", "updated_at"])
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("30.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )
        BookingCompletionOTP.objects.create(
            booking=self.booking, code_hash="unused",
            expires_at=timezone.now() + timedelta(minutes=5),
            last_sent_at=timezone.now(), verified_at=timezone.now(),
        )

        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        response = client.post(
            f"/api/v1/workers/jobs/{self.booking.assignment.pk}/cash-received/",
            {"expected_amount": "70.00"},
            format="json",
        )

        self.assertEqual(response.status_code, 202, response.data)
        receipt = response.data["receipt"]
        self.assertFalse(Payment.objects.filter(order=order, stage=Payment.Stage.BALANCE).exists())
        again = client.post(
            f"/api/v1/workers/jobs/{self.booking.assignment.pk}/cash-received/",
            {"expected_amount": "70.00"}, format="json",
        )
        self.assertEqual(again.data["receipt"]["id"], receipt["id"])
        from apps.notifications.models import Notification
        notices = Notification.objects.filter(data__cash_receipt_id=receipt["id"])
        self.assertEqual(notices.count(), 1)
        self.assertEqual(notices.get().data["notification_kind"], "cash_review")
        from apps.payments.views import create_or_get_order_payment
        from apps.payments.customer_money import order_money
        order.refresh_from_db()
        summary, _ = order_money(order, detail=True)
        self.assertEqual(summary["money"]["cash_pending"], "70.00")
        self.assertEqual(summary["money"]["due_now"], "0.00")
        self.assertFalse(summary["money"]["fully_paid"])
        with self.assertRaisesMessage(ValueError, "reported cash"):
            create_or_get_order_payment(order, self.customer, stage=Payment.Stage.BALANCE)
        path = f"/api/v1/payments/orders/{order.pk}/cash/{receipt['id']}/"
        payload = {"decision": "confirmed", "expected_amount": "70.00"}
        self.assertEqual(client.post(path, payload, format="json").status_code, 404)
        client.force_authenticate(user=self.customer)
        invalid = client.post(path, {**payload, "expected_amount": "50.00"}, format="json")
        self.assertEqual(invalid.status_code, 400)
        declined = client.post(path, {**payload, "decision": "declined"}, format="json")
        self.assertEqual(declined.status_code, 200)
        self.assertEqual(client.post(path, payload, format="json").status_code, 409)
        self.assertFalse(Payment.objects.filter(order=order, stage=Payment.Stage.BALANCE).exists())
        order.refresh_from_db()
        self.assertTrue(order_money(order)[0]["ready_for_balance"])
        client.force_authenticate(user=self.worker_user)
        detail = client.get(f"/api/v1/workers/jobs/{self.booking.assignment.pk}/").data
        self.assertTrue(detail["cash_collection"]["declined"])
        self.assertEqual(detail["cash_collection"]["status"], "available")
        report = client.post(
            f"/api/v1/workers/jobs/{self.booking.assignment.pk}/cash-received/",
            {"expected_amount": "70.00"}, format="json",
        )
        path = f"/api/v1/payments/orders/{order.pk}/cash/{report.data['receipt']['id']}/"
        client.force_authenticate(user=self.customer)
        response = client.post(path, payload, format="json")
        self.assertEqual(response.status_code, 200, response.data)
        replay = client.post(path, payload, format="json")
        self.assertEqual(replay.data, response.data)
        cash_payment = Payment.objects.get(order=order, stage=Payment.Stage.BALANCE)
        self.assertEqual(cash_payment.method, Payment.Method.COD)
        self.assertEqual(cash_payment.status, Payment.Status.PAID)
        self.assertEqual(cash_payment.amount, Decimal("70.00"))
        self.assertEqual(
            cash_payment.raw_response["cash_collection"]["confirmed_by_worker_id"],
            self.worker.pk,
        )
        self.assertEqual(response.data["status"], "confirmed")
        self.assertEqual(cash_payment.razorpay_signature, "")
        self.assertEqual(
            cash_payment.raw_response["cash_collection"]["confirmed_by_customer_id"], self.customer.pk,
        )
        cash_journal = FinanceJournal.objects.get(
            idempotency_key=f"payment:{cash_payment.pk}:capture"
        )
        self.assertEqual(
            list(cash_journal.entries.select_related("account").values_list(
                "account__code", "debit", "credit"
            )),
            [("1020", Decimal("70.00"), Decimal("0.00")),
             ("2030", Decimal("0.00"), Decimal("70.00"))],
        )
        cash_earning = WorkerEarning.objects.get(booking=self.booking)
        self.assertEqual(cash_earning.status, WorkerEarning.Status.AVAILABLE)
        from apps.finance.models import CODCashAllocationItem
        cod_item = CODCashAllocationItem.objects.get(earning=cash_earning)
        self.assertEqual(cash_earning.net_amount, cod_item.additional_worker_payout_due)
        self.assertEqual(cash_earning.hold_reason, "")
        self.assertEqual(calculate_worker_earning_net(cash_earning), Decimal("10.00"))
        client.force_authenticate(user=self.worker_user)
        wallet = client.get("/api/v1/workers/earnings/").data
        self.assertEqual(wallet["summary"]["available"], "10.00")
        self.assertEqual(wallet["summary"]["cash_kept"], "70.00")
        self.assertEqual(wallet["summary"]["earned"], "80.00")
        self.assertEqual(wallet["summary"]["bank_paid"], "0.00")
        detail = client.get(f"/api/v1/workers/jobs/{self.booking.assignment.pk}/").data
        self.assertEqual(detail["worker_payout"], "80.00")
        self.assertEqual(detail["cash_collection"]["method"], "cash")
        from apps.bookings.models import WorkerOffer
        from apps.bookings.serializers import WorkerOfferSerializer
        accepted = WorkerOffer(booking=self.booking, worker=self.worker, status=WorkerOffer.Status.ACCEPTED)
        self.assertEqual(WorkerOfferSerializer().get_worker_payout(accepted), "80.00")
        jobs = client.get("/api/v1/workers/jobs/").data
        self.assertEqual(jobs[0]["worker_payout"], "80.00")
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.PAID)

    def test_group_cash_collection_is_blocked_when_services_have_different_workers(self):
        second_worker_user = User.objects.create_user(phone="+919800000104", name="Second worker")
        second_worker = WorkerProfile.objects.create(
            user=second_worker_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.booking.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            subtotal=Decimal("200.00"),
            total_amount=Decimal("200.00"),
            metadata={"payment_allocation_v1": {"balance": [], "advance": []}},
        )
        group = AppointmentGroup.objects.create(
            order=order, group_number=1, scheduled_at=self.booking.scheduled_at,
        )
        self.booking.appointment_group = group
        self.booking.save(update_fields=["appointment_group", "updated_at"])
        first_item = OrderItem.objects.create(order=order, booking=self.booking, quantity=1)
        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.booking.address,
            service=self.booking.service,
            appointment_group=group,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=self.booking.scheduled_at,
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": "100.00"},
            completed_at=timezone.now(),
        )
        BookingAssignment.objects.create(
            booking=second_booking, worker=second_worker, completed_at=timezone.now(),
        )
        second_item = OrderItem.objects.create(order=order, booking=second_booking, quantity=1)
        order.metadata["payment_allocation_v1"] = {
            "balance": [
                {"order_item_id": first_item.pk, "booking_id": self.booking.pk, "amount": "70.00"},
                {"order_item_id": second_item.pk, "booking_id": second_booking.pk, "amount": "70.00"},
            ],
            "advance": [],
        }
        order.save(update_fields=["metadata", "updated_at"])
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("60.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID, paid_at=timezone.now(),
        )

        client = APIClient()
        client.force_authenticate(user=self.worker_user)
        response = client.post(
            f"/api/v1/workers/jobs/{self.booking.assignment.pk}/cash-received/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 409, response.data)
        self.assertIn("multiple workers", response.data["detail"])
        self.assertFalse(Payment.objects.filter(order=order, stage=Payment.Stage.BALANCE).exists())

    def test_worker_earnings_api_does_not_count_unrelated_wallet_credits(self):
        wallet, _ = Wallet.objects.get_or_create(user=self.worker_user)
        WalletTransaction.objects.create(
            wallet=wallet,
            type=WalletTransaction.Type.CREDIT,
            amount=Decimal("500.00"),
            description="Unrelated wallet credit",
            status=WalletTransaction.Status.COMPLETED,
        )
        client = APIClient()
        client.force_authenticate(user=self.worker_user)

        response = client.get("/api/v1/workers/earnings/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["results"], [])
