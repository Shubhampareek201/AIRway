from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase
from rest_framework_simplejwt.tokens import RefreshToken

from apps.accounts.deletion import get_account_deletion_obligations
from apps.accounts.models import User
from apps.core.checks import release_checks
from apps.workers.models import WorkerProfile, WorkerRewardWallet
from apps.workers.payout_banks import demo_enabled


class PasswordProofTests(APITestCase):
    path = "/api/v1/auth/reset-password/"

    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.user = User.objects.create_user(phone="+919800000123", password="Original!355")
        self.proof = {
            "phone_number": self.user.phone,
            "firebase": {"sign_in_provider": "phone"},
            "auth_time": int(timezone.now().timestamp()),
        }
        self.data = {
            "phone": self.user.phone, "id_token": "synthetic-test-proof",
            "new_password": "Replacement-945!", "confirm_new_password": "Replacement-945!",
        }

    def test_no_public_password_code_or_unverified_account_creation(self):
        for path in ("forgot-password", "verify-otp"):
            response = self.client.post(f"/api/v1/auth/{path}/", {"phone": self.user.phone})
            self.assertEqual(response.status_code, 404)
        response = self.client.post("/api/v1/auth/register/", {
            "phone": "+919800000124", "password": "Example!3235",
            "confirm_password": "Example!3235", "name": "New user",
            "terms_accepted": True, "privacy_accepted": True,
        }, format="json")
        self.assertIn(response.status_code, (401, 403))
        self.assertFalse(User.objects.filter(phone="+919800000124").exists())
        self.assertIn(self.client.post(self.path, {"phone": self.user.phone}).status_code, (401, 403))

    @patch("apps.accounts.views.verify_firebase_token")
    def test_requires_matching_recent_sms_authentication(self, verify):
        for changed in (
            {"phone_number": "+919800000124"}, {"firebase": {"sign_in_provider": "google.com"}},
            {"auth_time": self.proof["auth_time"] - 301}, {"auth_time": None},
            {"auth_time": self.proof["auth_time"] + 90},
        ):
            verify.return_value = {**self.proof, **changed}
            response = self.client.post(self.path, self.data, format="json")
            self.assertIn(response.status_code, (401, 403))
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password("Original!355"))

    @patch("apps.accounts.views.verify_firebase_token")
    def test_reset_invalidates_old_access_refresh_and_sms_session(self, verify):
        verify.return_value = self.proof
        old = RefreshToken.for_user(self.user)
        token = str(old.access_token)
        refresh_path = "/api/v1/auth/refresh/"
        self.assertEqual(self.client.post(refresh_path, {"refresh": str(old)}).status_code, 200)
        self.assertEqual(self.client.post(self.path, self.data).status_code, 200)
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password(self.data["new_password"]))
        self.assertEqual(self.client.post(self.path, self.data).status_code, 400)
        self.assertEqual(self.client.post("/api/v1/auth/firebase-login/", {
            "id_token": self.data["id_token"],
        }).status_code, 401)
        self.assertEqual(self.client.post(refresh_path, {"refresh": str(old)}).status_code, 401)
        self.client.credentials(HTTP_AUTHORIZATION=f"Bearer {token}")
        self.assertEqual(self.client.get("/api/v1/auth/me/").status_code, 401)
        new = RefreshToken.for_user(self.user)
        self.client.credentials(HTTP_AUTHORIZATION=f"Bearer {new.access_token}")
        self.assertEqual(self.client.get("/api/v1/auth/me/").status_code, 200)

    @patch("apps.accounts.views.verify_firebase_token")
    def test_mobile_reset_does_not_change_admin_password(self, verify):
        verify.return_value = self.proof
        User.objects.filter(pk=self.user.pk).update(is_staff=True)
        self.assertEqual(self.client.post(self.path, self.data).status_code, 400)
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password("Original!355"))


class LaunchReadinessTests(APITestCase):
    @override_settings(AIRWAY_SUPPORT_EMAIL="support@example.org", AIRWAY_OPERATOR="Example operator",
                       AIRWAY_OPERATOR_ADDRESS="Example address", AIRWAY_POLICY_APPROVED=True,
                       AIRWAY_RETENTION_NOTICE="Reviewed retention schedule")
    def test_public_policy_and_deletion_work_without_authentication(self):
        privacy = self.client.get("/privacy/")
        self.assertContains(privacy, "/delete-account/")
        self.assertContains(privacy, "Reviewed retention schedule")
        deletion = self.client.get("/delete-account/")
        self.assertContains(deletion, "mailto:support@example.org")
        self.assertContains(deletion, "/privacy/")
        self.assertNotContains(deletion, "Draft for testing")

    @override_settings(AIRWAY_SUPPORT_EMAIL="invalid")
    def test_missing_contact_does_not_generate_a_fake_mail_link(self):
        response = self.client.get("/delete-account/")
        self.assertContains(response, "Draft for testing")
        self.assertNotContains(response, "mailto:")
        self.assertIn("airway.E008", [error.id for error in release_checks()])

    @override_settings(AIRWAY_PRODUCTION=True, WORKER_BANK_DEMO=True, RAZORPAY_KEY_ID="rzp_test_dummy")
    def test_production_cannot_enable_sample_bank_records(self):
        self.assertFalse(demo_enabled())
        codes = {issue.id for issue in release_checks()}
        self.assertTrue({"airway.E005", "airway.E009"}.issubset(codes))

    def test_worker_deletion_waits_for_unsettled_rewards(self):
        user = User.objects.create_user(phone="+919800000127")
        worker = WorkerProfile.objects.create(user=user)
        self.assertFalse(get_account_deletion_obligations(user)["has_financial_obligations"])
        WorkerRewardWallet.objects.update_or_create(worker=worker, defaults={"balance": 25})
        self.assertTrue(get_account_deletion_obligations(user)["has_financial_obligations"])
        WorkerRewardWallet.objects.filter(worker=worker).update(balance=0)
        self.assertFalse(get_account_deletion_obligations(user)["has_financial_obligations"])
