"""Local, read-only Android App Bundle checks. Nothing is uploaded to Google."""
import argparse
import json
import re
import struct
import subprocess
import sys
from pathlib import Path
from xml.etree import ElementTree
from zipfile import BadZipFile, ZipFile

PACKAGE = "com.airwayservices.airway"
ANDROID = "{http://schemas.android.com/apk/res/android}"
APP = Path(__file__).resolve().parents[1]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_firebase(app=APP):
    config = json.loads((app / "android/app/google-services.json").read_text(encoding="utf-8-sig"))
    choices = [c for c in config["client"] if
               c["client_info"]["android_client_info"]["package_name"] == PACKAGE]
    require(len(choices) == 1, "Check the Android application ID in google-services.json.")
    client = choices[0]
    dart = (app / "lib/firebase_options.dart").read_text(encoding="utf-8")
    android = dart.split("static const FirebaseOptions android = FirebaseOptions(", 1)[-1].split(");", 1)[0]
    for key, expected in (
        ("projectId", config["project_info"]["project_id"]),
        ("appId", client["client_info"]["mobilesdk_app_id"]),
    ):
        require(expected and re.search(rf"{key}:\s*['\"]{re.escape(expected)}['\"]", android),
                f"Firebase {key} mismatch between Dart and Android.")
    oauth = client.get("oauth_client", [])
    require(any(item.get("client_type") == 3 and item.get("client_id") for item in oauth),
            "Google sign-in needs the Web OAuth client in google-services.json.")
    require(any(item.get("client_type") == 1 and
                item.get("android_info", {}).get("package_name") == PACKAGE and
                item.get("android_info", {}).get("certificate_hash") for item in oauth),
            "Register the Android signing certificates in Firebase and download a fresh configuration.")


def check_manifest(xml, min_code):
    root = ElementTree.fromstring(xml)
    require(root.get("package") == PACKAGE, "Unexpected application ID.")
    require(int(root.get(ANDROID + "versionCode", "0")) >= min_code, "Increase the Play version code.")
    sdk = root.find("uses-sdk")
    require(sdk is not None and int(sdk.get(ANDROID + "targetSdkVersion", "0")) >= 36,
            "Merged targetSdkVersion must be at least 36.")
    app = root.find("application")
    require(app is not None and app.get(ANDROID + "debuggable", "false") == "false",
            "Debuggable application.")
    for flag in ("allowBackup", "usesCleartextTraffic"):
        require(app.get(ANDROID + flag) == "false", f"Release must explicitly disable {flag}.")
    forbidden = {
        "android.permission." + name for name in (
            "ACCESS_BACKGROUND_LOCATION", "MANAGE_EXTERNAL_STORAGE", "READ_MEDIA_IMAGES",
            "READ_MEDIA_VIDEO", "READ_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE",
            "READ_SMS", "RECEIVE_SMS", "QUERY_ALL_PACKAGES", "USE_FULL_SCREEN_INTENT",
        )
    } | {"com.google.android.gms.permission.AD_ID"}
    permissions = {node.get(ANDROID + "name", "") for node in root if node.tag.startswith("uses-permission")}
    require(not forbidden & permissions, f"Review unexpected permissions: {sorted(forbidden & permissions)}")
    required = {"android.permission." + key for key in (
        "INTERNET", "POST_NOTIFICATIONS", "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_LOCATION",
        "ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION",
    )}
    require(required <= permissions, f"Missing permissions: {sorted(required - permissions)}")
    require(any("location" in service.get(ANDROID + "foregroundServiceType", "").split("|")
                and service.get(ANDROID + "exported") == "false" for service in app.findall("service")),
            "Missing private location foreground service.")


def check_elf(data, name):
    """Check the PT_LOAD segments of a 64-bit little-endian Android shared object."""
    require(data[:6] == b"\x7fELF\x02\x01", f"{name}: expected a 64-bit Android ELF.")
    offset, = struct.unpack_from("<Q", data, 32)
    size, count = struct.unpack_from("<HH", data, 54)
    require(size >= 56 and offset + count * size <= len(data), f"{name}: malformed ELF headers.")
    load_count = 0
    for i in range(count):
        kind, _, file_offset, address, _, _, _, alignment = struct.unpack_from("<IIQQQQQQ", data, offset + i * size)
        if kind != 1:
            continue
        load_count += 1
        require(alignment >= 16384 and alignment & (alignment - 1) == 0 and
                file_offset % 16384 == address % 16384, f"{name}: incompatible with 16 KB pages.")
    require(load_count, f"{name}: missing load segments.")


def run(*command):
    completed = subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace", timeout=180)
    require(completed.returncode == 0, f"Command failed: {command[0]} {command[1]}. Check the JDK and bundletool.")
    return completed.stdout


def inspect_bundle(bundle, tool, min_code):
    require(bundle.is_file() and tool.is_file(), "Provide a built AAB and the official bundletool JAR.")
    java = ("java", "-jar", str(tool))
    option = f"--bundle={bundle}"
    run(*java, "validate", option)
    check_manifest(run(*java, "dump", "manifest", option, "--module=base"), min_code)
    config = run(*java, "dump", "config", option)
    require("PAGE_ALIGNMENT_16K" in config, "Expected a 16 KB alignment request in the bundle configuration.")
    result = run("jarsigner", "-J-Duser.language=en", "-J-Duser.country=US", "-verify", str(bundle)).lower()
    require("jar verified." in result and "unsigned entries" not in result,
            "Expected a signed bundle with no unsigned entries.")
    with ZipFile(bundle) as archive:
        libs = [name for name in archive.namelist()
                if re.search(r"/lib/(arm64-v8a|x86_64)/[^/]+\.so$", name)]
        require(any("/arm64-v8a/libflutter.so" in name for name in libs), "Missing Flutter ARM64 library.")
        for name in libs:
            check_elf(archive.read(name), name)
    print(f"Bundle checks passed for {len(libs)} native 64-bit libraries.")
    print("Verify the upload certificate, Play signing fingerprints, generated APK alignment and real devices separately.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path)
    parser.add_argument("--bundletool", type=Path)
    parser.add_argument("--min-code", type=int, default=1)
    args = parser.parse_args()
    if bool(args.bundle) != bool(args.bundletool) or args.min_code < 1:
        parser.error("Provide both --bundle and --bundletool for AAB checks. --min-code must be positive.")
    try:
        check_firebase()
        print("Android and Dart Firebase configuration match. Verify Play signing fingerprints separately.")
        if args.bundle:
            inspect_bundle(args.bundle, args.bundletool, args.min_code)
        else:
            print("Configuration only. Provide --bundle and --bundletool to check a built release.")
    except (KeyError, TypeError, ValueError, OSError, struct.error, ElementTree.ParseError,
            BadZipFile, subprocess.TimeoutExpired) as error:
        print(f"Play checks failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
