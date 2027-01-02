#!/usr/bin/env bash
# Build the browser app from the exact Git commit deployed to Render.
# This is a deployment build only; no tests or analyzer are executed.
set -euo pipefail
cd "$(dirname "$0")/.."
pip install -r backend/requirements-pilot.txt
sdk="$(mktemp -d)"
trap 'rm -rf "$sdk"' EXIT
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true
git clone --depth 1 --branch 3.50.0 https://github.com/flutter/flutter.git "$sdk/flutter"
export PATH="$sdk/flutter/bin:$PATH"
(
  cd app
  flutter pub get
  flutter build web --release --no-pub --base-href /iphone/ --dart-define=AIRWAY_CLOUD_TEST=true
)
python backend/pilot_web.py pack app/build/web
