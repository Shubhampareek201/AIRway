"""Seed a new disposable Render database once. Never update existing users or prices."""
import os
from datetime import time

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import connection, transaction

from apps.accounts.models import Address, User, UserRole
from apps.catalog.models import Category, CityService, Service, ServiceVariant
from apps.core.models import City, Zone
from apps.workers.models import WorkerProfile, WorkerSchedule, WorkerService


class Command(BaseCommand):
    help = "Initialize AIRway's isolated cloud test site."

    @transaction.atomic
    def handle(self, **options):
        if (not getattr(settings, "AIRWAY_PILOT", False) or
                connection.settings_dict["NAME"] != "airway_pilot"):
            raise CommandError("Refusing to seed outside the isolated pilot.")
        # Serialise concurrent cold starts. Never recreate a deleted test account.
        with connection.cursor() as cursor:
            cursor.execute("SELECT pg_advisory_xact_lock(8123021)")
        if User.objects.filter(phone="pilot-admin", is_superuser=True).exists():
            self.stdout.write("Pilot already initialized.")
            return
        if User.objects.exists() or City.objects.exists() or Service.objects.exists():
            raise CommandError("Pilot initialization requires an empty database.")

        passwords = {role: os.environ.get(f"PILOT_{role.upper()}_PASSWORD", "")
                     for role in ("admin", "customer", "worker")}
        if min(map(len, passwords.values())) < 24 or len(set(passwords.values())) != 3:
            raise CommandError("Provide three distinct generated pilot passwords.")

        # Non-dialable login IDs cannot be claimed by a real SMS user. Testers
        # sign in with the Email tab. Normal registration still requires Firebase.
        User.objects.create_superuser("pilot-admin", passwords["admin"], name="Test administrator")
        customer = User.objects.create_user(
            "pilot-customer", passwords["customer"], name="Test customer", email="customer@airway.example",
        )
        professional = User.objects.create_user(
            "pilot-worker", passwords["worker"], name="Test professional", email="worker@airway.example",
            active_mode=User.Mode.WORKER,
        )
        UserRole.objects.create(user=customer, role=UserRole.Role.CUSTOMER)
        UserRole.objects.create(user=professional, role=UserRole.Role.WORKER)

        city = City.objects.create(name="Rawatbhata", state="Rajasthan", booking_enabled=True)
        zone = Zone.objects.create(city=city, name="Test area", boundary=Zone.Boundary.RADIUS,
                                   latitude=24.93, longitude=75.59, coverage_radius_meters=5000)
        Address.objects.create(
            user=customer, house_details="Test address", landmark="Sample only",
            full_address="Demo address, Rawatbhata", latitude=zone.latitude, longitude=zone.longitude,
            zone=zone, is_default=True,
        )
        service = Service.objects.create(
            category=Category.objects.create(title="Cleaning", slug="home-cleaning"),
            title="Home cleaning (test)", booking_mode="scheduled", pricing_type="fixed", is_active=True,
        )
        ServiceVariant.objects.create(service=service, title="Sample visit", price=500, mrp=600,
                                      duration_minutes=60, worker_payout=300)
        CityService.objects.create(city=city, service=service)
        worker = WorkerProfile.objects.create(
            user=professional, status=WorkerProfile.Status.APPROVED, is_online=False,
            latitude=24.94, longitude=75.59, gender=WorkerProfile.Gender.MALE,
        )
        WorkerService.objects.create(worker=worker, service=service)
        WorkerSchedule.objects.bulk_create([
            WorkerSchedule(worker=worker, weekday=day, start_time=time(9), end_time=time(18), is_active=True)
            for day in range(7)
        ])
        self.stdout.write("Created test logins and a sample service.")
