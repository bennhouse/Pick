#!/bin/zsh
# Builds Pick with SwiftPM, assembles build/Pick.app, signs it, installs it in /Applications
# (replacing the copy there) and launches it.
#   scripts/build-app.sh               build, sign, install
#   NO_INSTALL=1 scripts/build-app.sh  only build/Pick.app
#
# Signing uses the local identity in signing/ (scripts/setup-signing.sh creates it), so macOS
# keeps folder and memory-card permissions across rebuilds. ADHOC=1 signs ad hoc instead.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f Resources/AppIcon.icns ]]; then
    swift scripts/make-icon.swift "$PWD/Resources/AppIcon.icns"
fi

swift build -c release
APP="build/Pick.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Pick "$APP/Contents/MacOS/Pick"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

ID="local.pick.Pick"
KC="$PWD/signing/pick.keychain-db"
if [[ "${ADHOC:-0}" == "1" ]]; then
    codesign --force --sign - --identifier "$ID" "$APP"
elif [[ -f "$KC" ]]; then
    security unlock-keychain -p pick "$KC"
    # codesign only finds identities in keychains on the search list: add ours for the duration.
    OLD=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
    security list-keychains -d user -s "${OLD[@]}" "$KC"
    codesign --force --keychain "$KC" --sign "Pick Local Signing" --identifier "$ID" "$APP" || STATUS=$?
    security list-keychains -d user -s "${OLD[@]}"
    [[ -z "${STATUS:-}" ]] || exit $STATUS
else
    echo "error: signing/pick.keychain-db not found. Run scripts/setup-signing.sh, or ADHOC=1." >&2
    exit 1
fi
codesign --verify --strict "$APP"

if [[ "${NO_INSTALL:-0}" != "1" ]]; then
    osascript -e 'tell application id "local.pick.Pick" to quit' 2>/dev/null || true
    # Wait for it to be gone: opening while it still quits fails with error -600.
    for _ in {1..50}; do pgrep -qf "/Applications/Pick.app/Contents/MacOS/Pick" || break; sleep 0.1; done
    rm -rf "/Applications/Pick.app"
    ditto "$APP" "/Applications/Pick.app"
    open "/Applications/Pick.app"
fi
