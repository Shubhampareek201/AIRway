"""Two-party receipts for cash handed to a professional.

The order lock serializes both sides with online checkout. A worker report is
kept outside Payment so payment timeouts and reconciliation cannot settle it.
"""
from decimal import Decimal
from uuid import uuid4

from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.bookings.models import Booking, BookingAssignment, BookingExtraWork, Order
from apps.notifications.models import Notification

from .models import Payment

KEY = "cash_receipts_v1"


def pending_receipt(order, group_id):
    return next((r for r in (order.metadata or {}).get(KEY, [])
                 if r["group_id"] == group_id and r["status"] == "pending"), None)


def public_receipt(receipt):
    return {k: receipt[k] for k in (
        "id", "group_id", "group_number", "amount", "reported_at", "booking_ids",
    )}


def _save(order, receipts):
    order.metadata = {**(order.metadata or {}), KEY: receipts}
    order.save(update_fields=["metadata", "updated_at"])


def _notify(user_id, order, title, body, receipt):
    from apps.notifications.service import send_push_notification
    notice = Notification.objects.create(
        user_id=user_id, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
        title=title, body=body, channel=Notification.Channel.IN_APP,
        data={"notification_kind": "cash_review", "order_id": order.pk,
              "assignment_id": receipt["assignment_id"] if user_id == receipt["worker_user_id"] else None,
              "appointment_group_id": receipt["group_id"],
              "booking_id": receipt["booking_ids"][0], "cash_receipt_id": receipt["id"]},
    )
    transaction.on_commit(
        lambda: send_push_notification(notice.user, title, body, data=notice.data),
        robust=True,
    )


def _cash_terms(order, group_id, worker_id):
    if order.status == Order.Status.CANCELLED or order.currency != "INR":
        raise ValueError("This order is unavailable for cash collection.")
    if group_id is None and order.appointment_groups.exists():
        raise ValueError("Select a specific appointment for cash collection.")
    members = list(order.items.filter(booking__appointment_group_id=group_id)
                   .exclude(booking__status=Booking.Status.CANCELLED)
                   .select_related("booking__assignment", "booking__completion_otp").order_by("pk"))
    if not members or any(i.booking.status != Booking.Status.COMPLETED for i in members):
        raise ValueError("Every active service in this appointment must be completed first.")
    if any(getattr(getattr(i.booking, "assignment", None), "worker_id", None) != worker_id
           for i in members):
        raise ValueError("Cash collection is unavailable for multiple workers. Please pay online.")
    if any(not getattr(getattr(i.booking, "completion_otp", None), "verified_at", None) for i in members):
        raise ValueError("Each service needs a verified completion OTP before cash collection.")
    if not order.payments.filter(stage=Payment.Stage.ADVANCE, status=Payment.Status.PAID,
                                 appointment_group__isnull=True).exists():
        raise ValueError("The order advance must be paid before collecting its balance.")
    balances = order.payments.filter(stage=Payment.Stage.BALANCE)
    if group_id is not None:
        balances = balances.filter(Q(appointment_group_id=group_id) | Q(appointment_group__isnull=True))
    if balances.exists():
        raise ValueError("A balance payment already exists. Check payment history before taking cash.")
    rows = (order.metadata or {}).get("payment_allocation_v1", {}).get("balance", [])
    amounts = {row["order_item_id"]: Decimal(str(row["amount"])) for row in rows}
    if any(i.pk not in amounts for i in members):
        raise ValueError("Missing service allocation. Contact AIRway support.")
    from apps.workers.protection import group_has_protection
    if group_has_protection(order, group_id):
        raise ValueError("AIRway funded this worker's service pay. Use online balance payment or contact support.")
    ids = [i.booking_id for i in members]
    amount = sum(amounts[i.pk] for i in members)
    extras = BookingExtraWork.objects.filter(
        booking_id__in=ids, appointment_group_id=group_id, status=BookingExtraWork.Status.APPROVED,
        payment_choice=BookingExtraWork.PaymentChoice.ADD_TO_BALANCE, payment_status="pending",
    ).order_by("pk")
    extra_rows = [(pk, value) for pk, value in extras.values_list("pk", "total_amount")]
    amount += sum(value for _, value in extra_rows)
    if amount <= 0:
        raise ValueError("No cash balance is due.")
    return {"amount": format(amount, ".2f"), "booking_ids": ids,
            "extra_ids": [pk for pk, _ in extra_rows]}


def worker_cash_state(booking, worker_id):
    item = getattr(booking, "order_item", None)
    if not item or booking.status != Booking.Status.COMPLETED:
        return {}
    order, group_id = item.order, booking.appointment_group_id
    pending = pending_receipt(order, group_id)
    if pending:
        return {"status": "awaiting_customer", "amount": pending["amount"]}
    balances = order.payments.filter(
        Q(appointment_group_id=group_id) | Q(appointment_group__isnull=True),
        stage=Payment.Stage.BALANCE,
    )
    paid = balances.filter(status=Payment.Status.PAID).first()
    if paid:
        if paid.method == Payment.Method.COD:
            return {"status": "settled", "method": "cash", "amount": format(paid.amount, ".2f")}
        return {"status": "settled", "method": "wallet" if paid.method == Payment.Method.WALLET else "online"}
    from .stage_rules import fully_covered_inspection
    if fully_covered_inspection(item):
        return {"status": "settled", "method": "advance"}
    if balances.exists():
        # A late callback may still arrive. Never enable cash over an online attempt.
        retry = not balances.exclude(status=Payment.Status.FAILED).exists()
        return {"status": "online_attempt", "retry": retry}
    try:
        terms = _cash_terms(order, group_id, worker_id)
    except ValueError:
        return {}
    last = next((r for r in reversed((order.metadata or {}).get(KEY, []))
                 if r["group_id"] == group_id and r["worker_id"] == worker_id), None)
    return {"status": "available", "amount": terms["amount"],
            "declined": bool(last and last["status"] == "declined")}


