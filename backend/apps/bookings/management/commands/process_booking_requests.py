"""Local equivalent of the booking maintenance schedule for runserver users."""
import logging
import time

from django.core.management.base import BaseCommand
from django.db import close_old_connections

from apps.bookings.tasks import (
    dispatch_due_recurring_wash_visits, expire_pending_offers, expire_unpaid_checkouts,
    recover_cancellation_refunds, retry_failed_dispatches, process_market_follow_ups,
    timeout_pending_payments,
)

logger = logging.getLogger(__name__)


class Command(BaseCommand):
    help = "Process booking alerts and expiry locally. Use --watch when Celery Beat is not running."
    requires_migrations_checks = True

    def add_arguments(self, parser):
        parser.add_argument("--watch", action="store_true", help="Keep processing every 30 seconds.")

    def handle(self, *args, **options):
        watch = options["watch"]
        if watch:
            self.stdout.write("Watching AIRway bookings. Press Ctrl+C to stop.")
        try:
            while True:
                close_old_connections()
                for task in (expire_pending_offers, retry_failed_dispatches,
                             dispatch_due_recurring_wash_visits, expire_unpaid_checkouts,
                             recover_cancellation_refunds, timeout_pending_payments,
                             process_market_follow_ups):
                    try:
                        task()
                    except Exception:
                        if not watch:
                            raise
                        logger.exception("Failed to run %s. Will retry.", task.name)
                        close_old_connections()
                if not watch:
                    self.stdout.write("Booking maintenance pass complete.")
                    return
                time.sleep(30)
        except KeyboardInterrupt:
            self.stdout.write("Stopped watching bookings.")
        finally:
            close_old_connections()
