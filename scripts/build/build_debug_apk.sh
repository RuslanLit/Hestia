#!/usr/bin/env bash
# Debug APK that knows its commit: the app reports "<version>+<hash>" to the
# server, so server.log shows which build each phone runs. Commit first; an
# uncommitted tree gets a "-dirty" suffix.
set -euo pipefail
cd "$(dirname "$0")/../.."
hash="$(git rev-parse --short HEAD)"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  hash="${hash}-dirty"
fi
flutter build apk --debug --dart-define=BUILD_HASH="$hash"
mkdir -p "$HOME/hestia-test"
cp build/app/outputs/flutter-apk/app-debug.apk "$HOME/hestia-test/hestia-debug.apk"
echo "$hash" > "$HOME/hestia-test/hestia-debug.apk.hash"
echo "built $hash -> $HOME/hestia-test/hestia-debug.apk"
