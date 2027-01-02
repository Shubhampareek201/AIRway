from django.core.management.base import BaseCommand, CommandError

from apps.workers.live_bank_provider import configured
from apps.workers.live_payouts import process
from apps.workers.models import LivePayoutAttempt


class Command(BaseCommand):
    help = "Reconcile an uncertain live transfer by exact provider payout ID (never submits money)."

    def add_arguments(self, parser):
        parser.add_argument("--attempt", type=int, required=True)
        parser.add_argument("--provider-payout", required=True)

    def handle(self, *args, **options):
        if not configured():
            raise CommandError("Live provider is disabled.")
        attempt = LivePayoutAttempt.objects.filter(pk=options["attempt"]).first()
        if not attempt or attempt.state not in (
            LivePayoutAttempt.State.SENDING, LivePayoutAttempt.State.REVIEW,
            LivePayoutAttempt.State.PENDING,
        ):
            raise CommandError("An already submitted/uncertain attempt is required.")
        process(attempt.pk, provider_id=options["provider_payout"])
        attempt.refresh_from_db()
        if attempt.provider_id != options["provider_payout"]:
            raise CommandError("Exact provider reference could not be verified. No transfer submitted.")
        self.stdout.write(f"Attempt {attempt.pk}: {attempt.state}; provider status {attempt.provider_status}.")