@transaction.atomic
def report_cash(assignment, expected_amount):
    booking = assignment.booking
    item = getattr(booking, "order_item", None)
    if item is None or booking.status != Booking.Status.COMPLETED:
        raise ValueError("Cash can only be recorded for a completed order service.")
    order = Order.objects.select_for_update().get(pk=item.order_id)
    group_id = booking.appointment_group_id
    if order.customer_id == assignment.worker.user_id:
        raise ValueError("A professional cannot confirm their own payment.")
    terms = _cash_terms(order, group_id, assignment.worker_id)
    if booking.pk not in terms["booking_ids"] or expected_amount != terms["amount"]:
        raise ValueError("Refresh the job and check the current cash amount.")
    receipt = pending_receipt(order, group_id)
    if not receipt:
        receipt = {
            **terms, "id": str(uuid4()), "status": "pending", "group_id": group_id,
            "group_number": booking.appointment_group.group_number if group_id else None,
            "worker_id": assignment.worker_id, "worker_user_id": assignment.worker.user_id,
            "assignment_id": assignment.pk, "reported_at": timezone.now().isoformat(),
        }
        _save(order, [*(order.metadata or {}).get(KEY, []), receipt])
        _notify(order.customer_id, order, "Did you pay cash?",
                f"Review the ₹{terms['amount']} cash report for order #{order.pk}. Confirm only if you paid in cash.",
                receipt)
    return Response({
        "detail": "Waiting for the customer to confirm cash in the order.",
        "payment_status": "awaiting_customer", "receipt": public_receipt(receipt),
    }, status=202)


class CustomerCashReceiptView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, order_id, receipt_id):
        from .verify_view import _process_verified_payment

        order = get_object_or_404(Order.objects.select_for_update(), pk=order_id, customer=request.user)
        receipts = (order.metadata or {}).get(KEY, [])
        receipt = next((r for r in receipts if r["id"] == str(receipt_id)), None)
        if not receipt:
            return Response({"detail": "Cash report not found."}, status=404)
        decision = request.data.get("decision")
        if decision not in ("confirmed", "declined") or request.data.get("expected_amount") != receipt["amount"]:
            return Response({"detail": "Review the reported cash amount and choose a response."}, status=400)
        if receipt["status"] != "pending":
            if receipt["status"] != decision:
                return Response({"detail": "This report was already reviewed."}, status=409)
            return Response({"status": decision, "payment_id": receipt.get("payment_id")})

        if decision == "confirmed":
            try:
                terms = _cash_terms(order, receipt["group_id"], receipt["worker_id"])
            except ValueError as exc:
                return Response({"detail": str(exc)}, status=409)
            if any(receipt[k] != value for k, value in terms.items()) or not BookingAssignment.objects.filter(
                pk=receipt["assignment_id"], worker_id=receipt["worker_id"],
                worker__user_id=receipt["worker_user_id"], booking_id__in=terms["booking_ids"],
            ).exists():
                return Response({"detail": "The appointment changed. Review it before confirming cash."}, status=409)

        now = timezone.now().isoformat()
        receipt.update(status=decision, reviewed_at=now, reviewed_by=request.user.pk)
        if decision == "confirmed":
            payment = Payment.objects.create(
                order=order, customer=request.user, appointment_group_id=receipt["group_id"],
                stage=Payment.Stage.BALANCE, method=Payment.Method.COD, amount=Decimal(receipt["amount"]),
                status=Payment.Status.PENDING,
                raw_response={"cash_collection": {
                    "receipt_id": receipt["id"], "confirmed_by_worker_id": receipt["worker_id"],
                    "confirmed_at": receipt["reported_at"], "confirmed_by_customer_id": request.user.pk,
                    "customer_confirmed_at": now, "completion_otp_booking_ids": receipt["booking_ids"],
                }},
            )
            receipt["payment_id"] = payment.pk
        _save(order, receipts)
        if decision == "confirmed":
            result = _process_verified_payment(payment, "", "", request.user, "customer_confirmed_cash")
            payment.refresh_from_db()
            if result.status_code >= 400 or payment.status != Payment.Status.PAID:
                transaction.set_rollback(True)
                return Response({"detail": "Cash could not be confirmed. Refresh before retrying."}, status=409)
        _notify(receipt["worker_user_id"], order, f"Cash report {decision}",
                f"The customer {decision} the ₹{receipt['amount']} cash report for order #{order.pk}.", receipt)
        return Response({"status": decision, "payment_id": receipt.get("payment_id")})
