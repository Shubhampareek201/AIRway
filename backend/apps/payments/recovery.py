"""Reconcile a lost checkout callback. The customer supplies only a local payment ID."""
import logging
from uuid import uuid4

import razorpay
from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from drf_spectacular.utils import OpenApiParameter, extend_schema, inline_serializer
from rest_framework import serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.bookings.models import Booking, Order
from .models import Payment

logger = logging.getLogger(__name__)
KEY = "gateway_check_v1"
UNRESOLVED = {"checking", "processing", "unavailable", "review"}


def _configured():
    return (settings.RAZORPAY_KEY_ID not in ("", None, "rzp_test_dummy")
            and settings.RAZORPAY_KEY_SECRET not in ("", None, "dummy_secret"))


def _online(payment):
    return bool(payment and (payment.order_id or payment.booking_id) and payment.razorpay_order_id and payment.amount > 0
                and payment.method == Payment.Method.RAZORPAY
                and payment.status in (Payment.Status.PENDING, Payment.Status.FAILED))


def check_state(payment):
    from .automatic_reversals import state as reversal_state, HELD
    if reversal_state(payment) in HELD:
        return "review"
    from .provider_orders import creation_state
    creation = creation_state(payment)
    if creation in ("creating", "review"):
        # Unattached orders require independent reconciliation, not a second checkout.
        return "review"
    return (payment.raw_response or {}).get(KEY, {}).get("state") if _online(payment) else None


def can_check(payment):
    return _online(payment) and _configured() and check_state(payment) != "review"


def require_clear_attempt(payment):
    if payment and check_state(payment) in UNRESOLVED:
        raise ValueError("This payment is being checked. Do not pay again. Refresh your order for updates.")


def _save_check(payment, state, token):
    raw = dict(payment.raw_response or {})
    raw[KEY] = {"state": state, "token": token, "at": timezone.now().timestamp()}
    # Never extend the original payment window by polling.
    Payment.objects.filter(pk=payment.pk).update(raw_response=raw)
    payment.raw_response = raw


def gateway_queue(queryset, mode):
    """Use identical review criteria for the operator list and dashboard counts."""
    if mode not in ("review", "waiting"):
        return queryset
    states = ["review"] if mode == "review" else ["unavailable", "checking", "processing"]
    criteria = Q(raw_response__gateway_check_v1__state__in=states)
    if mode == "review":
        criteria |= Q(raw_response__gateway_order_create_v1__state__in=("creating", "review"), razorpay_order_id="")
    selected = Q(status__in=(Payment.Status.PENDING, Payment.Status.FAILED)) & criteria
    if mode == "review":
        from .automatic_reversals import HELD
        selected |= Q(raw_response__gateway_reversal_v1__state__in=HELD)
    return queryset.filter(selected)


def flag_gateway_conflict(payment):
    """Keep the attempt on hold only if the signed reference is still current."""
    if not _online(payment):
        return
    with transaction.atomic():
        parent = (Order.objects.select_for_update().get(pk=payment.order_id) if payment.order_id
                  else Booking.objects.select_for_update().get(pk=payment.booking_id))
        current = Payment.objects.select_for_update().filter(
            pk=payment.pk, order_id=payment.order_id, booking_id=payment.booking_id, customer_id=parent.customer_id,
            razorpay_order_id=payment.razorpay_order_id,
        ).first()
        if current and _online(current) and check_state(current) != "review":
            _save_check(current, "review", uuid4().hex)


def _lookup(payment):
    client = razorpay.Client(auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET))
    reply = client.order.payments(payment.razorpay_order_id, timeout=8)
    items = reply.get("items")
    if not isinstance(items, list) or reply.get("count") != len(items):
        return "unavailable", None
    if any(not isinstance(p, dict) or p.get("order_id") != payment.razorpay_order_id
           or not p.get("id") or p.get("amount") != int(payment.amount * 100)
           or p.get("currency") != (payment.order.currency if payment.order_id else "INR") for p in items):
        return "review", None
    live = [p for p in items if p.get("status") != "failed"]
    if not live:
        if any(p.get("captured") or p.get("amount_refunded") for p in items):
            return "review", None
        return "not_captured", None
    if len(live) != 1:
        return "review", None
    entry = live[0]
    if entry.get("status") in ("authorized", "created"):
        return "processing", None
    if (entry.get("status") != "captured" or entry.get("captured") is not True
            or entry.get("amount_refunded") != 0 or entry.get("refund_status")):
        return "review", None
    return "captured", entry


