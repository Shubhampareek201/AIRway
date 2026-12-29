"""Registered worker coordinates and customer coverage are independent gates."""
from datetime import datetime, time, timedelta
from types import SimpleNamespace
from unittest.mock import patch

from django.test import SimpleTestCase, TestCase
from django.utils import timezone

from apps.accounts.models import Address, User
from apps.bookings.dispatcher import DispatcherService
from apps.catalog.models import Category, CityService, Service
from apps.core.coverage import distance_meters, resolve_address_zone, worker_in_range
from apps.core.models import City, Zone
from apps.workers.eligibility import coverage_matrix
from apps.workers.models import WorkerProfile, WorkerSchedule, WorkerService, WorkerZone


class DistanceTests(SimpleTestCase):
    def test_twenty_km_is_inclusive_no_rounding_before_decision(self):
        point = SimpleNamespace(latitude=24.93, longitude=75.59)
        for distance, allowed in [(19_999.9, True), (20_000, True), (20_000.1, False)]:
            with self.subTest(metres=distance), patch("apps.core.coverage.distance_meters", return_value=distance):
                self.assertEqual(worker_in_range(point, point), allowed)

    def test_distance_and_bad_coordinates(self):
        self.assertAlmostEqual(distance_meters(0, 0, 0, 1), 111195, delta=1)
        for value in [None, "invalid", float("nan"), -94]:
            self.assertEqual(distance_meters(value, 0, 0, 0), float("inf"))


class RegisteredCoverageTests(TestCase):
    def setUp(self):
        self.city = City.objects.create(name="Coverage fixture", booking_enabled=True)
        self.area = Zone.objects.create(
            name="Customer area", city=self.city, boundary=Zone.Boundary.RADIUS,
            latitude=24.93, longitude=75.59, coverage_radius_meters=1000,
        )
        self.address = Address.objects.create(
            user=User.objects.create_user(phone="+919000001110"),
            full_address="Service address", latitude=24.93, longitude=75.59,
        )
        category = Category.objects.create(title="Cleaning", slug="coverage-cleaning")
        self.service = Service.objects.create(
            category=category, title="Cleaning", booking_mode="scheduled", pricing_type="fixed",
            duration_minutes=60, is_active=True,
        )
        self.start = timezone.make_aware(datetime.combine(timezone.localdate() + timedelta(days=2), time(12)))
        self.near = self.worker("+919000001111", 25.10, online=False)
        self.far = self.worker("+919000001112", 25.12, online=True)
        WorkerZone.objects.create(worker=self.far, zone=self.area)

    def worker(self, phone, lat, *, online):
        profile = WorkerProfile.objects.create(
            user=User.objects.create_user(phone=phone), status=WorkerProfile.Status.APPROVED,
            latitude=lat, longitude=75.59, is_online=online,
        )
        WorkerService.objects.create(worker=profile, service=self.service)
        WorkerSchedule.objects.create(
            worker=profile, weekday=self.start.weekday(), start_time=time(8), end_time=time(19),
        )
        return profile

    def candidates(self, **kwargs):
        return set(DispatcherService._get_eligible_workers(
            self.service, self.address, self.start, 60, **kwargs,
        ).values_list("pk", flat=True))

    def test_registration_outside_customer_area_qualifies_despite_offline(self):
        self.assertIsNone(self.near.registered_area)
        self.assertEqual(self.candidates(), {self.near.pk})
        self.assertEqual(self.candidates(online_only=True), set())
        self.assertEqual(coverage_matrix(self.address, self.area)[0], {self.service.pk})
        other = self.worker("+919000001113", 24.94, online=True)
        self.assertEqual(self.candidates(), {self.near.pk, other.pk})
        self.assertEqual(self.candidates(online_only=True), {other.pk})

    def test_shift_service_approval_and_pin_are_required(self):
        self.near.schedules.update(start_time=time(15))
        self.assertFalse(self.candidates())
        self.near.schedules.update(start_time=time(8))
        WorkerProfile.objects.filter(pk=self.near.pk).update(status=WorkerProfile.Status.SUSPENDED)
        self.assertFalse(self.candidates())
        WorkerProfile.objects.filter(pk=self.near.pk).update(status=WorkerProfile.Status.APPROVED, latitude=None)
        self.assertFalse(self.candidates())
        WorkerProfile.objects.filter(pk=self.near.pk).update(latitude=25.10)
        self.near.worker_services.all().delete()
        self.assertFalse(self.candidates())

    def test_new_service_list_and_city_pause_override_existing_links(self):
        self.area.limit_services = True
        self.area.save()
        self.assertFalse(self.candidates())
        self.area.allowed_services.add(self.service)
        self.assertEqual(self.candidates(), {self.near.pk})
        CityService.objects.create(city=self.city, service=self.service, is_active=False)
        self.assertFalse(self.candidates())
        self.assertFalse(coverage_matrix(self.address, self.area)[0])

    def test_saved_address_rechecks_boundary_and_city_activation(self):
        self.assertEqual(resolve_address_zone(self.address), self.area)
        self.city.booking_enabled = False
        self.city.save()
        self.assertFalse(self.candidates())
        self.city.booking_enabled = True
        self.city.save()
        self.assertEqual(self.candidates(), {self.near.pk})
        second = Zone.objects.create(
            city=self.city, name="Overlap", boundary=Zone.Boundary.RADIUS,
            latitude=24.93, longitude=75.59, coverage_radius_meters=1000,
        )
        self.assertFalse(self.candidates())
        self.area.is_active = False
        self.area.save()
        self.assertEqual(resolve_address_zone(self.address), second)
        self.address.latitude = 25.00
        self.assertFalse(self.candidates())
