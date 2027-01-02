import hmac
import hashlib
import json
import logging
from datetime import timedelta
from decimal import Decimal
from django.conf import settings
from django.db import transaction
from django.utils import timezone
from rest_framework import status, permissions
from rest_framework.views import APIView
from rest_framework.response import Response
from django.shortcuts import get_object_or_404

from apps.bookings.models import Booking, BookingStatusHistory, Order
from apps.notifications.models import Notification
from .models import Payment, PaymentWebhookEvent
from .stage_rules import balance_eligible

logger = logging.getLogger(__name__)


def _record_gateway_fee_snapshot(payment, fee_paise=None, tax_paise=None):
    """Store Razorpay's confirmed fee and fee-GST once; unknown is never treated as zero."""
    if payment.gateway_fee_recorded_at is not None:
        return False
    if payment.amount == 0:
        payment.gateway_fee_amount = Decimal("0.00")
        payment.gateway_fee_tax_amount = Decimal("0.00")
        payment.gateway_fee_recorded_at = timezone.now()
        return True
    if fee_paise is None or tax_paise is None:
        return False
    try:
        fee = int(fee_paise)
        tax = int(tax_paise)
    except (TypeError, ValueError, OverflowError):
        return False
    if fee < 0 or tax < 0:
        return False
    payment.gateway_fee_amount = (Decimal(fee) / Decimal("100")).quantize(Decimal("0.01"))
    payment.gateway_fee_tax_amount = (Decimal(tax) / Decimal("100")).quantize(Decimal("0.01"))
    payment.gateway_fee_recorded_at = timezone.now()
    return True