def check_payment(payment_id):
    """Return (public status, version eligible for timeout or None). No lock during lookup."""
    with transaction.atomic():
        payment = Payment.objects.select_for_update().get(pk=payment_id)
        if not _online(payment):
            if check_state(payment) in UNRESOLVED:
                return "review", None
            return payment.status, payment.updated_at if not payment.razorpay_order_id else None
        old = (payment.raw_response or {}).get(KEY, {})
        if check_state(payment) == "review":
            return "review", None
        if not _configured():
            # Keep local dummy checkouts working without using mock credentials on the network.
            return "disabled", None if old.get("state") in UNRESOLVED else payment.updated_at
        cooldown = 30 if old.get("state") == "checking" else 10
        if timezone.now().timestamp() - old.get("at", 0) < cooldown:
            return old["state"], None
        token = uuid4().hex
        _save_check(payment, "checking", token)

    try:
        state, entry = _lookup(payment)
    except Exception:
        logger.warning("Provider lookup unavailable for payment %s", payment_id)
        state, entry = "unavailable", None

    with transaction.atomic():
        parent = (Order.objects.select_for_update().get(pk=payment.order_id) if payment.order_id
                  else Booking.objects.select_for_update().get(pk=payment.booking_id))
        current = Payment.objects.select_for_update().get(pk=payment_id)
        if (not _online(current) or check_state(current) == "review"
                or current.order_id != payment.order_id or current.booking_id != payment.booking_id
                or current.razorpay_order_id != payment.razorpay_order_id
                or (current.raw_response or {}).get(KEY, {}).get("token") != token):
            return current.status, None
        if (current.customer_id != parent.customer_id or current.customer_id != payment.customer_id
                or current.amount != payment.amount
                or current.wallet_amount != payment.wallet_amount
                or current.stage != payment.stage or current.appointment_group_id != payment.appointment_group_id
                or current.extra_work_id != payment.extra_work_id or (payment.order_id and parent.currency != payment.order.currency)):
            state = "review"
        if state == "captured":
            from .verify_view import _process_verified_payment
            try:
                with transaction.atomic():
                    result = _process_verified_payment(
                        current, entry["id"], current.razorpay_order_id, current.customer, "gateway_recovery",
                        gateway_fee_paise=entry.get("fee"), gateway_tax_paise=entry.get("tax"),
                    )
                    current.refresh_from_db()
                    if check_state(current) == "review" and result.status_code == 202:
                        return "review", None
                    if result.status_code >= 400 or current.status not in (Payment.Status.PAID, Payment.Status.REFUNDED):
                        raise ValueError("Capture needs manual reconciliation.")
                    return current.status, None
            except Exception:
                logger.exception("Capture requires review for payment %s", payment_id)
                current.refresh_from_db()
                state = "review"
        if state == "not_captured" and current.updated_at != payment.updated_at:
            state = "processing"
        _save_check(current, state, token)
        return state, current.updated_at if state == "not_captured" else None


class CheckPaymentView(APIView):
    permission_classes = [IsAuthenticated]

    @extend_schema(
        request=None,
        responses=inline_serializer(name="PaymentRecovery", fields={
            "payment_id": serializers.IntegerField(), "state": serializers.CharField(),
        }),
    )
    def post(self, request, payment_id):
        payment = get_object_or_404(
            Payment, pk=payment_id, customer=request.user, order__customer=request.user,
            method=Payment.Method.RAZORPAY,
        )
        state, _ = check_payment(payment.pk)
        return Response({"payment_id": payment.pk, "state": state})


class BookingPaymentStatusView(APIView):
    """Read the owner's receipt without contacting the provider or retrying a charge."""
    permission_classes = [IsAuthenticated]

    @extend_schema(
        parameters=[OpenApiParameter("payment_id", int, description="Local payment reference")],
        responses=inline_serializer(name="BookingPaymentReceipt", fields={
            "booking_id": serializers.IntegerField(),
            "airway_order_id": serializers.IntegerField(allow_null=True),
            "booking_created_at": serializers.DateTimeField(),
            "status": serializers.ChoiceField(choices=[*Payment.Status.values, "multiple", "unpaid"]),
            "payment_id": serializers.IntegerField(required=False),
            "payment_stage": serializers.CharField(required=False),
            "amount": serializers.CharField(required=False),
            "paid_at": serializers.DateTimeField(allow_null=True, required=False),
            "method": serializers.CharField(required=False),
            "check_state": serializers.CharField(allow_null=True, required=False),
        }),
    )
    def get(self, request, booking_id):
        from django.db.models import Q
        from apps.bookings.models import Booking

        booking = get_object_or_404(
            Booking.objects.select_related("order_item"), customer=request.user, pk=booking_id,
        )
        item = getattr(booking, "order_item", None)
        order_id = item.order_id if item else None
        scope = Q(booking_id=booking_id)
        if item:
            scope |= (Q(order_id=order_id, order__customer=request.user)
                      & (Q(appointment_group__isnull=True) | Q(appointment_group_id=booking.appointment_group_id))
                      & (Q(extra_work__isnull=True) | Q(extra_work__booking_id=booking_id)))
        rows = Payment.objects.filter(scope, customer=request.user)
        reference = request.query_params.get("payment_id")
        if reference is not None:
            if not reference.isascii() or not reference.isdigit() or len(reference) > 18:
                return Response({"detail": "Invalid payment reference."}, status=400)
            payment = get_object_or_404(rows, pk=int(reference))
        else:
            entries = list(rows[:2])
            payment = entries[0] if len(entries) == 1 else None
        data = {"booking_id": booking_id, "airway_order_id": order_id,
                "booking_created_at": booking.created_at}
        if payment:
            from .customer_money import reversal_amount
            amount = (reversal_amount(payment) if payment.status == Payment.Status.REFUNDED
                      else payment.amount + payment.wallet_amount)
            data.update(
                payment_id=payment.pk, status=payment.status, payment_stage=payment.stage,
                amount=str(amount), paid_at=payment.paid_at,
                method=payment.method, check_state=check_state(payment),
            )
        else:
            # An order with different stages cannot be summarized by its latest charge.
            data["status"] = "multiple" if entries else "unpaid"
        return Response(data, headers={"Cache-Control": "private, no-store"})
