"""Offline comparison of one order with its successful gateway captures and refunds."""
import csv
import re
from decimal import Decimal, InvalidOperation

from django.core.management.base import BaseCommand, CommandError

from apps.bookings.models import BookingExtraWork, Order
from apps.payments.models import Payment, PaymentRefund

HEADER = ["kind", "reference", "parent", "amount_paise", "currency", "status"]


def read_export(path):
    records = {}
    try:
        with open(path, encoding="utf-8-sig", newline="") as source:
            rows = csv.reader(source, strict=True)
            if next(rows, None) != HEADER:
                raise CommandError("Expected CSV columns " + ",".join(HEADER))
            for number, fields in enumerate(rows, 2):
                if len(fields) != len(HEADER):
                    raise CommandError(f"Invalid number of fields on line {number}.")
                kind, ref, parent, amount, currency, status = fields
                if (kind not in ("capture", "refund") or not ref.strip() or not parent.strip()
                        or not re.fullmatch(r"[0-9]{1,14}", amount) or not currency or not status):
                    raise CommandError(f"Invalid record on line {number}.")
                key = (kind, ref)
                if key in records:
                    raise CommandError(f"Duplicate reference on line {number}.")
                records[key] = (parent, int(amount), currency, status)
    except (OSError, UnicodeError, csv.Error):
        raise CommandError("Cannot read the gateway export as UTF-8 CSV.") from None
    return records


def allocations_match(payment, members, extras):
    rows = (payment.raw_response or {}).get("service_allocation_v1")
    if not isinstance(rows, list) or not rows:
        return False
    seen = set()
    cash = wallet = Decimal(0)
    try:
        for row in rows:
            booking = row["booking_id"]
            key = (booking, row.get("extra_work_id"))
            if (type(booking) is not int or key in seen or booking not in members
                    or (key[1] is not None and (
                        type(key[1]) is not int or extras.get(key[1]) != booking
                        or row.get("allocation_type") != "extra_work" or row.get("order_item_id") is not None))
                    or (key[1] is None and row.get("allocation_type", "service") != "service")
                    or payment.appointment_group_id and members[booking][1] != payment.appointment_group_id
                    or not key[1] and members[booking][0] != row["order_item_id"]):
                return False
            seen.add(key)
            online, credit, total = [Decimal(str(row[k])) for k in ("gateway_amount", "wallet_amount", "total")]
            if any(not v.is_finite() or v < 0 or v != v.quantize(Decimal(".01")) for v in (online, credit, total)):
                return False
            if online + credit != total:
                return False
            cash += online
            wallet += credit
    except (KeyError, TypeError, InvalidOperation, AttributeError):
        return False
    return cash == payment.amount and wallet == payment.wallet_amount


class Command(BaseCommand):
    help = "Read-only order checks. Supply a normalized gateway CSV for external reconciliation."

    def add_arguments(self, parser):
        parser.add_argument("--order", type=int, required=True)
        parser.add_argument("--gateway-csv")

    def handle(self, *args, **options):
        order = Order.objects.filter(pk=options["order"]).first()
        if not order:
            raise CommandError("Order not found.")
        path = options.get("gateway_csv")
        provider = read_export(path) if path else None
        findings, seen = [], set()
        members = {b: (pk, group) for pk, b, group in order.items.values_list(
            "pk", "booking_id", "booking__appointment_group_id"
        )}

        extras = dict(BookingExtraWork.objects.filter(booking_id__in=members).values_list("pk", "booking_id"))

        def compare(label, kind, reference, parent, amount, status):
            key = (kind, reference)
            if not reference or not parent or key in seen:
                findings.append(f"{label} missing or duplicate {kind} reference")
                return
            seen.add(key)
            if provider is not None:
                row = provider.pop(key, None)
                if not row:
                    findings.append(f"{label} absent from gateway export")
                elif row != (parent, int(amount * 100), order.currency, status):
                    findings.append(f"{label} gateway parent, amount, currency or status differs")

        payments = list(order.payments.prefetch_related("refunds").order_by("pk"))
        if not payments:
            findings.append("Order has no local payments")
        for p in payments:
            label = f"Payment {p.pk}"
            if (p.extra_work_id and p.extra_work_id not in extras
                    or p.booking_id and p.booking_id not in members
                    or p.appointment_group_id and not any(group == p.appointment_group_id for _, group in members.values())):
                findings.append(f"{label} inconsistent order membership")
            if p.customer_id != order.customer_id:
                findings.append(f"{label} inconsistent customer")
            if p.wallet_amount and p.stage != Payment.Stage.BALANCE:
                findings.append(f"{label} unexpected wallet contribution")
            if p.status != Payment.Status.PAID:
                findings.append(f"{label} {p.status} requires separate attempt or reversal review")
                continue
            if not p.paid_at:
                findings.append(f"{label} missing paid timestamp")
            if p.method == Payment.Method.RAZORPAY and p.amount > 0:
                compare(label, "capture", p.razorpay_payment_id, p.razorpay_order_id, p.amount, "captured")
            if (p.method != Payment.Method.COD and p.stage in (Payment.Stage.ADVANCE, Payment.Stage.BALANCE)
                    and not allocations_match(p, members, extras)):
                findings.append(f"{label} missing or inconsistent booking allocation")
            if (p.raw_response or {}).get("previous_attempts_v1"):
                findings.append(f"{label} previous attempts require separate review")
            external = wallet = Decimal(0)
            for refund in p.refunds.all():
                key = f"Refund {refund.pk}"
                if (refund.booking_id not in members
                        or refund.extra_work_id and extras.get(refund.extra_work_id) != refund.booking_id
                        or refund.amount != refund.wallet_amount + refund.gateway_amount
                        or refund.order_item_id and members[refund.booking_id][0] != refund.order_item_id):
                    findings.append(f"{key} inconsistent booking or component total")
                external += refund.gateway_amount
                wallet += refund.wallet_amount
                if refund.status != PaymentRefund.Status.PROCESSED:
                    findings.append(f"{key} requires review ({refund.status})")
                if refund.wallet_amount and refund.wallet_component_status != PaymentRefund.ComponentStatus.CREDITED:
                    findings.append(f"{key} wallet credit unconfirmed")
                if refund.gateway_amount:
                    if refund.gateway_component_status != PaymentRefund.ComponentStatus.PROCESSED:
                        findings.append(f"{key} gateway component unconfirmed")
                    compare(key, "refund", refund.gateway_refund_id, p.razorpay_payment_id,
                            refund.gateway_amount, "processed")
            if external > p.amount or wallet > p.wallet_amount:
                findings.append(f"{label} refund components exceed funded amounts")
        if provider:
            findings.append(f"{len(provider)} unmatched gateway record(s)")
        mode = "Gateway comparison" if path else "LOCAL ONLY (gateway not checked)"
        self.stdout.write(f"{mode} | order {order.pk} | {len(payments)} payment(s) | {len(findings)} finding(s)")
        for item in findings:
            self.stdout.write(item)
        if findings:
            raise CommandError("Reconciliation requires review. No records changed.")
