"""Inspect the live catalogue and finance configuration without touching customer data."""
from types import SimpleNamespace

from django.core.management.base import BaseCommand, CommandError

from apps.bookings.models import DispatchConfiguration
from apps.catalog.models import Service
from apps.catalog.pricing import service_booking_ready
from apps.core.coverage import active_zones, resolve_active_zone, services_in_zone, valid_pin, zone_configured
from apps.finance.models import FinanceAccount
from apps.workers.eligibility import coverage_matrix
from apps.workers.models import WorkerPayoutBank

# Opening accounts provisioned by the finance migrations. Never seed or reactivate them here.
REQUIRED_ACCOUNTS = set("1000 1010 1020 1030 1040 2000 2010 2020 2030 4000 4010 5000 5010 5020 5030".split())


class Command(BaseCommand):
    help = "Read-only pilot audit for a public service pin. No address or customer record is created."

    def add_arguments(self, parser):
        parser.add_argument("--latitude", required=True, type=float)
        parser.add_argument("--longitude", required=True, type=float)
        parser.add_argument("--city", default="Rawatbhata")

    def handle(self, *args, **options):
        latitude, longitude = options["latitude"], options["longitude"]
        if not valid_pin(latitude, longitude):
            raise CommandError("Provide a valid public test pin.")

        problems = []
        accounts = set(FinanceAccount.objects.filter(is_active=True).values_list("code", flat=True))
        missing = REQUIRED_ACCOUNTS - accounts
        if missing:
            problems.append("Missing or inactive finance accounts: " + ", ".join(sorted(missing)))
        if WorkerPayoutBank.objects.filter(provider="demo").exists():
            problems.append("Demo payout destinations exist. Review test records before rollout.")
        if DispatchConfiguration.objects.filter(pk=1, is_enabled=False).exists():
            problems.append("Worker dispatch is disabled.")

        zones = list(active_zones())
        if any(not zone_configured(z) for z in zones):
            problems.append("An enabled area is missing a valid radius or polygon.")
        expected = options["city"].strip().casefold()
        if any(z.city.name.strip().casefold() != expected for z in zones):
            problems.append("An area outside the selected pilot city is open for bookings.")
        zone = resolve_active_zone(latitude=latitude, longitude=longitude, zones=zones)
        if not zone or zone.city.name.strip().casefold() != expected:
            problems.append("The pin must match exactly one enabled area in the selected pilot city.")
        else:
            pin = SimpleNamespace(latitude=latitude, longitude=longitude, deleted_at=None, user_id=None)
            services, packages = coverage_matrix(pin, zone)
            covered = services_in_zone(Service.objects.filter(pk__in=services), zone)
            ready = 0
            for service in covered:
                if service.pricing_type == "quote" or service.booking_mode == "inspection":
                    if not service_booking_ready(service):
                        problems.append(f"Service {service.pk} needs a valid inspection price.")
                    elif service.visit_fee_worker_payout <= 0:
                        # Mixed visits cannot safely substitute a worker's commission
                        # for a missing component of a fixed appointment payout.
                        problems.append(f"Service {service.pk} needs an inspection worker payout for mixed visits.")
                    else:
                        ready += 1
                    continue
                for variant in service.variants.filter(pk__in=packages, is_active=True):
                    if service_booking_ready(service, variant):
                        ready += 1
                    else:
                        problems.append(f"Package {variant.pk} needs a customer price or worker payout.")
            self.stdout.write(f"Covered services: {len(services)}. Priced packages or inspections: {ready}.")
            if not ready:
                problems.append("No eligible priced package or inspection at this pin.")
        if problems:
            raise CommandError("\n".join(problems))
        self.stdout.write(self.style.SUCCESS(
            "Pilot data checks passed for this pin. Check actual shifts, pricing approval and providers separately."
        ))
