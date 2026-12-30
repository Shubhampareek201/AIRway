"""Synthetic bundle metadata only. No Android SDK or real credentials needed."""
import json
import struct
import tempfile
import unittest
from pathlib import Path

from check_play_bundle import PACKAGE, check_elf, check_firebase, check_manifest


class BundleTests(unittest.TestCase):
    def xml(self):
        permissions = "".join(f'<uses-permission android:name="android.permission.{key}"/>'
                              for key in ("INTERNET", "ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION",
                                          "POST_NOTIFICATIONS", "FOREGROUND_SERVICE_LOCATION", "FOREGROUND_SERVICE"))
        return f"""<manifest xmlns:android="http://schemas.android.com/apk/res/android"
        package="{PACKAGE}" android:versionCode="3">{permissions}
        <uses-sdk android:targetSdkVersion="36"/>
        <application android:allowBackup="false" android:usesCleartextTraffic="false">
        <service android:exported="false" android:foregroundServiceType="location"/>
        </application></manifest>"""

    def test_permissions_target_and_version(self):
        check_manifest(self.xml(), 3)
        for before, after in [
            ('"36"', '"35"'), ('"3"', '"2"'), ('"false"', '"true"'),
            ("permission.INTERNET", "permission.ACCESS_BACKGROUND_LOCATION"),
            ("permission.INTERNET", "permission.READ_MEDIA_IMAGES"),
            ('"location"', '"dataSync"'),
        ]:
            with self.subTest(after=after), self.assertRaises(ValueError):
                check_manifest(self.xml().replace(before, after), 3)

    def test_elf_load_alignment(self):
        for alignment in (4096, 16384, 65536):
            data = bytearray(120)
            data[:6] = b"\x7fELF\x02\x01"
            struct.pack_into("<Q", data, 32, 64)
            struct.pack_into("<HH", data, 54, 56, 1)
            struct.pack_into("<IIQQQQQQ", data, 64, 1, 0, 0, 0, 0, 10, 10, alignment)
            if alignment >= 16384:
                check_elf(data, "libtest.so")
            else:
                with self.assertRaises(ValueError):
                    check_elf(data, "libtest.so")

    def test_firebase_app_and_oauth_must_match(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder)
            (app / "android/app").mkdir(parents=True)
            (app / "lib").mkdir()
            (app / "lib/firebase_options.dart").write_text(
                "static const FirebaseOptions android = FirebaseOptions(projectId: 'demo', appId: 'demo-id');")
            client = {
                "client_info": {"android_client_info": {"package_name": PACKAGE}, "mobilesdk_app_id": "demo-id"},
                "oauth_client": [
                    {"client_type": 1, "android_info": {"package_name": PACKAGE, "certificate_hash": "placeholder"}},
                    {"client_type": 3, "client_id": "demo-client"},
                ],
            }
            config = {"project_info": {"project_id": "demo"}, "client": [client]}
            file = app / "android/app/google-services.json"
            file.write_text(json.dumps(config))
            check_firebase(app)
            config["project_info"]["project_id"] = "other"
            file.write_text(json.dumps(config))
            with self.assertRaises(ValueError):
                check_firebase(app)
            config["project_info"]["project_id"] = "demo"
            client["oauth_client"].pop()
            file.write_text(json.dumps(config))
            with self.assertRaises(ValueError):
                check_firebase(app)


if __name__ == "__main__":
    unittest.main()
