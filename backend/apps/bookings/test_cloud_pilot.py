"""Pilot-only routes must not change the normal mobile authentication contract."""
import os
import time
from pathlib import Path
from tempfile import NamedTemporaryFile, TemporaryDirectory
from unittest.mock import patch

from django.conf import settings
from django.core.cache import cache
from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import SimpleTestCase, TestCase, override_settings

from config.pilot_firebase import firebase_file

from apps.accounts.models import User


@override_settings(
    ROOT_URLCONF="config.pilot_urls",
    MIDDLEWARE=[*settings.MIDDLEWARE, "config.pilot_access.PilotAccess"],
    RAZORPAY_KEY_ID="",
)
class CloudPilotTests(TestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)

    def post(self, path, **data):
        return self.client.post("/api/v1/auth/" + path + "/", data, content_type="application/json")

    def test_regular_databases_cannot_be_seeded(self):
        with self.assertRaises(CommandError):
            call_command("setup_airway_pilot")
        self.assertFalse(User.objects.exists())

    def test_login_refresh_and_catalog(self):
        self.assertEqual(self.client.get("/healthz/").json(), {"service": "airway-pilot", "ready": True})
        uri = "/api/v1/catalog/verticals/"
        self.assertEqual(self.client.get(uri).status_code, 401)
        self.assertEqual(self.client.get(uri, HTTP_AUTHORIZATION="Bearer invalid").status_code, 401)
        User.objects.create_user("pilot-customer", "sample-password", email="customer@airway.example")
        login = self.post("login", email="customer@airway.example", password="sample-password")
        self.assertEqual(login.status_code, 200)
        refreshed = self.post("refresh", refresh=login.json()["refresh"])
        self.assertEqual(refreshed.status_code, 200)
        self.client.defaults["HTTP_AUTHORIZATION"] = "Bearer " + refreshed.json()["access"]
        self.assertEqual(self.client.get(uri).status_code, 200)
        for path in ("payments/create-order/", "payments/verify/", "wallet/top-up/"):
            self.assertEqual(self.client.post("/api/v1/" + path).status_code, 503)
        self.assertEqual(self.client.post("/api/v1/payments/webhook/").status_code, 403)

    @patch.dict(os.environ, {"FIREBASE_CREDENTIALS_PATH": ""})
    def test_missing_firebase_fails_closed(self):
        for route in ("register", "firebase-login", "reset-password"):
            self.assertEqual(self.post(route).status_code, 503)
        self.assertFalse(User.objects.exists())

    def test_new_google_and_phone_accounts_still_require_firebase(self):
        with NamedTemporaryFile() as f, patch.dict(os.environ, {"FIREBASE_CREDENTIALS_PATH": f.name}), \
                patch("apps.accounts.views.verify_firebase_token") as verify:
            consent = dict(terms_accepted=True, privacy_accepted=True, id_token="test-token")
            verify.side_effect = ValueError("unverified")
            self.assertEqual(self.post("firebase-login", **consent).status_code, 401)
            self.assertFalse(User.objects.exists())
            verify.side_effect = None
            verify.return_value = dict(firebase={"sign_in_provider": "google.com"}, uid="google-test",
                                       email_verified=True, email="test@airway.example")
            self.assertEqual(self.post("firebase-login", **consent).status_code, 200)
            phone = "+919800000321"
            verify.return_value = dict(firebase={"sign_in_provider": "phone"}, phone_number=phone,
                                       auth_time=int(time.time()))
            registration = dict(**consent, name="Pilot", password="OneDemoPass-123",
                                confirm_password="OneDemoPass-123")
            self.assertIn(self.post("register", phone="+919800000322", **registration).status_code, (401, 403))
            self.assertEqual(self.post("register", phone=phone, **registration).status_code, 201)
            self.assertEqual(User.objects.filter(is_staff=False, active_mode="customer").count(), 2)


class PilotFirebaseTests(SimpleTestCase):
    def test_only_valid_airway_credentials_from_explicit_names(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            path = root / "FIREBASE_CREDENTIALS_PATH"
            path.write_text('{"type":"service_account","project_id":"airway-acdaf"}')
            with self.assertLogs("config.pilot_firebase", "WARNING"):
                self.assertEqual(firebase_file(root), "")
            with patch("config.pilot_firebase.credentials.Certificate") as certificate:
                self.assertEqual(firebase_file(root), str(path))
                certificate.assert_called_once()
                normal = root / "firebase-admin.json"
                path.rename(normal)
                self.assertEqual(firebase_file(root), str(normal))
                normal.write_text('{"type":"service_account","project_id":"other"}')
                with self.assertLogs("config.pilot_firebase", "WARNING"):
                    self.assertEqual(firebase_file(root), "")
                normal.rename(root / "other.json")
                self.assertEqual(firebase_file(root), "")


class WebPilotTests(SimpleTestCase):
    @override_settings(ROOT_URLCONF="config.pilot_urls")
    def test_pilot_landing_page(self):
        self.assertRedirects(self.client.get("/"), "/iphone/", fetch_redirect_response=False)

    def test_packaged_app_is_confined_to_iphone(self):
        import gzip
        import json
        from pilot_web import CLIENT, allowed, install

        for unsafe in ("../.env", "assets/../settings.py", "assets/.env", "/admin/", "main.dart.js.map"):
            self.assertFalse(allowed(unsafe, CLIENT))
        with TemporaryDirectory() as folder:
            install(Path(folder))
            site = Path(folder) / "iphone"
            self.assertIn('<base href="/iphone/">', (site / "index.html").read_text())
            manifest = json.loads((site / "manifest.json").read_text())
            self.assertEqual(manifest["scope"], "./")
            self.assertEqual(manifest["start_url"], "./")
            self.assertEqual(manifest["display"], "standalone")
            for file in ("main.dart.js", "canvaskit/canvaskit.wasm"):
                self.assertEqual((site / file).read_bytes(), gzip.decompress((site / (file + ".gz")).read_bytes()))
