#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=Tembr
VERSION=$(tr -d '[:space:]' < VERSION)
RELEASE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" Resources/Info.plist)

notarize() {
  [[ -n "${SIGN_IDENTITY:-}" ]] || return 0
  local auth=(--keychain-profile "${NOTARY_PROFILE:-}")
  [[ -n "${NOTARY_PROFILE:-}" ]] || auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  xcrun notarytool submit "$1" "${auth[@]}" --wait --timeout 2h --output-format json > build/notary.json
  grep -q '"status" *: *"Accepted"' build/notary.json || {
    cat build/notary.json >&2
    local id; id=$(sed -nE 's/.*"id" *: *"([^"]+)".*/\1/p' build/notary.json)
    [[ -n "$id" ]] && xcrun notarytool log "$id" "${auth[@]}" >&2
    exit 1
  }
}
check_signature() {
  local app="$1" details entitlements requirement
  codesign --verify --strict --deep --verbose=2 "$app"
  details=$(codesign -dvv "$app" 2>&1)
  [[ "$details" =~ flags=0x[0-9a-f]+\([^\)]*runtime ]] || { echo "$app is not signed with the hardened runtime" >&2; exit 1; }
  entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null)
  [[ "$entitlements" == *com.apple.security.device.audio-input* ]] || { echo "$app lacks the microphone entitlement" >&2; exit 1; }
  requirement=$(codesign -d -r- "$app" 2>&1 | sed -nE 's/^(# )?designated => //p')
  if [[ -z "$requirement" || "$requirement" =~ ^identifier\ \"[^\"]+\"$ ]]; then
    echo "$app has a designated requirement any copy can meet: ${requirement:-none}" >&2
    exit 1
  fi
  echo "$app: hardened runtime, designated requirement $requirement"
}

check_gatekeeper() {
  if spctl --assess --type execute --verbose=2 "$1"; then return 0; fi
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "Gatekeeper rejects $1 although it is signed with $SIGN_IDENTITY" >&2
    exit 1
  fi
  echo "Gatekeeper rejects $1, as expected without Developer ID and notarization."
}

ARCHS="${ARCH:-arm64 x86_64}"
rm -f "build/$NAME"-*.zip "build/$NAME"-*.dmg build/checksums.txt
rm -rf build/dmg && mkdir -p build/dmg

for A in $ARCHS; do
  if [[ "$A" == "x86_64" ]]; then
    SUFFIX="macOS-Intel"
  else
    SUFFIX="macOS-AppleSilicon"
  fi
  FILE="$NAME-$VERSION-$SUFFIX"

  ARCH="$A" RELEASE=1 scripts/build.sh
  APP="build/$NAME.app"
  ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Contents/Info.plist")
  [[ "$ID" == "$RELEASE_ID" ]] || { echo "Not a release build: $ID" >&2; exit 1; }
  check_signature "$APP"

  ditto -c -k --keepParent "$APP" "build/$FILE.zip"
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    notarize "build/$FILE.zip"
    xcrun stapler staple -q "$APP"
    rm "build/$FILE.zip" && ditto -c -k --keepParent "$APP" "build/$FILE.zip"
  fi
  check_gatekeeper "$APP"

  if [[ ! -f build/dmg/background.tiff ]]; then
    RENDER_BIN="$APP/Contents/MacOS/$NAME"
    if [[ "$A" != "$(uname -m)" ]]; then
      swift build -c release --product "$NAME"
      RENDER_BIN="$(swift build -c release --show-bin-path)/$NAME"
    fi
    NOTARIZED=$([[ -n "${SIGN_IDENTITY:-}" ]] && echo 1 || echo 0)
    TEMBR_NOTARIZED=$NOTARIZED "$RENDER_BIN" --render-dmg-background build/dmg/background.png 1
    TEMBR_NOTARIZED=$NOTARIZED "$RENDER_BIN" --render-dmg-background build/dmg/background@2x.png 2
    tiffutil -cathidpicheck build/dmg/background.png build/dmg/background@2x.png -out build/dmg/background.tiff 2>/dev/null
  fi

  STAGE=build/dmg/stage
  MOUNT=build/dmg/mount
  rm -rf "$STAGE" "$MOUNT" build/dmg/rw.dmg
  mkdir -p "$STAGE/.background" "$MOUNT"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  cp build/dmg/background.tiff "$STAGE/.background/background.tiff"
  [[ -f Resources/dmg/DS_Store ]] && cp Resources/dmg/DS_Store "$STAGE/.DS_Store"
  cp "$APP/Contents/Resources/AppIcon.icns" "$STAGE/.VolumeIcon.icns"
  hdiutil create -quiet -srcfolder "$STAGE" -volname "$NAME" -fs HFS+ -format UDRW -ov build/dmg/rw.dmg
  hdiutil attach -quiet -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT" build/dmg/rw.dmg
  SetFile -a C "$MOUNT" 2>/dev/null || true
  rm -rf "$MOUNT/.fseventsd"
  hdiutil detach -quiet "$MOUNT"
  hdiutil convert -quiet build/dmg/rw.dmg -format UDZO -imagekey zlib-level=9 -ov -o "build/$FILE.dmg"
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "build/$FILE.dmg"
    notarize "build/$FILE.dmg"
    xcrun stapler staple -q "build/$FILE.dmg"
    codesign --verify --strict --verbose=2 "build/$FILE.dmg"
  fi
  rm -rf "$STAGE" "$MOUNT" build/dmg/rw.dmg
done

rm -f build/notary.json
(cd build && shasum -a 256 "$NAME"-*.dmg > checksums.txt)
echo "Packaged:"
ls -1 "build/$NAME"-*.dmg "build/$NAME"-*.zip build/checksums.txt
