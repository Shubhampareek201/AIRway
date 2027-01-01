from django.core.exceptions import ImproperlyConfigured
from django.test import SimpleTestCase

from config.release_guard import check_production_settings


class ProductionGuardTests(SimpleTestCase):
    def test_production_rejects_development_switches_and_shared_upload_roots(self):
        base = dict(debug=False, demo_banks=False, key_id="", key_secret="", webhook_secret="",
                    private_root="private", public_roots=("public", "static"))
        for changes in (
            {"debug": True}, {"demo_banks": True}, {"key_id": "rzp_test_fixture"},
            {"webhook_secret": "dummy"}, {"key_secret": "dummy"},
            {"private_root": "public/documents"}, {"private_root": "static"},
            {"private_root": "private/../public"}, {"private_root": "."},
        ):
            with self.subTest(changes=changes), self.assertRaises(ImproperlyConfigured):
                check_production_settings(**{**base, **changes})
        # Leave missing integration checks to the offline deployment gate.
        check_production_settings(**base)
