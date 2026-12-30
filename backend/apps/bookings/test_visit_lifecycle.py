"""Regression coverage for the booking clock. No gateway, push service or real sleeps."""
from datetime import timedelta
from unittest.mock import patch

from django.test import SimpleTestCase, TestCase
from django.utils import timezone

from apps.notifications.models import Notification
from apps.payments.models import Payment, PaymentRefund
from apps.workers.models import WorkerProfile
from .cancellation import booking_terms
from .dispatcher import DispatcherService
from .models import (
    AppointmentGroup, Booking, BookingAssignment, BookingFollowUp as Case, DispatchConfiguration,
    Order, OrderItem, WorkerOffer,
)
from .offer_alerts import availability_notice_at
from .tasks import expire_pending_offers
from .tests import BookingAPITestMixin
from .visit_lifecycle import process_booking_requests


class AvailabilityTimingTests(SimpleTestCase):
    def test_advance_and_short_notice_windows(self):
        start = timezone.now()
        for hours, minutes in [(96, 1530), (36, 720), (24, 120), (6, 120), (1, 30)]:
            with self.subTest(hours=hours):
                self.assertEqual(availability_notice_at(start, start + timedelta(hours=hours)),
                                 start + timedelta(minutes=minutes))


class VisitLifecycleTests(BookingAPITestMixin, TestCase):
    def setUp(self):
        self.customer = self._create_user()
        self.worker = WorkerProfile.objects.create(
            user=self._create_user("+919876543230"), status=WorkerProfile.Status.APPROVED, is_online=False,
        )
        self.address = self._create_address(self.customer)
        self.service = self._create_service(self._create_category())
        self.config = DispatchConfiguration.get_solo()
        self.now = timezone.now()
        self.booking = self.make_booking(self.now + timedelta(days=4))
        self.order = Order.objects.create(customer=self.customer, address=self.address,
                                          metadata={"payment_allocation_v1": {"percentage": 30}})
        OrderItem.objects.create(order=self.order, booking=self.booking, line_total=100)
        self.payment = Payment.objects.create(
            order=self.order, customer=self.customer, status=Payment.Status.PAID,
            method=Payment.Method.RAZORPAY, stage=Payment.Stage.ADVANCE, amount=30, paid_at=self.now,
        )
        self.offer = WorkerOffer.objects.create(
            booking=self.booking, worker=self.worker, expires_at=self.booking.scheduled_at,
        )
        WorkerOffer.objects.filter(pk=self.offer.pk).update(offered_at=self.now)

    def make_booking(self, slot):
        return Booking.objects.create(customer=self.customer, address=self.address,
                                      service=self.service, scheduled_at=slot)

    def tick(self, minutes):
        with patch("django.utils.timezone.now", return_value=self.now + timedelta(minutes=minutes)):
            process_booking_requests()
            self.offer.refresh_from_db()
            self.booking.refresh_from_db()

    def test_declines_and_silence_share_the_same_four_round_limit(self):
        with patch.object(DispatcherService, "appointment_worker_ids", return_value=[self.worker.pk]):
            for count, minute in enumerate((30, 60, 90), start=2):
                if minute != 60:
                    WorkerOffer.objects.filter(pk=self.offer.pk).update(
                        status=WorkerOffer.Status.DECLINED, responded_at=self.now)
                self.tick(minute - 1)
                self.assertEqual(self.offer.alert_count, count - 1)
                self.tick(minute)
                self.tick(minute)
                self.assertEqual(self.offer.alert_count, count)
                self.assertEqual(self.offer.status, WorkerOffer.Status.PENDING)
                self.assertIsNone(self.offer.responded_at)
            self.tick(240)
            self.assertEqual(self.offer.alert_count, 4)
        self.assertEqual(WorkerOffer.objects.count(), 1)
        self.assertEqual(Notification.objects.filter(user=self.worker.user).count(), 1)
        self.assertFalse(Notification.objects.filter(user=self.customer).exists())

    def test_no_catchup_burst_and_recheck_current_eligibility(self):
        with patch.object(DispatcherService, "appointment_worker_ids", return_value=[]):
            self.tick(40)
            self.assertEqual(self.offer.alert_count, 1)
        with patch.object(DispatcherService, "appointment_worker_ids", return_value=[self.worker.pk]):
            self.tick(160)
            self.tick(161)
        self.assertEqual(self.offer.alert_count, 2)

    def test_new_worker_can_join_after_original_workers_hit_limit(self):
        extra = WorkerProfile.objects.create(
            user=self._create_user("+919876543231"), status=WorkerProfile.Status.APPROVED, is_online=True,
        )
        WorkerOffer.objects.filter(pk=self.offer.pk).update(alert_count=4)
        with patch.object(DispatcherService, "appointment_worker_ids", return_value=[self.worker.pk, extra.pk]):
            self.tick(150)
            self.tick(151)
        self.assertEqual(self.offer.alert_count, 4)
        self.assertEqual(WorkerOffer.objects.get(worker=extra).alert_count, 1)
        self.assertEqual(WorkerOffer.objects.count(), 2)

    def test_one_notice_for_a_group_and_fee_waiver_until_confirmation(self):
        slot = self.now + timedelta(hours=36)
        group = AppointmentGroup.objects.create(order=self.order, group_number=1, scheduled_at=slot)
        second = self.make_booking(slot)
        OrderItem.objects.create(order=self.order, booking=second)
        Booking.objects.filter(pk__in=[self.booking.pk, second.pk]).update(
            scheduled_at=slot, appointment_group=group,
            pricing_snapshot={"cancellation_policy_v1": {"late_fee_percent": 30, "late_window_hours": 48}},
        )
        WorkerOffer.objects.filter(pk=self.offer.pk).update(
            appointment_group=group, expires_at=slot, alert_count=4,
        )
        self.tick(719)
        self.assertFalse(Notification.objects.filter(user=self.customer).exists())
        self.tick(720)
        self.tick(721)
        self.assertEqual(Notification.objects.filter(user=self.customer).count(), 1)
        self.assertEqual(Case.objects.filter(reason="no_match").count(), 2)
        self.assertEqual(booking_terms(self.booking)["late_fee_percent"], 0)
        self.assertEqual(booking_terms(second)["late_fee_percent"], 0)
        self.assertEqual(self.booking.status, Booking.Status.PENDING)
        self.assertFalse(Case.objects.filter(kind=Case.Kind.REFUND).exists())

    def test_expiry_is_idempotent_and_only_affects_the_missed_visit(self):
        other = self.make_booking(self.now + timedelta(days=6))
        OrderItem.objects.create(order=self.order, booking=other)
        with patch("django.utils.timezone.now", return_value=self.booking.scheduled_at):
            expire_pending_offers()
            expire_pending_offers()
        self.booking.refresh_from_db()
        self.offer.refresh_from_db()
        other.refresh_from_db()
        self.order.refresh_from_db()
        self.assertTrue(self.booking.service_expired)
        self.assertEqual(self.offer.status, WorkerOffer.Status.EXPIRED)
        self.assertEqual(self.order.status, Order.Status.PARTIALLY_CANCELLED)
        self.assertEqual(other.status, Booking.Status.PENDING)
        self.assertEqual(self.booking.status_history.count(), 1)
        case = Case.objects.get(kind=Case.Kind.REFUND)
        self.assertEqual(case.booking_id, self.booking.pk)
        self.assertEqual(case.reason, PaymentRefund.Reason.PLATFORM_UNFULFILLED)
        self.assertEqual(Notification.objects.filter(user=self.customer, data__notification_kind="booking_expired").count(), 1)

    def test_unpaid_checkout_is_owned_by_payment_timeout(self):
        self.payment.status = Payment.Status.PENDING
        self.payment.save(update_fields=["status"])
        self.tick(4 * 1440)
        self.assertFalse(self.booking.service_expired)
        self.assertFalse(Case.objects.exists())

    def test_acceptance_stops_reminders_and_no_show_requires_review(self):
        self.booking.status = Booking.Status.ASSIGNED
        self.booking.save(update_fields=["status"])
        self.offer.status = WorkerOffer.Status.ACCEPTED
        self.offer.save(update_fields=["status"])
        BookingAssignment.objects.create(booking=self.booking, worker=self.worker, accepted_at=self.now)
        self.tick(30)
        self.assertEqual(self.offer.alert_count, 1)
        self.tick(4 * 1440 + self.config.no_show_grace_minutes - 1)
        self.assertFalse(Case.objects.exists())
        self.tick(4 * 1440 + self.config.no_show_grace_minutes)
        self.tick(5 * 1440)
        self.assertEqual(self.booking.status, Booking.Status.ASSIGNED)
        self.assertEqual(Case.objects.get().state, Case.State.REVIEW)
        self.assertTrue(BookingAssignment.objects.filter(booking=self.booking).exists())
        self.assertFalse(PaymentRefund.objects.exists())

    def test_work_already_started_never_expires(self):
        self.booking.status = Booking.Status.IN_PROGRESS
        self.booking.save(update_fields=["status"])
        BookingAssignment.objects.create(booking=self.booking, worker=self.worker,
                                         accepted_at=self.now, started_at=self.now)
        self.tick(6 * 1440)
        self.assertEqual(self.booking.status, Booking.Status.IN_PROGRESS)
        self.assertFalse(Case.objects.exists())
