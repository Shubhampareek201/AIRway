"""Create a repeatable wallet-funded booking scenario in a dedicated demo DB."""
from decimal import Decimal
from getpass import getpass
from pathlib import Path

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import connection, transaction

from apps.accounts.models import Address, User, UserRole
from apps.catalog.models import Category, CityService, Service, ServiceVariant
from apps.core.models import City, Zone
from apps.wallet.models import Wallet
from apps.workers.models import WorkerProfile, WorkerSchedule, WorkerService, WorkerZone


class Command(BaseCommand):
    help = "Seed local demo users, two bookable services and a funded customer wallet."

    def handle(self, *args, **options):
        database = Path(str(connection.settings_dict["NAME"])).stem
        if not settings.DEBUG or database != "airway_demo":
            raise CommandError("Use DJANGO_DEBUG=True and a dedicated database named airway_demo.")
        if str(settings.RAZORPAY_KEY_ID).startswith("rzp_live_"):
            raise CommandError("Remove the live gateway configuration from the demo environment.")
        password = getpass("Password for new local demo accounts: ")
        if len(password) < 10:
            raise CommandError("Use at least 10 characters for the demo password.")
        self.seed(password)
        self.stdout.write(self.style.SUCCESS(
            "Demo ready. Customer +919000001001, workers +919000001002 / +919000001003, "
            "admin +919000001004. Select the saved demo address and book both Demo services. "
            "Enter the full amount due in the wallet field at each payment stage."
        ))

    @transaction.atomic
    def seed(self, password):
        city, _ = City.objects.get_or_create(name="AIRway Demo")
        zone, _ = Zone.objects.get_or_create(city=city, name="Demo Zone", defaults={
            "latitude": "24.93", "longitude": "75.59",
            "coverage_polygon": {"type": "Polygon", "coordinates": [[
                [75.58, 24.92], [75.60, 24.92], [75.60, 24.94], [75.58, 24.94], [75.58, 24.92],
            ]]},
        })
        category, _ = Category.objects.get_or_create(slug="airway-local-demo", defaults={"title": "Demo services"})
        services = []
        for title, price in [("Demo cleaning", 600), ("Demo maintenance", 400)]:
            service, _ = Service.objects.get_or_create(category=category, title=title, defaults={"tax_rate": 0})
            ServiceVariant.objects.get_or_create(service=service, title="Standard", defaults={
                "price": price, "mrp": price, "worker_payout": price // 2,
            })
            CityService.objects.get_or_create(city=city, service=service)
            services.append(service)

        for index, role in enumerate(["customer", "worker", "worker", "admin"], start=1):
            phone = f"+91900000100{index}"
            marker = f"demo-{index}@airway.invalid"
            user, created = User.objects.get_or_create(phone=phone, defaults={
                "name": f"Demo {role} {index}", "email": marker,
                "active_mode": "worker" if role == "worker" else "customer",
                "is_staff": role == "admin", "is_superuser": role == "admin",
            })
            if user.email != marker:
                raise CommandError(f"Phone collision for demo account {index}. No changes saved.")
            if created:
                user.set_password(password)
                user.save(update_fields=["password"])
            UserRole.objects.get_or_create(user=user, role=role)
            if role == "customer":
                Address.objects.get_or_create(user=user, zone=zone, house_details="Demo house 1", defaults={
                    "full_address": "Demo house 1, Demo Zone", "landmark": "Demo park",
                    "latitude": zone.latitude, "longitude": zone.longitude, "is_default": True,
                })
                wallet, _ = Wallet.objects.select_for_update().get_or_create(user=user)
                if not wallet.transactions.filter(description="Local demo opening credit").exists():
                    wallet.deposit(Decimal("10000.00"), "Local demo opening credit")
            elif role == "worker":
                worker, _ = WorkerProfile.objects.get_or_create(user=user, defaults={
                    "status": WorkerProfile.Status.APPROVED, "is_online": True,
                })
                WorkerZone.objects.get_or_create(worker=worker, zone=zone)
                for service in services:
                    WorkerService.objects.get_or_create(worker=worker, service=service, defaults={"capabilities_verified": True})
                for day in range(7):
                    WorkerSchedule.objects.get_or_create(worker=worker, weekday=day, defaults={
                        "start_time": "00:00", "end_time": "23:59", "is_active": True,
                    })
