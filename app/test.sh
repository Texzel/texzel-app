#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

echo "📦 Ensuring dependencies and generated files are up to date..."
flutter pub get
dart run build_runner build --delete-conflicting-outputs

# The certificates of the TLS tests hold private keys, so they are made here and never committed.
[ -f test/fixtures/tls/a.pem ] || bash test/fixtures/tls/make_fixtures.sh > /dev/null

echo "🧪 Running unit tests..."
flutter test test/unit/ "$@"
