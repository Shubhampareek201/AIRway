"""Customer-facing estimates and receipt acknowledgements, separate from settlement."""
from datetime import timedelta
from zoneinfo import ZoneInfo

from django.db import transaction
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from .models import PaymentRefund


def _weekday_after(start, count):
    # Estimates only. Local bank holidays and actual processing times vary.
    day = timezone.localdate(start, timezone=ZoneInfo("Asia/Kolkata"))
    while count:
        day += timedelta(days=1)
        if day.weekday() < 5:
            count -= 1
    return day.isoformat()


def online_tracking(refund):
    if refund.gateway_amount <= 0:
        return {}
    component = PaymentRefund.ComponentStatus
    state = refund.gateway_component_status
    completed = refund.status == PaymentRefund.Status.PROCESSED
    review = (refund.status == PaymentRefund.Status.FAILED
              or state in (component.FAILED, component.UNCERTAIN))
    processed = completed and state in (component.PROCESSED, component.NOT_APPLICABLE)
    received = refund.customer_received_at if processed else None
    result = {
        "online_step": ("review" if review else "credited" if received
                        else "bank_processing" if processed else "initiated"),
        "customer_received_at": received,
        "can_confirm_receipt": bool(processed and not received and refund.gateway_refund_id),
        "expected_credit_from": None,
        "expected_credit_by": None,
    }
    if review or received or not refund.gateway_refund_id:
        return result
    # Razorpay normal refunds: 3–5 working days for gateway processing, then
    # 5–7 for the bank. Do not count time spent awaiting internal approval.
    if processed:
        anchor, low, high = refund.gateway_processed_at or refund.processed_at, 5, 7
    elif state == component.SUBMITTED:
        anchor, low, high = refund.gateway_submitted_at, 8, 12
    else:
        return result
    if anchor:
        result.update(expected_credit_from=_weekday_after(anchor, low),
                      expected_credit_by=_weekday_after(anchor, high))
    return result


class ConfirmRefundReceipt(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, refund_id):
        if request.data.get("received") is not True:
            return Response({"detail": "Confirm receipt after checking your account."}, status=400)
        refund = PaymentRefund.objects.select_for_update(of=("self",)).filter(
            pk=refund_id, payment__customer=request.user, booking__customer=request.user,
        ).first()
        if not refund:
            return Response({"detail": "Refund not found."}, status=404)
        tracker = online_tracking(refund)
        if tracker.get("can_confirm_receipt"):
            # This is the customer's own note. Never move money, change the
            # gateway result or trigger reconciliation from this endpoint.
            refund.customer_received_at = timezone.now()
            refund.save(update_fields=["customer_received_at"])
        elif not tracker.get("customer_received_at"):
            return Response({"detail": "This online refund is not ready for confirmation."}, status=409)
        return Response(online_tracking(refund))
