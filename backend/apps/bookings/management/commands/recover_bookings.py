"""Run the booking recovery tasks synchronously for a local server without Beat."""
import logging
import time

from django.core.management.base import BaseCommand, CommandError

from apps.bookings import tasks

logger = logging.getLogger(__name__)


class Command(BaseCommand):
    help = (
        "Apply booking recovery once, or every minute with --watch. "
        "Updates the database and can contact the configured payment gateway. "
        "Use a single scheduler per environment."
    )

    def add_arguments(self, parser):
        parser.add_argument("--watch", action="store_true", help="Repeat until Ctrl+C.")

    def handle(self, *args, **options):
        steps = (
            ("Expired offers", tasks.expire_pending_offers),
            ("Timed-out payments", tasks.timeout_pending_payments),
            ("Expired unpaid checkouts", tasks.expire_unpaid_checkouts),
            ("Refund cases checked", tasks.recover_cancellation_refunds),
            ("Dispatches created", tasks.retry_failed_dispatches),
        )
        try:
            while True:
                failed = []
                for label, task in steps:
                    try:
                        count = task.run()
                        self.stdout.write(f"{label} = {count}")
                    except Exception:
                        failed.append(label)
                        logger.exception("Booking recovery step failed for %s", label)
                if not options["watch"]:
                    if failed:
                        raise CommandError("Failed steps — " + ", ".join(failed))
                    return
                time.sleep(60)
        except KeyboardInterrupt:
            self.stdout.write("Stopped booking recovery.")
