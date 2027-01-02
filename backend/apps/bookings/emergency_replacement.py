"""Operations-reviewed replacement: never cancel a paid visit or transfer settled earnings."""
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from apps.notifications.models import Notification
from apps.workers.models import WorkerEarning, WorkerProfile
from .models import (
    AppointmentGroup, Booking, BookingAssignment, BookingStatusHistory, EmergencyReplacement as Replacement,
    Order, OrderItem, WorkerOffer, BookingFollowUp,
)


def excluded_workers(bookings):
    ids = [row.pk for row in bookings]
    groups = {row.appointment_group_id for row in bookings if row.appointment_group_id}
    return set(Replacement.objects.filter(
        Q(booking_id__in=ids) | Q(appointment_group_id__in=groups),
        state=Replacement.State.REOPENED,
    ).values_list("former_worker_id", flat=True))


def _scope(booking_id):
    parent_id = OrderItem.objects.filter(booking_id=booking_id).values_list("order_id", flat=True).first()
    order = Order.objects.select_for_update().get(pk=parent_id) if parent_id else None
    group_id = Booking.objects.filter(pk=booking_id).values_list("appointment_group_id", flat=True).first()
    group = AppointmentGroup.objects.select_for_update().get(pk=group_id) if group_id else None
    qs = Booking.objects.select_for_update(of=("self",))
    rows = list((qs.filter(appointment_group=group).exclude(status=Booking.Status.CANCELLED)
                 if group else qs.filter(pk=booking_id)).order_by("pk"))
    assignments = list(BookingAssignment.objects.select_for_update(of=("self",)).filter(
        booking__in=rows).select_related("worker__user").order_by("booking_id"))
    return order, group, rows, assignments


def _staff_notice(record):
    from django.contrib.auth import get_user_model
    for pk in get_user_model().objects.filter(is_staff=True, is_active=True).values_list("pk", flat=True):
        Notification.objects.create(user_id=pk, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                                    title="Emergency replacement request",
                                    body=f"Review appointment #{record.booking_id} before any reassignment.",
                                    data={"booking_id": record.booking_id, "replacement_id": record.pk})


@transaction.atomic
def request_replacement(booking_id, user, reason, *, suspended_worker_id=None):
    order, group, rows, assignments = _scope(booking_id)
    target = next((row for row in rows if row.pk == booking_id), None)
    assignment = next((a for a in assignments if a.booking_id == booking_id), None)
    if not target or not assignment or target.status not in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS, Booking.Status.CONFIRMED):
        raise ValidationError("No active assigned visit is available for replacement.")
    if user is not None and user.pk not in (target.customer_id, assignment.worker.user_id):
        raise ValidationError("No active assigned visit is available for replacement.")
    if user is None and assignment.worker_id != suspended_worker_id:
        raise ValidationError("Assignment changed.")
    anchor = assignments[0]
    record, created = Replacement.objects.get_or_create(
        original_assignment_id=anchor.pk,
        defaults={"booking_id": anchor.booking_id, "appointment_group": group, "former_worker": anchor.worker,
                  "requested_by": user, "reason": reason},
    )
    if created:
        _staff_notice(record)
    return record


def _unsafe(rows, assignments, record):
    if not rows or any(b.status not in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED) or
                       b.scheduled_at <= timezone.now() or b.completed_at or b.quotes.exists() or
                       b.extra_work_requests.exists() or b.work_evidence.exists() or b.disputes.exists() or
                       hasattr(b, "rework_source") or hasattr(b, "completion_otp") for b in rows):
        return "Visit has started, expired, or has work/payment evidence; manual recovery required."
    if len(rows) != len(assignments) or any(a.worker_id != record.former_worker_id or
        a.arrived_at or a.arrival_requested_at or a.arrival_verified_at or a.started_at or
        a.start_otp_verified_at or a.completed_at for a in assignments):
        return "Arrival, work or assignment changed; manual recovery required."
    return ""


