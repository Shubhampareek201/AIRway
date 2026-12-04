import hashlib
import hmac
import json
from datetime import timedelta
from unittest.mock import patch

from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework.response import Response
from rest_framework.test import APIRequestFactory

from .models import PaymentWebhookEvent
from .verify_view import PaymentWebhookView


class PaymentWebhookInboxTests(TestCase):
    def setUp(self):
        self.factory = APIRequestFactory()
        self.view = PaymentWebhookView.as_view()
        self.secret = "test-webhook-secret"

    def _request(self, payload, event_id="evt_test_1", signature=None):
        body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        signature = signature or hmac.new(
            self.secret.encode("utf-8"), body, hashlib.sha256
        ).hexdigest()
        return self.factory.post(
            "/api/v1/payments/webhook/",
            data=body,
            content_type="application/json",
            HTTP_X_RAZORPAY_SIGNATURE=signature,
            HTTP_X_RAZORPAY_EVENT_ID=event_id,
        )

    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_signed_event_is_persisted_sanitized_and_duplicate_is_not_reprocessed(self):
        payload = {
            "event": "payment.captured",
            "payload": {
                "payment": {
                    "entity": {
                        "id": "pay_test_1",
                        "order_id": "order_test_1",
                        "amount": 12500,
                        "currency": "INR",
                        "email": "customer@example.test",
                        "card": {"last4": "4242"},
                    }
                }
            },
        }
        with patch.object(
            PaymentWebhookView,
            "_process_webhook",
            return_value=Response({"status": "ok"}),
        ) as processor:
            first = self.view(self._request(payload))
            second = self.view(self._request(payload))

        self.assertEqual(first.status_code, 200)
        self.assertEqual(second.status_code, 200)
        self.assertEqual(processor.call_count, 1)
        event = PaymentWebhookEvent.objects.get(event_id="evt_test_1")
        self.assertEqual(event.status, PaymentWebhookEvent.Status.PROCESSED)
        self.assertTrue(event.signature_verified)
        self.assertEqual(event.attempt_count, 1)
        self.assertEqual(event.gateway_payment_id, "pay_test_1")
        self.assertEqual(event.gateway_order_id, "order_test_1")
        self.assertNotIn("email", event.payload["payload"]["payment"]["entity"])
        self.assertNotIn("card", event.payload["payload"]["payment"]["entity"])

    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_invalid_signature_is_not_persisted_or_processed(self):
        payload = {"event": "payment.captured", "payload": {}}
        with patch.object(PaymentWebhookView, "_process_webhook") as processor:
            response = self.view(self._request(payload, signature="invalid"))

        self.assertEqual(response.status_code, 400)
        self.assertEqual(PaymentWebhookEvent.objects.count(), 0)
        processor.assert_not_called()

    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_stale_processing_event_can_be_retried(self):
        old_attempt = timezone.now() - timedelta(minutes=11)
        payload = {"event": "payment.captured", "payload": {}}
        PaymentWebhookEvent.objects.create(
            event_id="evt_stale",
            event_type="payment.captured",
            signature_verified=True,
            status=PaymentWebhookEvent.Status.PROCESSING,
            attempt_count=1,
            last_attempt_at=old_attempt,
            payload=payload,
        )
        with patch.object(
            PaymentWebhookView,
            "_process_webhook",
            return_value=Response({"status": "ok"}),
        ) as processor:
            response = self.view(self._request(payload, event_id="evt_stale"))

        self.assertEqual(response.status_code, 200)
        processor.assert_called_once()
        event = PaymentWebhookEvent.objects.get(event_id="evt_stale")
        self.assertEqual(event.status, PaymentWebhookEvent.Status.PROCESSED)
        self.assertEqual(event.attempt_count, 2)

    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_processing_error_is_recorded_for_reconciliation(self):
        payload = {"event": "payment.captured", "payload": {}}
        with patch.object(
            PaymentWebhookView,
            "_process_webhook",
            return_value=Response({"detail": "gateway reconciliation required"}, status=502),
        ):
            response = self.view(self._request(payload, event_id="evt_failed"))

        self.assertEqual(response.status_code, 502)
        event = PaymentWebhookEvent.objects.get(event_id="evt_failed")
        self.assertEqual(event.status, PaymentWebhookEvent.Status.FAILED)
        self.assertIn("gateway reconciliation required", event.last_error)


    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_recent_concurrent_delivery_returns_retryable_response(self):
        PaymentWebhookEvent.objects.create(
            event_id="evt_inflight",
            event_type="payment.captured",
            signature_verified=True,
            status=PaymentWebhookEvent.Status.PROCESSING,
            attempt_count=1,
            last_attempt_at=timezone.now(),
            payload={"event": "payment.captured", "payload": {}},
        )
        payload = {"event": "payment.captured", "payload": {}}
        with patch.object(PaymentWebhookView, "_process_webhook") as processor:
            response = self.view(self._request(payload, event_id="evt_inflight"))

        self.assertEqual(response.status_code, 503)
        processor.assert_not_called()

    @override_settings(RAZORPAY_WEBHOOK_SECRET="test-webhook-secret")
    def test_same_event_id_with_different_signed_payload_is_rejected(self):
        first_payload = {"event": "payment.captured", "payload": {}}
        second_payload = {"event": "payment.failed", "payload": {}}
        with patch.object(
            PaymentWebhookView,
            "_process_webhook",
            return_value=Response({"status": "ok"}),
        ) as processor:
            first = self.view(self._request(first_payload, event_id="evt_collision"))
            second = self.view(self._request(second_payload, event_id="evt_collision"))

        self.assertEqual(first.status_code, 200)
        self.assertEqual(second.status_code, 409)
        self.assertEqual(processor.call_count, 1)
        event = PaymentWebhookEvent.objects.get(event_id="evt_collision")
        self.assertEqual(event.status, PaymentWebhookEvent.Status.FAILED)
        self.assertIn("reused", event.last_error)
