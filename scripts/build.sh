#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=Tembr
ARCH="${ARCH:-$(uname -m)}"
swift build -c release --arch "$ARCH" --product "$NAME"
swift build -c release --product "${NAME}Icon"
BIN=$(swift build -c release --arch "$ARCH" --show-bin-path)
HOST_BIN=$(swift build -c release --show-bin-path)

APP="build/$NAME.app"
ICONSET=build/AppIcon.iconset
rm -rf "$APP" "$ICONSET"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/$NAME" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/sample/sample.m4a "$APP/Contents/Resources/"
cp -R Resources/models/SpeakerEmbedding.mlpackage "$APP/Contents/Resources/"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
cp -R Resources/zh-Hans.lproj "$APP/Contents/Resources/zh-Hant.lproj"
{ cat NOTICE; printf '\n'; cat LICENSE; } > "$APP/Contents/Resources/Licenses.txt"

PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(tr -d '[:space:]' < VERSION)" "$PLIST"
if [[ "${RELEASE:-}" != 1 ]]; then
  STAMP="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo local) @ $(git rev-parse --short HEAD 2>/dev/null || echo none)"
  [[ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]] && STAMP+="+"
  BASE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$PLIST")
  BASE_NAME=$(/usr/libexec/PlistBuddy -c "Print CFBundleName" "$PLIST")
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BASE_ID.dev" \
    -c "Set :CFBundleName $BASE_NAME Dev" -c "Set :CFBundleDisplayName $BASE_NAME Dev" \
    -c "Add :DevBuildStamp string $STAMP" "$PLIST"
  sed -i '' -E 's/^(CFBundle(Display)?Name = ")([^"]*)";/\1\3 Dev";/' \
    "$APP"/Contents/Resources/*.lproj/InfoPlist.strings
else
  /usr/libexec/PlistBuddy -c "Delete :NSLocalNetworkUsageDescription" "$PLIST"
  sed -i '' '/^NSLocalNetworkUsageDescription = /d' "$APP"/Contents/Resources/*.lproj/InfoPlist.strings
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
fi

ICON_FLAGS=()
[[ "${RELEASE:-}" == 1 ]] || ICON_FLAGS=(--dev)
"$HOST_BIN/${NAME}Icon" ${ICON_FLAGS[@]+"${ICON_FLAGS[@]}"} "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$PLIST")
LOCAL_IDENTITY="${LOCAL_SIGN_IDENTITY:-Tembr Local Signing}"
SIGN_FLAGS=(--options runtime --entitlements "Resources/$NAME.entitlements")
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  SIGNER="$SIGN_IDENTITY"
  SIGN_FLAGS+=(--sign "$SIGN_IDENTITY" --timestamp)
elif [[ "$LOCAL_IDENTITY" != - ]] && security find-identity -v -p codesigning 2>/dev/null | grep -qF -- "$LOCAL_IDENTITY"; then
  SIGNER="$LOCAL_IDENTITY"
  SIGN_FLAGS+=(--sign "$LOCAL_IDENTITY")
else
  if [[ -n "${LOCAL_SIGN_IDENTITY:-}" && "$LOCAL_IDENTITY" != - ]]; then
    echo "Note: no valid code-signing identity \"$LOCAL_IDENTITY\" in the keychain, signing ad hoc." >&2
  fi
  SIGNER="ad hoc"
  SIGN_FLAGS+=(--sign -)
  [[ "${RELEASE:-}" == 1 ]] || SIGN_FLAGS+=(--requirements "=designated => identifier \"$ID\"")
fi
codesign --force "${SIGN_FLAGS[@]}" "$APP" >/dev/null || {
  echo "codesign with \"$SIGNER\" failed. If Keychain Access asked about the key, allow codesign; LOCAL_SIGN_IDENTITY=- makes an ad hoc build." >&2
  exit 1
}
echo "Built $APP ($ID, signed by $SIGNER, hardened runtime)"
if [[ "$SIGNER" == "ad hoc" && "${RELEASE:-}" != 1 ]]; then
  echo "Note: any app signed as $ID can use the permissions of this ad hoc build (README › Signing)." >&2
fi