@transaction.atomic
def reopen(record_id, reviewer=None, *, suspension=False):
    from .dispatcher import DispatcherService
    from .follow_up import customer_notice
    from .visit_codes import retire_codes

    ref = Replacement.objects.get(pk=record_id)
    order, group, rows, assignments = _scope(ref.booking_id)
    record = Replacement.objects.select_for_update().get(pk=record_id)
    if record.state in (Replacement.State.REOPENED, Replacement.State.DECLINED):
        return record
    if reviewer is not None and (not reviewer.is_staff or not reviewer.has_perm("bookings.change_booking")):
        raise ValidationError("Operations permission required.")
    if reviewer is None and not suspension:
        raise ValidationError("Operations review is required.")
    if suspension and WorkerProfile.objects.filter(pk=record.former_worker_id, status=WorkerProfile.Status.APPROVED).exists():
        raise ValidationError("Professional is no longer suspended.")
    error = _unsafe(rows, assignments, record)
    if not any(a.pk == record.original_assignment_id for a in assignments):
        error = "Original assignment changed."
    if order and (order.status not in (Order.Status.AWAITING_ASSIGNMENT, Order.Status.AWAITING_PAYMENT, Order.Status.PARTIALLY_CANCELLED)
                  or not DispatcherService.has_verified_worker_payment(order=order)):
        error = "Order is not verified payable; review required."
    if not order and rows:
        visit = getattr(rows[0], "recurring_wash_visit", None)
        if visit:
            if visit.status != visit.Status.BOOKED or visit.plan.status not in (visit.plan.Status.ACTIVE, visit.plan.Status.PAID_PENDING_SETUP):
                error = "Prepaid visit is not active."
        elif not DispatcherService.has_verified_worker_payment(booking=rows[0]):
            error = "Booking payment is not verified."
    # Parent lock serializes order acceptance and cancellation; only the current
    # group's offers are retired. Old order-wide offers require manual recovery.
    if order and WorkerOffer.objects.filter(order=order, status__in=(WorkerOffer.Status.PENDING, WorkerOffer.Status.ACCEPTED)).exists():
        error = "An old order-wide offer is still active; review required."
    earnings = list(WorkerEarning.objects.select_for_update().filter(booking__in=rows).order_by("pk"))
    if any(e.status != WorkerEarning.Status.PENDING or e.worker_id != record.former_worker_id or e.payment_id or
           e.extra_work_id or e.withdrawal_request_id or e.settlement_batch_id or e.cancelled_assignment_id or
           e.adjustment_amount or e.partial_paid_amount or e.paid_at for e in earnings):
        error = "Existing financial records require finance review."
    from apps.finance.models import FinanceJournal
    if FinanceJournal.objects.filter(source_type__in=("worker_earning_payable", "worker_earning_payout"),
                                     source_id__in=[str(e.pk) for e in earnings]).exists():
        error = "Existing journal postings require finance review."
    record.reviewed_by = reviewer
    if error:
        record.state, record.review_note = Replacement.State.REVIEW, error
        record.save(update_fields=["state", "review_note", "reviewed_by", "updated_at"])
        if suspension:
            for booking in rows:
                assignment = next((a for a in assignments if a.booking_id == booking.pk), None)
                if assignment and assignment.worker_id == record.former_worker_id and booking.status in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS):
                    old = booking.status
                    booking.status = Booking.Status.DISPUTED
                    booking.save(update_fields=["status", "updated_at"])
                    BookingStatusHistory.objects.create(booking=booking, from_status=old, to_status=booking.status,
                                                        note="Suspended assigned professional; operations review required.")
            if rows:
                customer_notice(rows[0], order, "replacement_review", "Your appointment needs review",
                                "Your professional is unavailable. AIRway is reviewing the appointment; no new payment is required.")
        return record

    now = timezone.now()
    estimates = {e.booking_id: e for e in earnings}
    record.assignment_snapshot = [{
        "booking_id": a.booking_id, "assignment_id": a.pk,
        "accepted_at": a.accepted_at.isoformat() if a.accepted_at else None,
        "estimate_id": estimates[a.booking_id].pk if a.booking_id in estimates else None,
        "estimated_net": str(estimates[a.booking_id].net_amount) if a.booking_id in estimates else None,
    } for a in assignments]
    record.state, record.review_note = Replacement.State.REOPENED, "Unstarted visit reopened; no payment changed."
    record.save(update_fields=["state", "review_note", "reviewed_by", "assignment_snapshot", "updated_at"])
    WorkerOffer.objects.filter(
        Q(appointment_group=group) if group else Q(booking__in=rows, appointment_group__isnull=True, order__isnull=True),
        status__in=(WorkerOffer.Status.PENDING, WorkerOffer.Status.ACCEPTED, WorkerOffer.Status.DECLINED),
    ).update(status=WorkerOffer.Status.WITHDRAWN, responded_at=now, updated_at=now)
    retire_codes(rows, "service_start_otp")
    retire_codes(rows, "service_completion_otp")
    # Pending-only estimates have never posted a payable. Preserve their audit
    # snapshot and remove them so acceptance computes the new professional's own rate.
    WorkerEarning.objects.filter(pk__in=[e.pk for e in earnings]).delete()
    for assignment in assignments:
        Notification.objects.create(user=assignment.worker.user, type=Notification.Type.WORKER_OFFER_WITHDRAWN,
                                    title="Assignment released", body="AIRway has released this unstarted appointment.",
                                    data={"booking_id": assignment.booking_id, "assignment_id": assignment.pk})
        assignment.delete()
    for booking in rows:
        old = booking.status
        booking.status = Booking.Status.PENDING
        booking.save(update_fields=["status", "updated_at"])
        BookingStatusHistory.objects.create(booking=booking, from_status=old, to_status=booking.status,
                                            changed_by=reviewer, note="Emergency replacement approved; existing payment preserved.")
    if order and order.status == Order.Status.AWAITING_PAYMENT:
        order.status = Order.Status.AWAITING_ASSIGNMENT
        order.save(update_fields=["status", "updated_at"])
    customer_notice(rows[0], order, "replacement_matching", "Finding a replacement",
                    "AIRway is finding an eligible replacement for the same appointment. Your existing payment is unchanged.")
    transaction.on_commit(lambda: DispatcherService.dispatch_offers(rows[0]), robust=True)
    return record


class EmergencyReplacementView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, booking_id):
        reason = request.data.get("reason", "professional_unavailable")
        if reason not in ("professional_unavailable", "worker_emergency", "safety", "other"):
            return Response({"detail": "Choose a valid reason."}, status=400)
        # No client can approve its own request or cancel a booking.
        try:
            record = request_replacement(booking_id, request.user, reason)
        except (ValidationError, Booking.DoesNotExist):
            return Response({"detail": "No active assigned visit is available for replacement."}, status=409)
        return Response({"id": record.pk, "state": record.state,
                         "detail": "AIRway will review the replacement request. Your booking and payment are unchanged."}, status=202)
