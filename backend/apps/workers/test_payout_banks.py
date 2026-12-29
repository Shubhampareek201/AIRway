from unittest.mock import patch

from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from apps.accounts.models import User
from .models import WorkerPayoutBank, WorkerProfile, WorkerRewardWallet, WorkerRewardWithdrawal


@override_settings(WORKER_BANK_DEMO=True, RAZORPAY_KEY_ID="rzp_test_dummy")
class WorkerBankTests(TestCase):
    verify = "/api/v1/workers/payout-bank/verify/"
    me = "/api/v1/workers/me/"

    def setUp(self):
        self.client = APIClient()
        self.user = User.objects.create_user(phone="+919801999201", name="Worker")
        self.worker = WorkerProfile.objects.create(
            user=self.user, status=WorkerProfile.Status.APPROVED, upi_id="old@upi",
        )
        self.client.force_authenticate(user=self.user)
        self.addCleanup(cache.delete, f"throttle_worker_bank_lookup_{self.user.pk}")

    def preview(self, number="000000002411", repeat=None):
        return self.client.post(self.verify, {
            "account_number": number, "confirm_account_number": repeat or number,
            "ifsc": "demo0000001",
        }, format="json")

    def save(self, token):
        return self.client.patch(self.me, {"bank_verification": token}, format="json")

    def test_preview_is_masked_and_only_saved_on_confirmation(self):
        preview = self.preview()
        self.assertEqual(preview.status_code, 200)
        self.assertNotIn("000000002411", str(preview.data))
        self.assertEqual(preview.data["holder_name"], "Aarav Sharma")
        self.assertTrue(preview.data["demo"])
        self.assertFalse(WorkerPayoutBank.objects.exists())
        response = self.save(preview.data["verification"])
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["payout_bank"]["last4"], "2411")
        self.assertNotIn("verification", response.data["payout_bank"])
        self.assertNotIn("reference", response.data["payout_bank"])
        self.assertEqual(self.save(preview.data["verification"]).status_code, 400)

    def test_unknown_mismatched_or_unverified_values_cannot_be_saved(self):
        self.assertEqual(self.preview("000000009999").status_code, 422)
        self.assertEqual(self.preview(repeat="000000007302").status_code, 400)
        self.assertEqual(self.save("invalid").status_code, 400)
        for body in ({"upi_id": "wrong@upi"}, {"payout_bank": {"holder_name": "forged"}}):
            self.assertEqual(self.client.patch(self.me, body, format="json").status_code, 400)
        self.assertFalse(WorkerPayoutBank.objects.exists())

    def test_expired_preview_and_cross_user_preview_are_rejected(self):
        with patch("django.core.signing.time.time", return_value=100):
            expired = self.preview().data["verification"]
        self.assertEqual(self.save(expired).status_code, 400)
        token = self.preview().data["verification"]
        other = User.objects.create_user(phone="+919801999202", name="Other")
        WorkerProfile.objects.create(user=other)
        self.client.force_authenticate(user=other)
        self.assertEqual(self.save(token).status_code, 400)
        self.assertFalse(WorkerPayoutBank.objects.exists())

    @override_settings(RAZORPAY_KEY_ID="rzp_live_disabled")
    def test_demo_lookup_disabled_outside_test_payment_mode(self):
        self.assertEqual(self.preview().status_code, 503)

    def test_rewards_require_current_bank_and_keep_original_destination(self):
        wallet = WorkerRewardWallet.objects.create(worker=self.worker, balance=500, total_earned=500)
        url = "/api/v1/workers/reward-wallet/"
        payload = {"amount": "100.00", "idempotency_key": "request-1"}
        self.assertEqual(self.client.post(url, payload, format="json").status_code, 409)
        first = self.save(self.preview().data["verification"]).data["payout_bank"]
        payload["bank_version"] = first["version"]
        self.assertEqual(self.client.post(url, payload, format="json").status_code, 201)
        self.save(self.preview("000000007302").data["verification"])
        self.assertEqual(self.client.post(url, payload, format="json").status_code, 200)
        payload["idempotency_key"] = "request-2"
        self.assertEqual(self.client.post(url, payload, format="json").status_code, 409)
        self.assertIn("••2411", WorkerRewardWithdrawal.objects.get().payout_destination)
        wallet.refresh_from_db()
        self.assertEqual(wallet.balance, 400)
