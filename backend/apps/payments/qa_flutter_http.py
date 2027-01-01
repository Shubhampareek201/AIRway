"""Opt-in test on a Django test database. Requires Flutter on PATH and resolved app packages."""
import json
import os
import shutil
import subprocess
import tempfile
from decimal import Decimal
from pathlib import Path

from django.conf import settings
from django.test import LiveServerTestCase

from apps.bookings.models import BookingAssignment
from apps.bookings.test_work_evidence import evidence_jpeg
from apps.finance.models import CODCashAllocation, FinanceAccount
from apps.payments.models import Payment
from apps.payments.test_release_journey import JourneyFixture
from apps.ratings.models import BookingRating
from apps.workers.models import WorkerEarning


class FlutterMarketplaceTests(JourneyFixture, LiveServerTestCase):
    """Run by explicit test label so backend-only CI never silently skips a mobile test."""

    host = "127.0.0.1"

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # LiveServerTestCase flushes migration data. Keep the original opening
        # chart for a later --keepdb run, even when Flutter reports a failure.
        chart = list(FinanceAccount.objects.values(
            "code", "name", "account_type", "normal_balance", "is_active",
        ))

        def restore_chart():
            if chart and not FinanceAccount.objects.exists():
                FinanceAccount.objects.bulk_create([FinanceAccount(**row) for row in chart])

        cls.addClassCleanup(restore_chart)

    def test_customer_worker_cash_and_rating_over_http(self):
        flutter = shutil.which("flutter")
        self.assertIsNotNone(flutter, "Flutter must be on PATH.")
        app = settings.BASE_DIR.parent / "app"
        self.assertTrue((app / ".dart_tool/package_config.json").is_file(), "Resolve Flutter packages first.")
        self.checkout()
        self.online("advance", "177.00")
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "case.json").write_text(json.dumps({
                "buyer": self.customer.phone, "pro": self.worker.user.phone,
                "b": self.booking.pk, "order": self.order.pk, "password": "password123",
            }), encoding="utf-8")
            (root / "work.jpg").write_bytes(evidence_jpeg())
            result = subprocess.run([
                flutter, "test", "--no-pub", "--reporter", "expanded",
                f"--dart-define=AIRWAY_API_BASE_URL={self.live_server_url}",
                "test/support/marketplace_http.dart",
            ], cwd=app, timeout=150, env={**os.environ, "AIRWAY_QA_CASE": folder}, check=False)
            self.assertEqual(result.returncode, 0, "Flutter HTTP journey failed.")
        self.assertEqual(BookingAssignment.objects.get().worker_id, self.worker.pk)
        self.assertEqual(self.order.payments.get(method=Payment.Method.COD).amount, Decimal("413.00"))
        self.assertEqual(self.order.payments.filter(status=Payment.Status.PAID).count(), 2)
        # The worker has already kept the service pay in cash. Crediting it
        # again to the withdrawable wallet would duplicate the payout.
        allocation = CODCashAllocation.objects.get()
        self.assertEqual(allocation.worker_cash_retained, Decimal("300.00"))
        self.assertEqual(allocation.airway_remittance_due, Decimal("113.00"))
        self.assertEqual(allocation.additional_worker_payout_due, Decimal("0.00"))
        self.assertEqual(WorkerEarning.objects.get().net_amount, Decimal("0.00"))
        self.assertEqual(BookingRating.objects.get().rated_id, self.worker.user_id)