def _process_verified_payment(
    payment, razorpay_payment_id, razorpay_order_id, customer, source,
    gateway_fee_paise=None, gateway_tax_paise=None,
):
    """
    Process a verified payment. Called by both checkout verification
    and webhook handlers.
    """
    # Idempotency check: skip if already processed
    if payment.status in [Payment.Status.PAID, Payment.Status.REFUNDED]:
        if _record_gateway_fee_snapshot(payment, gateway_fee_paise, gateway_tax_paise):
            payment.save(update_fields=[
                "gateway_fee_amount", "gateway_fee_tax_amount",
                "gateway_fee_recorded_at", "updated_at",
            ])
        if payment.status == Payment.Status.PAID:
            from apps.finance.services import record_payment_capture
            record_payment_capture(payment, source=source)
        logger.info(
            "Payment %s already settled with status %s; skipping re-process",
            payment.id, payment.status,
        )
        return Response({
            "detail": "Payment already settled.",
            "status": payment.status,
            "payment_id": payment.id,
        })

    with transaction.atomic():
        if payment.order_id:
            Order.objects.select_for_update().only("pk").get(pk=payment.order_id)
        payment = Payment.objects.select_for_update().get(pk=payment.pk)
        if razorpay_order_id and payment.razorpay_order_id != razorpay_order_id:
            return Response({"detail": "Payment attempt changed. Refresh the order."}, status=409)
        if payment.status in [Payment.Status.PAID, Payment.Status.REFUNDED]:
            if _record_gateway_fee_snapshot(payment, gateway_fee_paise, gateway_tax_paise):
                payment.save(update_fields=[
                    "gateway_fee_amount", "gateway_fee_tax_amount",
                    "gateway_fee_recorded_at", "updated_at",
                ])
            if payment.status == Payment.Status.PAID:
                from apps.finance.services import record_payment_capture
                record_payment_capture(payment, source=source)
            return Response({
                "detail": "Payment already settled.",
                "status": payment.status,
                "payment_id": payment.id,
            })

        cash_balance = payment.stage == Payment.Stage.BALANCE and payment.method == Payment.Method.COD
        if cash_balance:
            receipt = (payment.raw_response or {}).get("cash_collection", {})
            if (source != "customer_confirmed_cash" or not receipt.get("confirmed_by_worker_id")
                    or receipt.get("confirmed_by_customer_id") != payment.customer_id
                    or payment.wallet_amount or razorpay_order_id or razorpay_payment_id):
                return Response({"detail": "Cash requires a matching customer receipt."}, status=409)

        if payment.order_id and payment.stage in (Payment.Stage.ADVANCE, Payment.Stage.BALANCE):
            staged_order = Order.objects.select_for_update().get(pk=payment.order_id)
            allocation = (staged_order.metadata or {}).get("payment_allocation_v1", {})
            stage_rows = allocation.get(
                "advance" if payment.stage == Payment.Stage.ADVANCE else "balance", []
            )
            active_items_query = staged_order.items.exclude(
                booking__status=Booking.Status.CANCELLED
            )
            if payment.appointment_group_id:
                active_items_query = active_items_query.filter(
                    booking__appointment_group_id=payment.appointment_group_id
                )
            active_ids = set(active_items_query.values_list("id", flat=True))
            expected_stage_total = sum(
                (
                    Decimal(str(row.get("amount", "0")))
                    for row in stage_rows
                    if row.get("order_item_id") in active_ids
                ),
                Decimal("0.00"),
            )
            if payment.stage == Payment.Stage.BALANCE:
                from apps.bookings.models import BookingExtraWork
                extra_work_due = BookingExtraWork.objects.filter(
                    booking__order_item__order=staged_order,
                    booking_id__in=active_items_query.values_list("booking_id", flat=True),
                    status=BookingExtraWork.Status.APPROVED,
                    payment_choice=BookingExtraWork.PaymentChoice.ADD_TO_BALANCE,
                    payment_status="pending",
                )
                if payment.appointment_group_id:
                    extra_work_due = extra_work_due.filter(appointment_group_id=payment.appointment_group_id)
                else:
                    extra_work_due = extra_work_due.filter(appointment_group__isnull=True)
                expected_stage_total += sum(
                    extra_work_due.values_list("total_amount", flat=True),
                    Decimal("0.00"),
                )
            captured_stage_total = payment.amount + payment.wallet_amount
            if captured_stage_total != expected_stage_total:
                logger.warning(
                    "Captured payment %s no longer matches active %s allocation (%s vs %s); reversing",
                    payment.pk, payment.stage, captured_stage_total, expected_stage_total,
                )
                try:
                    refund = {"status": "wallet_only"}
                    if payment.amount > 0:
                        if not razorpay_payment_id:
                            raise ValueError("Captured Razorpay payment ID is missing for reversal.")
                        import razorpay
                        gateway = razorpay.Client(
                            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                        )
                        gateway_payment = gateway.payment.fetch(razorpay_payment_id)
                        remaining = int(payment.amount * 100) - int(gateway_payment.get("amount_refunded", 0))
                        if remaining > 0:
                            refund = gateway.payment.refund(
                                razorpay_payment_id,
                                {
                                    "amount": remaining,
                                    "notes": {
                                        "airway_payment_id": str(payment.pk),
                                        "reason": "Order service allocation changed before payment capture",
                                    },
                                },
                            )
                        else:
                            refund = {"status": "already_refunded"}
                    if payment.wallet_amount > 0:
                        from apps.wallet.services import release_wallet_reservation
                        release_wallet_reservation(
                            payment,
                            reason="Payment reversed because active service allocation changed.",
                        )
                    payment.razorpay_payment_id = razorpay_payment_id
                    payment.status = Payment.Status.REFUNDED
                    payment.failed_at = timezone.now()
                    payment.raw_response = {
                        **(payment.raw_response or {}),
                        "automatic_refund": refund,
                        "expected_stage_total": str(expected_stage_total),
                        "captured_stage_total": str(captured_stage_total),
                        "reason": "Payment attempt no longer matched active service allocations.",
                        "refunded_at": timezone.now().isoformat(),
                        "source": source,
                    }
                    payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
                    Notification.objects.create(
                        user=payment.customer,
                        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                        title="Payment reversed",
                        body="Your payment was reversed because the active services in your order changed before payment completed. Please review the updated order and retry.",
                        channel=Notification.Channel.IN_APP,
                        data={"order_id": payment.order_id, "payment_id": payment.pk},
                    )
                    return Response(
                        {"detail": "Payment reversed because the active service allocation changed.", "status": payment.status, "payment_id": payment.pk},
                        status=status.HTTP_200_OK,
                    )
                except Exception:
                    logger.exception("Could not reverse stale staged payment %s", payment.pk)
                    return Response(
                        {"detail": "Payment was captured but automatic reversal could not be confirmed. AIRway support must reconcile it.", "payment_id": payment.pk},
                        status=status.HTTP_502_BAD_GATEWAY,
                    )

        if payment.order_id and payment.stage == Payment.Stage.BALANCE:
            balance_order = Order.objects.select_for_update().get(pk=payment.order_id)
            active_balance_items = balance_order.items.exclude(
                booking__status=Booking.Status.CANCELLED
            )
            if payment.appointment_group_id:
                active_balance_items = active_balance_items.filter(
                    booking__appointment_group_id=payment.appointment_group_id
                )
            unpaid_balance_items = [
                item for item in active_balance_items.select_related("booking")
                if not balance_eligible(item.booking)
            ]
            if not active_balance_items.exists() or unpaid_balance_items:
                logger.error("Balance payment %s captured before all bookings were verified complete", payment.pk)
                try:
                    refund = {"status": "wallet_only"}
                    if razorpay_payment_id and payment.amount > 0:
                        import razorpay
                        gateway = razorpay.Client(
                            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                        )
                        gateway_payment = gateway.payment.fetch(razorpay_payment_id)
                        remaining = int(payment.amount * 100) - int(gateway_payment.get("amount_refunded", 0))
                        if remaining > 0:
                            refund = gateway.payment.refund(
                                razorpay_payment_id,
                                {
                                    "amount": remaining,
                                    "notes": {
                                        "airway_payment_id": str(payment.pk),
                                        "reason": "Balance captured before all service completions were verified",
                                    },
                                },
                            )
                        else:
                            refund = {"status": "already_refunded"}
                    if payment.wallet_amount > 0:
                        from apps.wallet.services import release_wallet_reservation
                        release_wallet_reservation(
                            payment,
                            reason="Balance payment reversed because service completion was not verified.",
                        )
                    payment.razorpay_payment_id = razorpay_payment_id
                    payment.status = Payment.Status.REFUNDED
                    payment.failed_at = timezone.now()
                    payment.raw_response = {
                        **(payment.raw_response or {}),
                        "automatic_refund": refund,
                        "reason": "Service completion was not verified at balance capture.",
                        "refunded_at": timezone.now().isoformat(),
                        "source": source,
                    }
                    payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
                    Notification.objects.create(
                        user=payment.customer,
                        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                        title="Balance payment reversed",
                        body="Your final payment was reversed because all service completions were not verified. AIRway support will follow up if the gateway refund is still processing.",
                        channel=Notification.Channel.IN_APP,
                        data={"order_id": payment.order_id, "payment_id": payment.pk},
                    )
                    return Response(
                        {"detail": "Balance payment was reversed because service completion was not verified.", "status": payment.status, "payment_id": payment.pk},
                        status=status.HTTP_200_OK,
                    )
                except Exception:
                    logger.exception("Could not automatically reverse premature balance capture %s", payment.pk)
                    return Response(
                        {"detail": "Payment was captured but automatic reversal could not be confirmed. AIRway support must reconcile it.", "payment_id": payment.pk},
                        status=status.HTTP_502_BAD_GATEWAY,
                    )

        if payment.order_id and payment.stage in (Payment.Stage.ADVANCE, Payment.Stage.EXTRA_WORK):
            parent = Order.objects.select_for_update().get(pk=payment.order_id)
            active = parent.items.exclude(booking__status=Booking.Status.CANCELLED)
            if payment.stage == Payment.Stage.EXTRA_WORK:
                from apps.bookings.models import BookingExtraWork
                eligible = BookingExtraWork.objects.select_for_update().filter(
                    pk=payment.extra_work_id, booking_id__in=active.values("booking_id"),
                    status=BookingExtraWork.Status.APPROVED,
                    payment_choice=BookingExtraWork.PaymentChoice.SEPARATE,
                    payment_status="pending", total_amount=payment.wallet_amount + payment.amount,
                ).exists()
            else:
                eligible = active.exists()
            if parent.status == Order.Status.CANCELLED or not eligible:
                try:
                    refund = {"status": "wallet_only"}
                    if razorpay_payment_id and payment.amount > 0:
                        import razorpay
                        gateway = razorpay.Client(
                            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                        )
                        gateway_payment = gateway.payment.fetch(razorpay_payment_id)
                        remaining = int(payment.amount * 100) - int(gateway_payment.get("amount_refunded", 0))
                        if remaining > 0:
                            refund = gateway.payment.refund(
                                razorpay_payment_id,
                                {
                                    "amount": remaining,
                                    "notes": {
                                        "airway_payment_id": str(payment.pk),
                                        "reason": "Service no longer payable before settlement",
                                    },
                                },
                            )
                        else:
                            refund = {"status": "already_refunded"}
                    elif payment.amount > 0:
                        raise ValueError("Captured Razorpay payment ID is missing for refund.")
                    if payment.wallet_amount > 0:
                        from apps.wallet.services import release_wallet_reservation
                        release_wallet_reservation(
                            payment,
                            reason="Service no longer payable before settlement.",
                        )
                    payment.razorpay_payment_id = razorpay_payment_id
                    payment.status = Payment.Status.REFUNDED
                    payment.failed_at = timezone.now()
                    payment.raw_response = {
                        **(payment.raw_response or {}),
                        "automatic_refund": refund,
                        "reason": "Service no longer payable before settlement.",
                        "refunded_at": timezone.now().isoformat(),
                        "source": source,
                    }
                    payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
                    Notification.objects.create(
                        user=payment.customer,
                        type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                        title="Payment reversal",
                        body="This payment could not be applied to the service. See your order for reversal details.",
                        channel=Notification.Channel.IN_APP,
                        data={"order_id": payment.order_id, "payment_id": payment.pk},
                    )
                    return Response(
                        {"detail": "Payment reversed because the service is no longer payable.", "status": payment.status, "payment_id": payment.pk},
                        status=status.HTTP_200_OK,
                    )
                except Exception:
                    logger.exception("Could not automatically reverse payment for order %s", payment.order_id)
                    return Response(
                        {"detail": "Payment was captured but automatic refund could not be confirmed. AIRway support must reconcile it.", "payment_id": payment.pk},
                        status=status.HTTP_502_BAD_GATEWAY,
                    )

        if payment.order_id and payment.wallet_amount > 0:
            from apps.wallet.services import capture_wallet_reservation

            try:
                captured_reservation = capture_wallet_reservation(
                    payment,
                    razorpay_payment_id=razorpay_payment_id,
                )
                if (
                    captured_reservation is None
                    or captured_reservation.status != "captured"
                ):
                    raise ValueError("Wallet reservation is missing or not captured.")
            except ValueError as exc:
                # A checkout opened before the balance-only policy may still receive
                # a callback. Release its hold and reverse only the online capture.
                if payment.stage != Payment.Stage.BALANCE:
                    from apps.wallet.services import release_wallet_reservation
                    release_wallet_reservation(payment, reason="Wallet is available only for the final balance.")
                logger.error(
                    "Cannot settle wallet component for payment %s: %s",
                    payment.id, exc,
                )
                # Razorpay has already captured the external component, but
                # the released wallet funds may no longer be available. Refund
                # the captured gateway amount rather than marking an underpaid
                # order as paid.
                if not razorpay_payment_id or payment.amount <= 0:
                    return Response(
                        {
                            "detail": "Wallet funds are unavailable for payment reconciliation.",
                            "status": payment.status,
                            "payment_id": payment.id,
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                try:
                    import razorpay

                    gateway = razorpay.Client(
                        auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                    )
                    gateway_payment = gateway.payment.fetch(razorpay_payment_id)
                    expected_refund_paise = int(payment.amount * 100)
                    already_refunded_paise = int(gateway_payment.get("amount_refunded", 0))
                    remaining_refund_paise = expected_refund_paise - already_refunded_paise
                    if remaining_refund_paise > 0:
                        refund = gateway.payment.refund(
                            razorpay_payment_id,
                            {
                                "amount": remaining_refund_paise,
                                "notes": {
                                    "airway_payment_id": str(payment.id),
                                    "reason": "Wallet portion could not be applied at capture",
                                },
                            },
                        )
                    else:
                        refund = {"status": "already_refunded"}
                except Exception:
                    logger.exception(
                        "Automatic Razorpay refund failed for late payment %s",
                        payment.id,
                    )
                    return Response(
                        {
                            "detail": "Payment was captured but automatic refund could not be confirmed. AIRway support will reconcile it.",
                            "status": payment.status,
                            "payment_id": payment.id,
                        },
                        status=status.HTTP_502_BAD_GATEWAY,
                    )

                payment.razorpay_payment_id = razorpay_payment_id
                payment.status = Payment.Status.REFUNDED
                payment.failed_at = timezone.now()
                payment.raw_response = {
                    **(payment.raw_response or {}),
                    "razorpay_order_id": razorpay_order_id,
                    "razorpay_payment_id": razorpay_payment_id,
                    "automatic_refund": refund,
                    "reason": "Wallet portion could not be applied at capture.",
                    "refunded_at": timezone.now().isoformat(),
                    "source": source,
                }
                payment.save(
                    update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"]
                )
                Notification.objects.create(
                    user=payment.customer,
                    type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                    title="Online payment reversal",
                    body="The wallet portion could not be applied. Check your order for the online payment reversal.",
                    channel=Notification.Channel.IN_APP,
                    data={
                        "order_id": payment.order_id,
                        "payment_id": payment.id,
                        "refund_id": refund.get("id") if isinstance(refund, dict) else None,
                    },
                )
                logger.warning(
                    "Late Razorpay payment %s was refunded because wallet funds were unavailable",
                    payment.id,
                )
                return Response(
                    {
                        "detail": "Payment reversed because the wallet portion could not be applied.",
                        "status": payment.status,
                        "payment_id": payment.id,
                        "airway_order_id": payment.order_id,
                    },
                    status=status.HTTP_200_OK,
                )

        _record_gateway_fee_snapshot(payment, gateway_fee_paise, gateway_tax_paise)
        payment.status = Payment.Status.PAID
        payment.razorpay_payment_id = razorpay_payment_id
        payment.razorpay_signature = "" if cash_balance else "verified"
        payment.paid_at = timezone.now()
        payment.raw_response = {
            **(payment.raw_response or {}),
            "razorpay_order_id": razorpay_order_id,
            "razorpay_payment_id": razorpay_payment_id,
            "verified_at": timezone.now().isoformat(),
            "source": source,
        }
        payment.save()

        from apps.finance.services import record_payment_capture
        record_payment_capture(payment, source=source)

        if payment.extra_work_id:
            extra_work = payment.extra_work
            extra_work.payment_status = "paid"
            extra_work.save(update_fields=["payment_status", "updated_at"])
            from apps.workers.earnings import sync_worker_earning
            sync_worker_earning(extra_work.booking_id, payment.pk)
            Notification.objects.create(
                user=payment.customer,
                type=Notification.Type.PAYMENT_SUCCESS,
                title="Extra work payment successful",
                body=f"Your additional work payment of ₹{payment.amount + payment.wallet_amount} was received.",
                channel=Notification.Channel.IN_APP,
                data={
                    "order_id": payment.order_id,
                    "booking_id": extra_work.booking_id,
                    "extra_work_id": extra_work.pk,
                    "payment_id": payment.pk,
                },
            )
            return Response({
                "detail": "Extra-work payment successful.",
                "status": payment.status,
                "payment_id": payment.pk,
                "payment_stage": payment.stage,
                "extra_work_id": extra_work.pk,
                "razorpay_payment_id": razorpay_payment_id,
                "paid_at": payment.paid_at.isoformat() if payment.paid_at else None,
            }, status=status.HTTP_200_OK)

        # Parent-order staged settlement. Advance capture unlocks dispatch;
        # balance capture closes the order. Neither stage marks the order paid
        # prematurely.
        if payment.order_id:
            parent_order = Order.objects.select_for_update().get(pk=payment.order_id)
            order_items = list(parent_order.items.select_related("booking").order_by("id"))
            if payment.stage == Payment.Stage.ADVANCE:
                # The captured advance is the paid-booking event for campaign eligibility.
                # This runs in the same transaction as payment settlement and is idempotent.
                from apps.bookings.campaigns import redeem_customer_campaigns_for_order
                redeem_customer_campaigns_for_order(order=parent_order)
                if parent_order.status not in (
                    Order.Status.AWAITING_ASSIGNMENT,
                    Order.Status.AWAITING_PAYMENT,
                    Order.Status.PARTIALLY_CANCELLED,
                ):
                    logger.warning("Advance payment %s captured for order in state %s", payment.pk, parent_order.status)
                else:
                    if parent_order.status != Order.Status.PARTIALLY_CANCELLED:
                        parent_order.status = Order.Status.AWAITING_ASSIGNMENT
                        parent_order.save(update_fields=["status", "updated_at"])
                    from apps.bookings.dispatcher import DispatcherService
                    # A matching failure must not roll back a verified capture.
                    try:
                        with transaction.atomic():
                            DispatcherService.dispatch_order(parent_order)
                    except Exception:
                        logger.exception("Dispatch deferred for paid order %s", parent_order.pk)
                message = f"Your advance payment for AIRway order #{parent_order.id} was received. We are arranging your services."
            elif payment.stage == Payment.Stage.BALANCE:
                from apps.bookings.models import BookingExtraWork
                extra_work_due = BookingExtraWork.objects.filter(
                    booking__order_item__order=parent_order,
                    booking_id__in=[row.booking_id for row in order_items if row.booking.status != Booking.Status.CANCELLED],
                    status=BookingExtraWork.Status.APPROVED,
                    payment_choice=BookingExtraWork.PaymentChoice.ADD_TO_BALANCE,
                    payment_status="pending",
                )
                if payment.appointment_group_id:
                    extra_work_due = extra_work_due.filter(appointment_group_id=payment.appointment_group_id)
                else:
                    extra_work_due = extra_work_due.filter(appointment_group__isnull=True)
                extra_work_due.update(payment_status="paid", updated_at=timezone.now())
                all_active_order_items = [
                    row for row in order_items
                    if row.booking.status != Booking.Status.CANCELLED
                ]
                active_order_items = (
                    [
                        row for row in all_active_order_items
                        if row.booking.appointment_group_id == payment.appointment_group_id
                    ]
                    if payment.appointment_group_id else all_active_order_items
                )
                unpaid_order_items = [
                    row for row in active_order_items
                    if not balance_eligible(row.booking)
                ]
                if not active_order_items or unpaid_order_items:
                    logger.error("Balance payment %s captured before its active services completed", payment.pk)
                    return Response({"detail": "Captured payment requires reconciliation: the services for this payment must be complete.", "payment_id": payment.pk}, status=status.HTTP_409_CONFLICT)

                if payment.appointment_group_id:
                    allocation = (parent_order.metadata or {}).get("payment_allocation_v1", {})
                    balance_rows = allocation.get("balance", [])
                    active_group_ids = {
                        row.booking.appointment_group_id
                        for row in all_active_order_items
                        if row.booking.appointment_group_id
                    }
                    paid_group_ids = set(
                        Payment.objects.filter(
                            order=parent_order,
                            stage=Payment.Stage.BALANCE,
                            status=Payment.Status.PAID,
                            appointment_group_id__in=active_group_ids,
                        ).values_list("appointment_group_id", flat=True)
                    )
                    all_group_balances_paid = True
                    for group_id in active_group_ids:
                        group_item_ids = {
                            row.id for row in order_items
                            if row.booking.appointment_group_id == group_id
                            and row.booking.status != Booking.Status.CANCELLED
                        }
                        group_due = sum(
                            (
                                Decimal(str(item.get("amount", "0")))
                                for item in balance_rows
                                if item.get("order_item_id") in group_item_ids
                            ),
                            Decimal("0.00"),
                        )
                        if group_due > 0 and group_id not in paid_group_ids:
                            all_group_balances_paid = False
                    if all_group_balances_paid:
                        parent_order.status = (
                            Order.Status.PARTIALLY_CANCELLED
                            if any(row.booking.status == Booking.Status.CANCELLED for row in order_items)
                            else Order.Status.PAID
                        )
                        parent_order.save(update_fields=["status", "updated_at"])
                        from apps.bookings.models import RecurringWashPlan
                        RecurringWashPlan.objects.filter(
                            order=parent_order,
                            status=RecurringWashPlan.Status.AWAITING_PAYMENT,
                        ).update(
                            status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
                            updated_at=timezone.now(),
                        )
                        recurring_plan = RecurringWashPlan.objects.filter(
                            order=parent_order,
                            status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
                        ).first()
                        if recurring_plan:
                            from apps.bookings.recurring import (
                                generate_recurring_wash_visit_ledger,
                                create_pending_recurring_visit_bookings,
                            )
                            generate_recurring_wash_visit_ledger(recurring_plan)
                            create_pending_recurring_visit_bookings(recurring_plan)
                    else:
                        if any(row.booking.status == Booking.Status.CANCELLED for row in order_items):
                            parent_order.status = Order.Status.PARTIALLY_CANCELLED
                            parent_order.save(update_fields=["status", "updated_at"])
                    message = f"Balance for AIRway appointment group #{payment.appointment_group.group_number} was received."
                else:
                    parent_order.status = (
                        Order.Status.PARTIALLY_CANCELLED
                        if any(row.booking.status == Booking.Status.CANCELLED for row in order_items)
                        else Order.Status.PAID
                    )
                    parent_order.save(update_fields=["status", "updated_at"])
                    from apps.bookings.models import RecurringWashPlan
                    RecurringWashPlan.objects.filter(
                        order=parent_order,
                        status=RecurringWashPlan.Status.AWAITING_PAYMENT,
                    ).update(
                        status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
                        updated_at=timezone.now(),
                    )
                    recurring_plan = RecurringWashPlan.objects.filter(
                        order=parent_order,
                        status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
                    ).first()
                    if recurring_plan:
                        from apps.bookings.recurring import (
                            generate_recurring_wash_visit_ledger,
                            create_pending_recurring_visit_bookings,
                        )
                        generate_recurring_wash_visit_ledger(recurring_plan)
                        create_pending_recurring_visit_bookings(recurring_plan)
                    message = f"Final balance for AIRway order #{parent_order.id} was received. Thank you."
            else:
                # Preserve the old full-payment transition for orders created
                # before staged checkout was introduced.
                for order_item in order_items:
                    booking = order_item.booking
                    if booking.status in (Booking.Status.ASSIGNED, Booking.Status.PENDING):
                        old_status = booking.status
                        booking.status = Booking.Status.CONFIRMED
                        booking.save(update_fields=["status", "updated_at"])
                        BookingStatusHistory.objects.create(
                            booking=booking,
                            from_status=old_status,
                            to_status=Booking.Status.CONFIRMED,
                            changed_by=payment.customer,
                            note=f"Legacy parent order #{parent_order.id} payment confirmed via {source}.",
                        )
                        if old_status == Booking.Status.PENDING:
                            from apps.bookings.dispatcher import DispatcherService
                            DispatcherService.dispatch_offers(booking)
                parent_order.status = Order.Status.PAID
                parent_order.save(update_fields=["status", "updated_at"])
                message = f"Payment for AIRway order #{parent_order.id} was successful."

            settled_items = (
                [
                    row for row in order_items
                    if row.booking.appointment_group_id == payment.appointment_group_id
                ]
                if payment.appointment_group_id else order_items
            )
            settled_booking_ids = [row.booking_id for row in settled_items]
            if payment.stage in (Payment.Stage.BALANCE, Payment.Stage.LEGACY):
                from apps.workers.earnings import sync_worker_earning
                for booking_id in settled_booking_ids:
                    sync_worker_earning(booking_id, payment.pk)
                from apps.bookings.market_operations import retry_rewards_after_capture
                retry_rewards_after_capture(settled_booking_ids)

                # A worker-collected COD balance must be snapshotted against the
                # fixed earning records before it can be reconciled or paid again.
                # Keep these earnings held until the allocation is available to
                # Finance; never treat the COD cash as money already in AIRway's bank.
                if payment.stage == Payment.Stage.BALANCE and payment.method == Payment.Method.COD:
                    from apps.finance.services import (
                        record_cod_cash_allocation,
                        settle_cod_cash_allocation,
                    )
                    from apps.workers.models import WorkerEarning

                    cod_earnings = list(
                        WorkerEarning.objects.select_related("worker")
                        .filter(
                            payment=payment,
                            booking_id__in=settled_booking_ids,
                        )
                        .order_by("pk")
                    )
                    worker_ids = {row.worker_id for row in cod_earnings}
                    if (
                        cod_earnings
                        and len(worker_ids) == 1
                        and all(row.net_amount is not None and row.net_amount > 0 for row in cod_earnings)
                    ):
                        collecting_worker = cod_earnings[0].worker
                        allocation = record_cod_cash_allocation(
                            payment=payment,
                            worker=collecting_worker,
                            earnings=cod_earnings,
                        )
                        settle_cod_cash_allocation(allocation=allocation)
                    else:
                        logger.error(
                            "COD payment %s was captured but could not be allocated to complete, "
                            "positive worker earning snapshots; Finance reconciliation is required.",
                            payment.pk,
                        )
            Notification.objects.create(
                user=payment.customer,
                type=Notification.Type.PAYMENT_SUCCESS,
                title="Payment Successful",
                body=message,
                channel=Notification.Channel.IN_APP,
                data={
                    "order_id": parent_order.id,
                    "appointment_group_id": payment.appointment_group_id,
                    "payment_id": payment.id,
                    "payment_stage": payment.stage,
                    "booking_ids": settled_booking_ids,
                },
            )
            logger.info("Order payment stage %s verified for order %s", payment.stage, parent_order.id)
            return Response({
                "detail": message,
                "status": payment.status,
                "payment_id": payment.id,
                "payment_stage": payment.stage,
                "airway_order_id": parent_order.id,
                "booking_ids": settled_booking_ids,
                "appointment_group_id": payment.appointment_group_id,
                "razorpay_payment_id": razorpay_payment_id,
                "paid_at": payment.paid_at.isoformat() if payment.paid_at else None,
            }, status=status.HTTP_200_OK)

        booking = payment.booking
        notification_created = False

        # Handle booking status transition based on current state
        if booking.status == Booking.Status.ASSIGNED:
            # Normal flow: worker accepted, payment confirmed
            old_status = booking.status
            booking.status = Booking.Status.CONFIRMED
            booking.save(update_fields=["status"])
            BookingStatusHistory.objects.create(
                booking=booking,
                from_status=old_status,
                to_status=Booking.Status.CONFIRMED,
                changed_by=payment.customer,
                note="Payment confirmed via Razorpay webhook",
            )
            logger.info(
                f"Booking {payment.booking_id} status updated from {old_status} to CONFIRMED"
            )

        elif booking.status == Booking.Status.PENDING:
            # Q12 Late webhook scenario: timeout already released worker
            # Payment was captured after timeout released the assignment
            old_status = booking.status
            booking.status = Booking.Status.CONFIRMED
            booking.save(update_fields=["status"])
            BookingStatusHistory.objects.create(
                booking=booking,
                from_status=old_status,
                to_status=Booking.Status.CONFIRMED,
                changed_by=payment.customer,
                note="Late payment webhook - booking confirmed after timeout release",
            )

            # Trigger fresh dispatch for this booking (slot may be taken, will find next)
            from apps.bookings.dispatcher import DispatcherService

            offers = DispatcherService.dispatch_offers(booking)
            if offers:
                logger.info(
                    f"Q12: Re-dispatched booking {booking.id} after late webhook: {len(offers)} offers created"
                )

            # Notify customer about late payment
            Notification.objects.create(
                user=booking.customer,
                type=Notification.Type.PAYMENT_SUCCESS,
                title="Payment Confirmed",
                body="Your payment was received after timeout. A new worker is being assigned.",
                channel=Notification.Channel.IN_APP,
                data={
                    "booking_id": booking.id,
                    "payment_id": payment.id,
                    "late_webhook": True,
                    "re_dispatch": len(offers) > 0,
                },
            )
            notification_created = True

            logger.info(
                f"Booking {payment.booking_id} Q12 late webhook handled: "
                f"payment PAID, dispatch triggered, {len(offers)} offers"
            )

        else:
            # Booking in unexpected state (e.g., COMPLETED, CANCELLED)
            logger.warning(
                f"Payment {payment.id} PAID but booking {payment.booking_id} in state {booking.status}"
            )

        # Create payment success notification for normal flow (skip if already created for Q12)
        if booking.status == Booking.Status.CONFIRMED and not notification_created:
            Notification.objects.create(
                user=payment.customer,
                type=Notification.Type.PAYMENT_SUCCESS,
                title="Payment Successful",
                body=f"Your booking #{payment.booking_id} is now confirmed!",
                channel=Notification.Channel.IN_APP,
                data={"booking_id": payment.booking_id, "payment_id": payment.id},
            )

    logger.info(
        f"Payment {payment.id} verified for booking {payment.booking_id}: "
        f"PAID at {payment.paid_at}"
    )

    return Response(
        {
            "detail": "Payment verified successfully.",
            "status": payment.status,
            "payment_id": payment.id,
            "razorpay_payment_id": razorpay_payment_id,
            "paid_at": payment.paid_at.isoformat() if payment.paid_at else None,
        },
        status=status.HTTP_200_OK,
    )


class VerifyPaymentView(APIView):
    """
    Verify Razorpay checkout payment signatures and handle webhooks.
    Supports both customer-initiated verification and server-to-server webhooks.
    """
    permission_classes = [permissions.IsAuthenticated]

    def post(self, request):
        razorpay_order_id = request.data.get("razorpay_order_id")
        razorpay_payment_id = request.data.get("razorpay_payment_id")
        razorpay_signature = request.data.get("razorpay_signature")

        if not all(
            isinstance(value, str) and value.isascii() and 0 < len(value) <= limit
            for value, limit in ((razorpay_order_id, 100), (razorpay_payment_id, 100), (razorpay_signature, 255))
        ):
            return Response(
                {"detail": "Missing required payment verification fields."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        payment = get_object_or_404(
            Payment,
            razorpay_order_id=razorpay_order_id,
            customer=request.user,
        )

        # Verify HMAC signature for checkout response
        message = f"{razorpay_order_id}|{razorpay_payment_id}"
        expected_signature = hmac.new(
            settings.RAZORPAY_KEY_SECRET.encode(),
            message.encode(),
            hashlib.sha256,
        ).hexdigest()

        if not hmac.compare_digest(expected_signature, razorpay_signature):
            # A bad checkout callback is not proof that the Razorpay order
            # itself failed. Keep parent-order reservations available for retry.
            if not payment.order_id:
                payment.status = Payment.Status.FAILED
                payment.failed_at = timezone.now()
                payment.save(update_fields=["status", "failed_at", "updated_at"])
                payment.raw_response = {
                    **(payment.raw_response or {}),
                    "error": "Signature verification failed",
                }
                payment.save(update_fields=["raw_response", "updated_at"])
            logger.warning("Payment verification failed for local payment %s", payment.pk)
            return Response(
                {"detail": "Payment signature verification failed."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # A valid checkout HMAC proves the callback payload was signed, but
        # fetching the payment also verifies the captured amount and gateway
        # order against the current attempt (important after retries/adjustments).
        if payment.amount > 0:
            try:
                import razorpay
                gateway = razorpay.Client(
                    auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                )
                gateway_payment = gateway.payment.fetch(razorpay_payment_id, timeout=8)
                # A reference mismatch cannot authorize a capture or an automatic
                # reversal. Leave the local attempt intact for reconciliation.
                if (not isinstance(gateway_payment, dict)
                        or gateway_payment.get("id") != razorpay_payment_id
                        or type(gateway_payment.get("amount")) is not int
                        or gateway_payment["amount"] <= 0
                        or gateway_payment.get("captured", True) is not True
                        or gateway_payment.get("amount_refunded", 0) != 0
                        or gateway_payment.get("refund_status")
                        or (payment.razorpay_payment_id and payment.razorpay_payment_id != razorpay_payment_id)):
                    from .recovery import flag_gateway_conflict
                    flag_gateway_conflict(payment)
                    logger.warning("Conflicting gateway record for local payment %s", payment.pk)
                    return Response({"detail": "Payment needs review. Check the order before paying again."},
                                    status=status.HTTP_409_CONFLICT)
                gateway_order_matches = gateway_payment.get("order_id") == razorpay_order_id
                gateway_amount_matches = int(gateway_payment.get("amount", -1)) == int(payment.amount * 100)
                expected_currency = payment.order.currency if payment.order_id else "INR"
                gateway_currency_matches = gateway_payment.get("currency") == expected_currency
                gateway_is_captured = gateway_payment.get("status") == "captured"
                if not (gateway_order_matches and gateway_amount_matches and gateway_currency_matches and gateway_is_captured):
                    logger.warning(
                        "Gateway details do not match local payment %s", payment.pk,
                    )
                    if payment.status in (Payment.Status.PAID, Payment.Status.REFUNDED):
                        return Response({"detail": "Payment already settled. Review payment history."}, status=409)
                    if gateway_order_matches and gateway_is_captured and (
                        not gateway_amount_matches or not gateway_currency_matches
                    ):
                        actual_amount = int(gateway_payment.get("amount", 0))
                        already_refunded = int(gateway_payment.get("amount_refunded", 0))
                        remaining = max(actual_amount - already_refunded, 0)
                        if remaining > 0:
                            refund = gateway.payment.refund(
                                razorpay_payment_id,
                                {
                                    "amount": remaining,
                                    "notes": {
                                        "airway_payment_id": str(payment.pk),
                                        "reason": "Captured amount did not match current payment attempt",
                                    },
                                },
                            )
                        else:
                            refund = {"status": "already_refunded"}
                        payment.razorpay_payment_id = razorpay_payment_id
                        payment.status = Payment.Status.REFUNDED
                        payment.failed_at = timezone.now()
                        payment.raw_response = {
                            **(payment.raw_response or {}),
                            "automatic_refund": refund,
                            "gateway_amount": actual_amount,
                            "expected_amount": int(payment.amount * 100),
                            "reason": "Razorpay capture did not match payment attempt.",
                        }
                        payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
                        Notification.objects.create(
                            user=payment.customer,
                            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                            title="Payment reversed",
                            body="A payment amount did not match the current order total and was automatically reversed. Please review your order and try again.",
                            channel=Notification.Channel.IN_APP,
                            data={"payment_id": payment.pk, "order_id": payment.order_id},
                        )
                        return Response(
                            {"detail": "Mismatched captured payment was reversed.", "status": payment.status},
                            status=status.HTTP_200_OK,
                        )
                    return Response(
                        {"detail": "Gateway payment details do not match this payment attempt."},
                        status=status.HTTP_400_BAD_REQUEST,
                    )
            except Exception:
                logger.warning("Could not confirm gateway details for payment %s", payment.pk)
                return Response(
                    {"detail": "Could not confirm payment with Razorpay. Please retry shortly."},
                    status=status.HTTP_502_BAD_GATEWAY,
                )

        return _process_verified_payment(
            payment=payment,
            razorpay_payment_id=razorpay_payment_id,
            razorpay_order_id=razorpay_order_id,
            customer=request.user,
            source="checkout",
            gateway_fee_paise=gateway_payment.get("fee") if payment.amount > 0 else None,
            gateway_tax_paise=gateway_payment.get("tax") if payment.amount > 0 else None,
        )


def _sanitize_webhook_payload(value):
    """Retain reconciliation fields while excluding payment credentials and contact data."""
    sensitive_fragments = (
        "card", "token", "vpa", "upi", "contact", "email", "phone",
        "accountnumber", "bankaccount", "cvv", "otp", "secret", "signature",
    )
    if isinstance(value, dict):
        sanitized = {}
        for key, item in value.items():
            normalized_key = str(key).lower().replace("_", "").replace("-", "")
            if any(fragment in normalized_key for fragment in sensitive_fragments):
                continue
            sanitized[str(key)] = _sanitize_webhook_payload(item)
        return sanitized
    if isinstance(value, list):
        return [_sanitize_webhook_payload(item) for item in value]
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    return str(value)


@transaction.atomic
def _record_unsuccessful_attempt(order_id, payment_id, payload):
    """One failed gateway attempt need not end a retriable parent payment."""
    if not order_id and not payment_id:
        return
    query = Payment.objects.select_for_update()
    payment = (query.filter(razorpay_order_id=order_id) if order_id else
               query.filter(razorpay_payment_id=payment_id)).first()
    if not payment or payment.status in (Payment.Status.PAID, Payment.Status.REFUNDED):
        return
    raw = dict(payment.raw_response or {})
    raw["last_gateway_attempt_event"] = _sanitize_webhook_payload(payload)
    fields = ["raw_response", "updated_at"]
    if payment.order_id:
        attempts = raw.setdefault("previous_attempts_v1", [])
        if payment_id and not any(a.get("transaction_id") == payment_id for a in attempts):
            attempts.append({
                "status": "cancelled" if payload.get("event") == "payment.canceled" else "failed",
                "amount": str(payment.amount + payment.wallet_amount),
                "wallet_amount": str(payment.wallet_amount),
                "online_amount": str(payment.amount),
                "transaction_id": payment_id,
                "ended_at": timezone.now().isoformat(),
            })
    else:
        payment.status = Payment.Status.FAILED
        payment.failed_at = timezone.now()
        fields.extend(["status", "failed_at"])
    payment.raw_response = raw
    payment.save(update_fields=fields)


@transaction.atomic
def _update_automatic_reversal(entity, event_type):
    """Match the original capture even when a later retry reused the stage row."""
    notes = entity.get("notes") or {}
    pk = notes.get("airway_payment_id") if isinstance(notes, dict) else None
    if not str(pk).isdecimal() or not entity.get("payment_id") or not entity.get("id"):
        return
    payment = Payment.objects.select_for_update().filter(pk=pk).first()
    if not payment:
        return
    raw = dict(payment.raw_response or {})
    target = raw.get("automatic_refund") or {}
    field = "status"
    from .customer_money import reversal_amount
    expected = reversal_amount(payment)
    if (payment.status != Payment.Status.REFUNDED or target.get("id") != entity["id"]
            or payment.razorpay_payment_id != entity["payment_id"]):
        target = next((a for a in raw.get("previous_attempts_v1", [])
                       if a.get("status") == Payment.Status.REFUNDED
                       and a.get("reversal_reference") == entity["id"]
                       and a.get("transaction_id") == entity["payment_id"]), None)
        if not target:
            return
        field = "reversal_status"
        expected = Decimal(target["online_amount"])
    if target.get(field) in ("processed", "already_refunded"):
        return
    if str(entity.get("amount")) != str(int(expected * 100)):
        return
    target[field] = "processed" if event_type == "refund.processed" else "failed"
    payment.raw_response = raw
    payment.save(update_fields=["raw_response"])


class PaymentWebhookView(APIView):
    """
    Razorpay webhook endpoint for server-to-server payment notifications.
    This endpoint is called by Razorpay when payment events occur.

    SECURITY: Webhook endpoint does not require authentication as it's
    called by Razorpay servers. Signature verification is mandatory.
    """
    permission_classes = [permissions.AllowAny]
    authentication_classes = []

    def post(self, request):
        signature = request.META.get("HTTP_X_RAZORPAY_SIGNATURE")
        raw_body = request.body
        webhook_secret = getattr(settings, "RAZORPAY_WEBHOOK_SECRET", None)
        if not signature or not raw_body:
            return Response({"detail": "Missing webhook signature or body."}, status=status.HTTP_400_BAD_REQUEST)
        if not webhook_secret:
            logger.error("RAZORPAY_WEBHOOK_SECRET not configured")
            return Response({"detail": "Webhook configuration error."}, status=status.HTTP_500_INTERNAL_SERVER_ERROR)

        expected_signature = hmac.new(
            webhook_secret.encode(), raw_body, hashlib.sha256
        ).hexdigest()
        if not hmac.compare_digest(expected_signature, signature):
            logger.warning("Razorpay webhook signature verification failed.")
            return Response({"detail": "Invalid Razorpay signature."}, status=status.HTTP_400_BAD_REQUEST)
        try:
            payload = json.loads(raw_body.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return Response({"detail": "Invalid webhook JSON."}, status=status.HTTP_400_BAD_REQUEST)
        if not isinstance(payload, dict):
            return Response({"detail": "Webhook payload must be a JSON object."}, status=status.HTTP_400_BAD_REQUEST)

        event_type = str(payload.get("event") or "unknown")[:64]
        event_payload = payload.get("payload")
        if not isinstance(event_payload, dict):
            event_payload = {}
        payment_container = event_payload.get("payment")
        if not isinstance(payment_container, dict):
            payment_container = {}
        refund_container = event_payload.get("refund")
        if not isinstance(refund_container, dict):
            refund_container = {}
        payment_entity = payment_container.get("entity")
        if not isinstance(payment_entity, dict):
            payment_entity = {}
        refund_entity = refund_container.get("entity")
        if not isinstance(refund_entity, dict):
            refund_entity = {}
        supplied_event_id = request.META.get("HTTP_X_RAZORPAY_EVENT_ID", "").strip()
        event_id = (
            supplied_event_id if supplied_event_id and len(supplied_event_id) <= 128
            else hashlib.sha256(raw_body).hexdigest()
        )
        now = timezone.now()
        sanitized_payload = _sanitize_webhook_payload(payload)

        with transaction.atomic():
            event, created = PaymentWebhookEvent.objects.get_or_create(
                event_id=event_id,
                defaults={
                    "event_type": event_type,
                    "gateway_payment_id": str(payment_entity.get("id") or refund_entity.get("payment_id") or "")[:100],
                    "gateway_order_id": str(payment_entity.get("order_id") or refund_entity.get("order_id") or "")[:100],
                    "gateway_refund_id": str(refund_entity.get("id") or "")[:100],
                    "payload": sanitized_payload,
                    "signature_verified": True,
                },
            )
            event = PaymentWebhookEvent.objects.select_for_update().get(pk=event.pk)
            if not created and (
                event.event_type != event_type or event.payload != sanitized_payload
            ):
                event.status = PaymentWebhookEvent.Status.FAILED
                event.last_error = "A Razorpay event ID was reused with a different signed payload."
                event.save(update_fields=["status", "last_error", "updated_at"])
                return Response(
                    {"detail": "Webhook event ID conflicts with a previously recorded payload."},
                    status=status.HTTP_409_CONFLICT,
                )
            if event.status in (PaymentWebhookEvent.Status.PROCESSED, PaymentWebhookEvent.Status.IGNORED):
                return Response({"status": "ok", "duplicate": True})
            if (
                event.status == PaymentWebhookEvent.Status.PROCESSING
                and event.last_attempt_at is not None
                and event.last_attempt_at > now - timedelta(minutes=10)
            ):
                return Response(
                    {"detail": "This webhook event is already being processed; retry shortly."},
                    status=status.HTTP_503_SERVICE_UNAVAILABLE,
                )

            event.status = PaymentWebhookEvent.Status.PROCESSING
            event.signature_verified = True
            event.attempt_count += 1
            event.last_attempt_at = now
            event.last_error = ""
            event.save(update_fields=[
                "status", "signature_verified", "attempt_count",
                "last_attempt_at", "last_error", "updated_at",
            ])

        try:
            response = self._process_webhook(request)
        except Exception as exc:
            with transaction.atomic():
                locked_event = PaymentWebhookEvent.objects.select_for_update().get(pk=event.pk)
                locked_event.status = PaymentWebhookEvent.Status.FAILED
                locked_event.last_error = f"Unexpected webhook processing error ({type(exc).__name__})."
                locked_event.save(update_fields=["status", "last_error", "updated_at"])
            raise

        with transaction.atomic():
            locked_event = PaymentWebhookEvent.objects.select_for_update().get(pk=event.pk)
            if response.status_code >= 400:
                locked_event.status = PaymentWebhookEvent.Status.FAILED
                locked_event.last_error = str(getattr(response, "data", "Webhook processing failed."))[:2000]
            else:
                recognized_events = {
                    "payment.captured", "payment.failed", "payment.canceled",
                    "refund.processed", "refund.failed",
                }
                locked_event.status = (
                    PaymentWebhookEvent.Status.PROCESSED
                    if event_type in recognized_events
                    else PaymentWebhookEvent.Status.IGNORED
                )
                locked_event.processed_at = timezone.now()
                locked_event.last_error = ""
            locked_event.save(update_fields=[
                "status", "processed_at", "last_error", "updated_at",
            ])
        return response

    def _process_webhook(self, request):
        # Get the webhook signature from headers
        signature = request.META.get('HTTP_X_RAZORPAY_SIGNATURE')
        if not signature:
            logger.warning("Webhook called without signature header")
            return Response(
                {"detail": "Missing Razorpay signature"},
                status=status.HTTP_400_BAD_REQUEST
            )

        # Get raw request body for signature verification
        # Important: must use raw body, not parsed JSON
        raw_body = request.body
        if not raw_body:
            logger.warning("Webhook called with empty body")
            return Response(
                {"detail": "Empty webhook body"},
                status=status.HTTP_400_BAD_REQUEST
            )

        # Verify webhook signature using webhook secret
        webhook_secret = getattr(settings, 'RAZORPAY_WEBHOOK_SECRET', None)
        if not webhook_secret:
            logger.error("RAZORPAY_WEBHOOK_SECRET not configured")
            return Response(
                {"detail": "Webhook configuration error"},
                status=status.HTTP_500_INTERNAL_SERVER_ERROR
            )

        expected_signature = hmac.new(
            webhook_secret.encode(),
            raw_body,
            hashlib.sha256,
        ).hexdigest()

        if not hmac.compare_digest(expected_signature, signature):
            logger.warning("Webhook signature verification failed.")
            return Response(
                {"detail": "Invalid webhook signature"},
                status=status.HTTP_400_BAD_REQUEST
            )

        # Parse the webhook payload
        try:
            payload = json.loads(raw_body.decode('utf-8'))
        except json.JSONDecodeError as e:
            logger.error(f"Webhook JSON parse error: {e}")
            return Response(
                {"detail": "Invalid JSON in webhook payload"},
                status=status.HTTP_400_BAD_REQUEST
            )

        # Extract event details
        event_type = payload.get('event')
        event_data = payload.get("payload")
        if not isinstance(event_data, dict):
            return Response({"detail": "Invalid event data."}, status=status.HTTP_400_BAD_REQUEST)
        container = event_data.get("payment")
        entity = container.get("entity") if isinstance(container, dict) else None
        payment_entity = entity if isinstance(entity, dict) else {}
        payment_id = payment_entity.get("id")
        order_id = payment_entity.get("order_id")

        if event_type == "payment.captured":
            # The event name alone cannot establish the payment identity or funding.
            # Reject incomplete evidence before any capture, refund or wallet change.
            currency = payment_entity.get("currency")
            if (not all(isinstance(ref, str) and 0 < len(ref) <= 100 and ref.strip() == ref
                        for ref in (payment_id, order_id))
                    or type(payment_entity.get("amount")) is not int or payment_entity["amount"] <= 0
                    or not isinstance(currency, str) or len(currency) != 3 or not currency.isascii()
                    or not currency.isalpha() or payment_entity.get("status") != "captured"
                    or payment_entity.get("captured", True) is not True
                    or payment_entity.get("amount_refunded", 0) != 0 or payment_entity.get("refund_status")):
                logger.warning("Incomplete or conflicting capture event.")
                return Response({"detail": "Unconfirmed gateway capture."}, status=status.HTTP_400_BAD_REQUEST)
            payment = None
            try:
                payment = Payment.objects.get(razorpay_order_id=order_id)
            except Payment.DoesNotExist:
                # Wallet top-ups use their own ledger rather than a Booking
                # Payment row. Only captured events may settle wallet funds.
                if event_type == "payment.captured" and order_id:
                    from apps.wallet.models import WalletTransaction
                    from apps.wallet.views import complete_top_up_transaction

                    wallet_top_up = WalletTransaction.objects.filter(
                        reference_id=order_id,
                        type=WalletTransaction.Type.CREDIT,
                        status=WalletTransaction.Status.PENDING,
                    ).first()
                    if wallet_top_up is not None:
                        payment_entity = payload.get("payload", {}).get("payment", {}).get("entity", {})
                        razorpay_amount = payment_entity.get("amount")
                        razorpay_currency = payment_entity.get("currency", "").upper()
                        expected_amount_paise = int(wallet_top_up.amount * 100)

                        if (not payment_id or payment_entity.get("status") != "captured"
                                or payment_entity.get("amount_refunded", 0) != 0):
                            return Response({"detail": "Unconfirmed wallet capture."}, status=status.HTTP_400_BAD_REQUEST)
                        if razorpay_amount != expected_amount_paise:
                            logger.warning(
                                "Wallet top-up webhook amount mismatch for transaction %s",
                                wallet_top_up.id,
                            )
                            return Response({"detail": "Amount mismatch"}, status=status.HTTP_400_BAD_REQUEST)
                        if razorpay_currency != "INR":
                            logger.warning(
                                "Wallet top-up webhook currency mismatch for transaction %s",
                                wallet_top_up.id,
                            )
                            return Response({"detail": "Currency mismatch"}, status=status.HTTP_400_BAD_REQUEST)

                        completed = complete_top_up_transaction(
                            wallet_top_up.id,
                            razorpay_payment_id=payment_id,
                            razorpay_order_id=order_id,
                        )
                        if completed is not None:
                            Notification.objects.create(
                                user=completed.wallet.user,
                                type=Notification.Type.PAYMENT_SUCCESS,
                                title="Wallet Top-up Successful",
                                body=f"₹{completed.amount} has been added to your AIRway wallet.",
                                channel=Notification.Channel.IN_APP,
                                data={
                                    "wallet_transaction_id": completed.id,
                                    "razorpay_payment_id": payment_id,
                                },
                            )
                        return Response({"status": "ok"})

                logger.warning("No matching local payment for the signed event.")
                return Response({"status": "ok"})  # Idempotent: don't fail on unknown payment

            if payment.razorpay_payment_id and payment.razorpay_payment_id != payment_id:
                logger.warning("Conflicting capture reference for payment %s", payment.pk)
                return Response({"detail": "Conflicting payment reference. Review the event."}, status=409)

            # Only an identical replay can supplement a missing fee snapshot.
            expected_currency = payment.order.currency if payment.order_id else "INR"
            if payment.status == Payment.Status.PAID:
                if (payment_entity["amount"] != int(payment.amount * 100)
                        or currency.upper() != expected_currency):
                    return Response({"detail": "Conflicting replay. Review the event."}, status=409)
                if _record_gateway_fee_snapshot(
                    payment, payment_entity.get("fee"), payment_entity.get("tax")
                ):
                    payment.save(update_fields=[
                        "gateway_fee_amount", "gateway_fee_tax_amount",
                        "gateway_fee_recorded_at", "updated_at",
                    ])
                from apps.finance.services import record_payment_capture
                record_payment_capture(payment, source="webhook_replay")
                logger.info(f"Webhook: payment {payment.id} already processed (PAID)")
                return Response({"status": "ok"})

            # Extract payment entity for amount/currency validation
            razorpay_amount = payment_entity.get('amount')  # in paise
            razorpay_currency = payment_entity.get('currency', '').upper()

            # Validate amount/currency. A captured mismatch is refunded rather
            # than ignored, so stale attempts cannot leave an untracked charge.
            expected_amount_paise = int(payment.amount * 100)
            expected_currency = payment.order.currency if payment.order_id else "INR"
            amount_matches = razorpay_amount == expected_amount_paise
            currency_matches = razorpay_currency == expected_currency
            if not amount_matches or not currency_matches:
                logger.warning(
                    "Webhook mismatch for payment %s: expected %s %s, received %s %s",
                    payment.id, expected_amount_paise, expected_currency,
                    razorpay_amount, razorpay_currency,
                )
                if (
                    payment_entity.get("status") == "captured"
                    and order_id == payment.razorpay_order_id
                    and razorpay_amount
                ):
                    try:
                        import razorpay
                        gateway = razorpay.Client(
                            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET)
                        )
                        gateway_payment = gateway.payment.fetch(payment_id)
                        remaining = int(gateway_payment.get("amount", razorpay_amount)) - int(
                            gateway_payment.get("amount_refunded", 0)
                        )
                        refund = gateway.payment.refund(
                            payment_id,
                            {
                                "amount": remaining,
                                "notes": {
                                    "airway_payment_id": str(payment.id),
                                    "reason": "Webhook capture did not match the current payment attempt",
                                },
                            },
                        ) if remaining > 0 else {"status": "already_refunded"}
                        if payment.wallet_amount > 0:
                            from apps.wallet.services import release_wallet_reservation
                            release_wallet_reservation(
                                payment,
                                reason="Stale payment attempt reversed after webhook validation.",
                            )
                        payment.razorpay_payment_id = payment_id
                        payment.status = Payment.Status.REFUNDED
                        payment.failed_at = timezone.now()
                        payment.raw_response = {
                            **(payment.raw_response or {}),
                            "automatic_refund": refund,
                            "gateway_amount": razorpay_amount,
                            "expected_amount": expected_amount_paise,
                            "reason": "Webhook capture did not match payment attempt.",
                        }
                        payment.save(update_fields=["razorpay_payment_id", "status", "failed_at", "raw_response", "updated_at"])
                        Notification.objects.create(
                            user=payment.customer,
                            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                            title="Payment reversed",
                            body="A captured payment did not match the current order amount and was automatically reversed. Please review your order.",
                            channel=Notification.Channel.IN_APP,
                            data={"payment_id": payment.id, "order_id": payment.order_id},
                        )
                        return Response({"status": "ok", "detail": "Mismatched capture reversed."})
                    except Exception:
                        logger.exception("Failed to refund mismatched webhook capture for payment %s", payment.id)
                        return Response(
                            {"detail": "Captured payment mismatch requires reconciliation."},
                            status=status.HTTP_502_BAD_GATEWAY,
                        )
                return Response(
                    {"detail": "Amount or currency mismatch"},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            # Process the payment - verify and mark as PAID
            return _process_verified_payment(
                payment=payment,
                razorpay_payment_id=payment_id,
                razorpay_order_id=payment.razorpay_order_id,
                customer=payment.customer,
                source="webhook",
                gateway_fee_paise=payment_entity.get("fee"),
                gateway_tax_paise=payment_entity.get("tax"),
            )

        elif event_type in ("refund.processed", "refund.failed"):
            refund_entity = payload.get("payload", {}).get("refund", {}).get("entity", {})
            gateway_refund_id = refund_entity.get("id")
            refund_notes = refund_entity.get("notes") or {}
            refund_pk = refund_notes.get("airway_refund_id") if isinstance(refund_notes, dict) else None
            if gateway_refund_id or refund_pk:
                from .refunds import reconcile_gateway_refund

                refund = reconcile_gateway_refund(
                    gateway_refund_id,
                    event_type,
                    refund_entity.get("status", ""),
                    refund_entity.get("amount"),
                    refund_pk=refund_pk,
                )
                if refund is None and not refund_pk:
                    _update_automatic_reversal(refund_entity, event_type)
                elif refund is not None:
                    with transaction.atomic():
                        payment = Payment.objects.select_for_update().get(pk=refund.payment_id)
                        payment.raw_response = {
                            **(payment.raw_response or {}),
                            "last_gateway_refund_event": {
                                "event": event_type, "refund_id": gateway_refund_id,
                                "status": refund_entity.get("status"), "amount": refund_entity.get("amount"),
                                "updated_at": timezone.now().isoformat(),
                            },
                        }
                        payment.save(update_fields=["raw_response", "updated_at"])
            return Response({"status": "ok"})

        elif event_type in ("payment.failed", "payment.canceled"):
            _record_unsuccessful_attempt(order_id, payment_id, payload)
            return Response({"status": "ok"})

        # Return OK for unrecognized events (idempotency)
        logger.info("Unhandled webhook event recorded.")
        return Response({"status": "ok"})