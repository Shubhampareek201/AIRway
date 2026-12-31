from django.test import TestCase
from django.utils import timezone
import datetime

from rest_framework.test import APIClient

from apps.accounts.models import User
from apps.notifications.models import Notification
from apps.notifications.service import create_notification


class NotificationServiceTest(TestCase):
    """Test notification service functions."""

    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543210")

    def test_create_notification_returns_notification_instance(self):
        """create_notification should return a Notification instance."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Booking Confirmed",
            body="Your booking is confirmed.",
        )

        self.assertIsInstance(notification, Notification)
        self.assertEqual(notification.user, self.user)
        self.assertEqual(notification.type, Notification.Type.BOOKING_CONFIRMED)
        self.assertEqual(notification.title, "Booking Confirmed")
        self.assertEqual(notification.body, "Your booking is confirmed.")

    def test_create_notification_default_channel_is_in_app(self):
        """create_notification should default to IN_APP channel."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="A worker has accepted.",
        )

        self.assertEqual(notification.channel, Notification.Channel.IN_APP)

    def test_create_notification_with_custom_channel(self):
        """create_notification should accept custom channel."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.PAYMENT_SUCCESS,
            title="Payment Success",
            body="Payment received.",
            channel="push",
        )

        self.assertEqual(notification.channel, "push")

    def test_create_notification_with_data_payload(self):
        """create_notification should store data payload."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="Worker assigned to your job.",
            channel="in_app",
            data={"booking_id": 123, "worker_id": 456, "late_webhook": False},
        )

        self.assertEqual(notification.data["booking_id"], 123)
        self.assertEqual(notification.data["worker_id"], 456)
        self.assertEqual(notification.data["late_webhook"], False)

    def test_create_notification_empty_data_defaults_to_empty_dict(self):
        """create_notification should default empty data to {}."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.BOOKING_COMPLETED,
            title="Job Done",
            body="Worker completed the job.",
        )

        self.assertEqual(notification.data, {})

    def test_create_notification_stores_in_database(self):
        """create_notification should persist the notification."""
        notification = create_notification(
            user=self.user,
            type=Notification.Type.BOOKING_CANCELLED,
            title="Cancelled",
            body="Your booking was cancelled.",
        )

        saved = Notification.objects.get(id=notification.id)
        self.assertEqual(saved.title, "Cancelled")
        self.assertEqual(saved.user, self.user)


    def test_worker_offer_push_expires_at_service_time_and_collapses_duplicates(self):
        from datetime import timedelta
        from unittest.mock import Mock, patch
        from apps.accounts.models import DeviceToken
        from apps.notifications.service import send_push_notification

        DeviceToken.objects.create(
            user=self.user, token="offer-fcm-token", platform="android",
        )
        scheduled_at = timezone.now() + timedelta(hours=3)
        response = Mock(success_count=1, responses=[Mock(success=True)])
        with patch("apps.accounts.firebase_service.get_firebase_app"), patch(
            "firebase_admin.messaging.send_each_for_multicast", return_value=response,
        ) as send:
            send_push_notification(
                self.user, "New job", "New AIRway request",
                data={"offer_id": 42, "scheduled_at": scheduled_at.isoformat()},
                channel_id="airway_job_alerts",
            )

        message = send.call_args.args[0]
        self.assertGreater(message.android.ttl.total_seconds(), 0)
        self.assertLessEqual(message.android.ttl.total_seconds(), 3 * 60 * 60)
        self.assertEqual(message.android.notification.tag, "42")
        self.assertEqual(message.android.notification.visibility, "private")
        self.assertEqual(message.apns.headers["apns-collapse-id"], "42")

    def test_job_cards_are_opt_in_and_do_not_duplicate_the_system_notification(self):
        from unittest.mock import Mock, patch
        from apps.accounts.models import DeviceToken
        from apps.notifications.service import send_push_notification

        client = APIClient()
        client.force_authenticate(user=self.user)
        url = "/api/v1/auth/devices/token/"
        native = {"token": "worker-new", "platform": "android", "native_job_alerts": True}
        self.assertEqual(client.post(url, native, format="json").status_code, 200)
        DeviceToken.objects.create(user=self.user, token="worker-old", platform="android")
        DeviceToken.objects.create(user=self.user, token="worker-ios", platform="ios")
        slot = timezone.now() + datetime.timedelta(hours=2)
        data = {"offer_id": 71, "notification_kind": "worker_offer", "worker_payout": "720.00",
                "scheduled_at": slot.isoformat(), "slot_ms": int(slot.timestamp() * 1000)}
        def delivered(message):
            return Mock(success_count=len(message.tokens), responses=[Mock(success=True) for _ in message.tokens])

        with patch("apps.accounts.firebase_service.get_firebase_app"), patch(
            "firebase_admin.messaging.send_each_for_multicast", side_effect=delivered,
        ) as send:
            self.assertEqual(send_push_notification(self.user, "₹720 • Job", "Service",
                             data=data, channel_id="airway_job_alerts"), 3)
            standard, custom = [call.args[0] for call in send.call_args_list]
            self.assertCountEqual(standard.tokens, ["worker-old", "worker-ios"])
            self.assertEqual(standard.notification.title, "₹720 • Job")
            self.assertEqual(standard.android.notification.channel_id, "airway_job_alerts")
            self.assertEqual(custom.tokens, ["worker-new"])
            self.assertIsNone(custom.notification)
            self.assertIsNone(custom.android.notification)
            self.assertEqual(custom.android.priority, "high")
            self.assertEqual(custom.data["airway_job_card"], "1")
            self.assertEqual(custom.data["worker_payout"], "720.00")
            self.assertEqual(custom.data["offer_id"], "71")
            self.assertTrue(all(isinstance(v, str) for v in custom.data.values()))
            send.reset_mock()
            data["scheduled_at"] = (timezone.now() - datetime.timedelta(minutes=1)).isoformat()
            self.assertEqual(send_push_notification(self.user, "Expired", data=data,
                                                    channel_id="airway_job_alerts"), 0)
            send.assert_not_called()
            send_push_notification(self.user, "Ordinary update")
            send.assert_called_once()
            self.assertEqual(len(send.call_args.args[0].tokens), 3)
            self.assertIsNotNone(send.call_args.args[0].notification)

        # A downgrade or re-registration must restore the normal FCM fallback.
        client.post(url, {"platform": "android", "token": "worker-new"}, format="json")
        self.assertFalse(DeviceToken.objects.get(token="worker-new").native_job_alerts)

    def test_send_push_initializes_firebase_and_sends_to_registered_devices(self):
        from unittest.mock import Mock, patch
        from apps.accounts.models import DeviceToken
        from apps.notifications.service import send_push_notification

        DeviceToken.objects.create(
            user=self.user,
            token="registered-fcm-token",
            platform="android",
        )
        gateway_response = Mock(
            success_count=1,
            responses=[Mock(success=True)],
        )
        with patch("apps.accounts.firebase_service.get_firebase_app") as initialize, patch(
            "firebase_admin.messaging.send_each_for_multicast",
            return_value=gateway_response,
        ) as send:
            delivered = send_push_notification(
                self.user,
                "Booking confirmed",
                "Your booking is confirmed.",
                data={"booking_id": 123},
            )

        initialize.assert_called_once()
        send.assert_called_once()
        self.assertEqual(delivered, 1)

class NotificationModelTest(TestCase):
    """Test Notification model methods."""

    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543210")

    def test_mark_read_sets_is_read_and_timestamp(self):
        """mark_read() should set is_read=True and read_at timestamp."""
        notification = Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="A worker has accepted your job.",
        )

        self.assertFalse(notification.is_read)
        self.assertIsNone(notification.read_at)

        notification.mark_read()

        notification.refresh_from_db()
        self.assertTrue(notification.is_read)
        self.assertIsNotNone(notification.read_at)

    def test_mark_read_is_idempotent(self):
        """Calling mark_read() twice should not cause errors."""
        notification = Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="A worker has accepted your job.",
            is_read=True,
            read_at=timezone.now(),
        )

        original_read_at = notification.read_at

        notification.mark_read()

        notification.refresh_from_db()
        self.assertTrue(notification.is_read)
        self.assertEqual(notification.read_at, original_read_at)


class NotificationTypeTest(TestCase):
    """Test Notification type choices."""

    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543210")

    def test_all_booking_notification_types(self):
        """Each booking-related notification type should work."""
        types_to_test = [
            Notification.Type.BOOKING_CONFIRMED,
            Notification.Type.BOOKING_ASSIGNED,
            Notification.Type.BOOKING_STARTED,
            Notification.Type.BOOKING_COMPLETED,
            Notification.Type.BOOKING_CANCELLED,
            Notification.Type.WORKER_OFFER,
            Notification.Type.WORKER_OFFER_WITHDRAWN,
            Notification.Type.WORKER_OFFER_EXPIRED,
        ]

        for notif_type in types_to_test:
            notification = Notification.objects.create(
                user=self.user,
                type=notif_type,
                title="Test",
                body="Test body",
            )
            self.assertEqual(notification.type, notif_type)

    def test_all_channel_types(self):
        """Each channel type should work."""
        channels_to_test = [
            Notification.Channel.IN_APP,
            Notification.Channel.PUSH,
            Notification.Channel.SMS,
            Notification.Channel.EMAIL,
        ]

        for channel in channels_to_test:
            notification = Notification.objects.create(
                user=self.user,
                type=Notification.Type.BOOKING_CONFIRMED,
                title="Test",
                body="Test body",
                channel=channel,
            )
            self.assertEqual(notification.channel, channel)


class NotificationAPITest(TestCase):
    """Test Notification API endpoints."""

    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543210")
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_list_notifications(self):
        """Should return user's notifications."""
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Test Notification",
            body="Test body",
        )

        response = self.client.get("/api/v1/notifications/")
        self.assertEqual(response.status_code, 200)
        results = response.data.get("results", response.data) if isinstance(response.data, dict) else response.data
        self.assertEqual(len(results), 1)

    def test_dispatch_progress_is_not_returned_in_inbox_or_unread_count(self):
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="We're still finding your professional",
            body="Dispatch progress belongs in the booking journey.",
        )
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Booking Confirmed",
            body="Your booking is confirmed.",
        )

        inbox = self.client.get("/api/v1/notifications/")
        unread = self.client.get("/api/v1/notifications/unread-count/")

        results = inbox.data.get("results", inbox.data) if isinstance(inbox.data, dict) else inbox.data
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["title"], "Booking Confirmed")
        self.assertEqual(unread.data["unread_count"], 1)

    def test_mark_notification_read(self):
        """Should mark a notification as read."""
        notification = Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="Test body",
        )

        self.assertFalse(notification.is_read)

        response = self.client.post(f"/api/v1/notifications/{notification.id}/mark-read/", format="json")
        self.assertEqual(response.status_code, 200)

        notification.refresh_from_db()
        self.assertTrue(notification.is_read)
        self.assertIsNotNone(notification.read_at)

    def test_mark_all_notifications_read(self):
        """Should mark all unread notifications as read."""
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Notification 1",
            body="Body 1",
        )
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Notification 2",
            body="Body 2",
            is_read=True,
        )

        result = Notification.objects.filter(user=self.user, is_read=False).count()
        self.assertEqual(result, 1)

        response = self.client.post("/api/v1/notifications/mark-all-read/", format="json")
        self.assertEqual(response.status_code, 200)
        self.assertIn("count", response.data)

        result = Notification.objects.filter(user=self.user, is_read=False).count()
        self.assertEqual(result, 0)

    def test_cannot_mark_other_user_notification_read(self):
        """Should return 404 for another user's notification (filtered by user)."""
        other_user = User.objects.create_user(phone="+919876543211")
        notification = Notification.objects.create(
            user=other_user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Other User Notification",
            body="Test body",
        )

        response = self.client.post(f"/api/v1/notifications/{notification.id}/mark-read/", format="json")
        # 404 because the notification doesn't belong to the authenticated user
        self.assertEqual(response.status_code, 404)

    def test_delete_notification_permanently_removes_own_record(self):
        notification = Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Delete me",
        )

        response = self.client.delete(f"/api/v1/notifications/{notification.id}/")

        self.assertEqual(response.status_code, 204)
        self.assertFalse(Notification.objects.filter(pk=notification.pk).exists())
        unread_count = self.client.get("/api/v1/notifications/unread-count/")
        self.assertEqual(unread_count.data["unread_count"], 0)

    def test_user_cannot_delete_another_users_notification(self):
        other_user = User.objects.create_user(phone="+919876543213")
        notification = Notification.objects.create(
            user=other_user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Not yours",
        )

        response = self.client.delete(f"/api/v1/notifications/{notification.id}/")

        self.assertEqual(response.status_code, 404)
        self.assertTrue(Notification.objects.filter(pk=notification.pk).exists())

    def test_mark_read_response_format(self):
        """Should return is_read in response."""
        notification = Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Worker Assigned",
            body="Test body",
        )

        response = self.client.post(f"/api/v1/notifications/{notification.id}/mark-read/", format="json")
        self.assertEqual(response.status_code, 200)
        self.assertIn("is_read", response.data)
        self.assertTrue(response.data["is_read"])

class NotificationUnreadCountApiTest(TestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543211")
        self.other_user = User.objects.create_user(phone="+919876543212")
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_unread_count_is_scoped_to_authenticated_user(self):
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Unread one",
        )
        Notification.objects.create(
            user=self.user,
            type=Notification.Type.BOOKING_ASSIGNED,
            title="Already read",
            is_read=True,
            read_at=timezone.now(),
        )
        Notification.objects.create(
            user=self.other_user,
            type=Notification.Type.BOOKING_CONFIRMED,
            title="Another user's unread",
        )

        response = self.client.get("/api/v1/notifications/unread-count/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["unread_count"], 1)

    def test_unread_count_returns_zero_when_empty(self):
        response = self.client.get("/api/v1/notifications/unread-count/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["unread_count"], 0)
