#!/bin/bash
# Builds the public browser version into build/site (~/src/utils/site_app).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# The repo pins its SDK with fvm; the system flutter is older.
sdk="$HOME/sdk/fvm/versions/3.50.2/bin"
if [ -d "$sdk" ]; then PATH="$sdk:$PATH"; fi
flutter pub get
flutter build web -t lib/main_site.dart --release --csp \
    --no-web-resources-cdn --no-source-maps --no-wasm-dry-run \
    --base-href "${SITE_BASE:-/apps/digital-wellbeing/}" \
    --dart-define=SITE_APP=true -o build/site
find build/site -name '*.map' -delete
