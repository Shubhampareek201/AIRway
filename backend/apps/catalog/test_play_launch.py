from datetime import time
from io import StringIO

from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import TestCase

from apps.accounts.models import Address, User
from apps.bookings.models import DispatchConfiguration
from apps.catalog.models import Category, Service, ServiceVariant
from apps.core.models import City, Zone
from apps.finance.models import FinanceAccount
from apps.workers.models import WorkerProfile, WorkerSchedule, WorkerService


class PilotAuditTests(TestCase):
    def setUp(self):
        self.zone = Zone.objects.create(
            city=City.objects.create(name="Rawatbhata", state="Rajasthan", booking_enabled=True),
            name="Pilot", boundary=Zone.Boundary.RADIUS,
            latitude=24.93, longitude=75.59, coverage_radius_meters=1000,
        )
        service = Service.objects.create(
            category=Category.objects.create(title="Pilot", slug="pilot-check"),
            title="Cleaning", booking_mode="scheduled", pricing_type="fixed", is_active=True,
        )
        self.package = ServiceVariant.objects.create(
            service=service, title="Standard", price=500, mrp=600, worker_payout=300,
        )
        worker = WorkerProfile.objects.create(
            user=User.objects.create_user(phone="+919800000321"),
            status=WorkerProfile.Status.APPROVED, latitude=24.94, longitude=75.59, is_online=False,
        )
        WorkerService.objects.create(worker=worker, service=service)
        WorkerSchedule.objects.create(worker=worker, weekday=1, start_time=time(9), end_time=time(17))

    def audit(self):
        output = StringIO()
        call_command("audit_play_launch", latitude=24.93, longitude=75.59, stdout=output)
        return output.getvalue()

    def test_offline_registered_coverage_is_read_only(self):
        before = (Address.objects.count(), DispatchConfiguration.objects.count())
        self.assertIn("Priced packages or inspections: 1", self.audit())
        self.assertEqual(before, (Address.objects.count(), DispatchConfiguration.objects.count()))

    def test_reports_finance_and_payout_gaps(self):
        FinanceAccount.objects.filter(code="2030").update(is_active=False)
        ServiceVariant.objects.filter(pk=self.package.pk).update(worker_payout=None)
        with self.assertRaises(CommandError) as caught:
            self.audit()
        self.assertIn("2030", str(caught.exception))
        self.assertIn("worker payout", str(caught.exception))

    def test_rejects_ambiguous_pin(self):
        Zone.objects.create(city=self.zone.city, name="Overlap", boundary=Zone.Boundary.RADIUS,
                            latitude=24.93, longitude=75.59, coverage_radius_meters=1000)
        with self.assertRaisesMessage(CommandError, "exactly one"):
            self.audit()

    def test_priced_visit_with_missing_worker_rate_is_flagged_without_changing_prices(self):
        service = self.package.service
        Service.objects.filter(pk=service.pk).update(
            pricing_type="quote", booking_mode="inspection", visit_fee=149, visit_fee_worker_payout=0,
        )
        with self.assertRaisesRegex(CommandError, "inspection worker payout"):
            self.audit()
        service.refresh_from_db()
        self.assertEqual((service.visit_fee, service.visit_fee_worker_payout), (149, 0))
        Service.objects.filter(pk=service.pk).update(visit_fee_worker_payout=110)
        self.assertIn("Pilot data checks passed", self.audit())
