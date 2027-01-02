"""Attach a confirmed gateway order to one unresolved local creation claim."""
import razorpay

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError

from apps.payments.models import Payment
from apps.payments.provider_orders import KEY, ACTIVE, attach_created_order


class Command(BaseCommand):
    help = "Reconcile an uncertain order creation using an independently located Razorpay order ID. Does not capture or refund."

    def add_arguments(self, parser):
        parser.add_argument("--payment", required=True, type=int)
        parser.add_argument("--gateway-order", required=True)

    def handle(self, *args, **options):
        payment = Payment.objects.filter(pk=options["payment"]).first()
        attempt = (payment.raw_response or {}).get(KEY, {}) if payment else {}
        if not payment or attempt.get("state") not in ACTIVE or payment.razorpay_order_id:
            raise CommandError("No unresolved creation claim exists for that payment.")
        if settings.RAZORPAY_KEY_ID in ("", "rzp_test_dummy") or settings.RAZORPAY_KEY_SECRET in ("", "dummy_secret"):
            raise CommandError("Configure the correct isolated gateway account first.")
        try:
            client = razorpay.Client(auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET))
            result = client.order.fetch(options["gateway_order"], timeout=8)
            if result.get("id") != options["gateway_order"]:
                raise ValueError("Reference mismatch")
            attach_created_order(payment.pk, attempt["token"], result, independent=True)
        except Exception as exc:
            raise CommandError("Could not independently confirm this claim; the original hold remains.") from exc
        self.stdout.write(self.style.SUCCESS(f"Gateway order attached to payment #{payment.pk}. Use normal capture reconciliation next."))
