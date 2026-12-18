#!/bin/bash
set -euo pipefail

NAME="apple-messages-mcp"
APPLICATION="/System/Applications/Messages.app"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="$ROOT/dist/$NAME.mcpb"
rm -f "$OUT"

echo "==> Checking that Scripting Bridge is not used"
"$ROOT/scripts/check-no-scripting-bridge.sh"

echo "==> Building $NAME (arm64)"
swift build -c release

BINARY=".build/release/$NAME"
[ -f "$BINARY" ] || { echo "!! no release binary found" >&2; exit 1; }

ARCHS="$(lipo -archs "$BINARY")"
[ "$ARCHS" = "arm64" ] \
  || { echo "!! expected arm64 only, got: $ARCHS" >&2; exit 1; }

echo "==> Checking the embedded Info.plist survived linking"
otool -P "$BINARY" | grep -q "NSAppleEventsUsageDescription" \
  || { echo "!! Info.plist missing from $BINARY" >&2; exit 1; }
otool -P "$BINARY" | grep -q "NSDownloadsFolderUsageDescription" \
  || { echo "!! NSDownloadsFolderUsageDescription missing from $BINARY" >&2; exit 1; }

echo "==> Staging bundle"
STAGE="$ROOT/extension"
rm -rf "$STAGE/server"
mkdir -p "$STAGE/server"
cp "$BINARY" "$STAGE/server/$NAME"
chmod +x "$STAGE/server/$NAME"

echo "==> Preparing the icon"
"$ROOT/scripts/prepare-icon.sh" Resources/icon.png extension/icon.png "$APPLICATION"

IDENTITY="${MCPB_SIGN_IDENTITY:--}"
echo "==> Signing"

SIGN_ARGS=(--force --identifier "codes.eneko.$NAME" --sign "$IDENTITY" --entitlements "$ROOT/Resources/entitlements.plist")
if [ "${MCPB_HARDENED:-0}" = "1" ]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

codesign "${SIGN_ARGS[@]}" "$STAGE/server/$NAME"

echo "==> Checking the App Sandbox"
"$ROOT/scripts/check-sandbox.sh" "$STAGE/server/$NAME"
FLAGS=$(codesign -dv "$STAGE/server/$NAME" 2>&1 | grep -oE 'flags=[^ ]*' || true)
case "$FLAGS" in
  *linker-signed*) echo "!! still linker-signed ($FLAGS) — TCC will never prompt" >&2; exit 1 ;;
  *) echo "    $FLAGS" ;;
esac

otool -P "$STAGE/server/$NAME" | grep -q "NSAppleEventsUsageDescription" \
  || { echo "!! Info.plist lost during signing" >&2; exit 1; }

python3 -c "import json,sys; json.load(open('$STAGE/manifest.json'))" \
  || { echo "!! manifest.json is not valid JSON" >&2; exit 1; }

echo "==> Checking the tools"
"$ROOT/scripts/check-tools.sh" "$STAGE/server/$NAME" "$STAGE/manifest.json"

echo "==> Packing"
mkdir -p "$ROOT/dist"
( cd "$STAGE" && zip -qrX "$OUT" manifest.json icon.png server )

echo "==> Verifying the executable bit survived"
MODE=$(unzip -Z "$OUT" "server/$NAME" | awk 'NR==1 {print $1}')
case "$MODE" in
  *x*) echo "    mode $MODE — executable" ;;
  *)   echo "!! executable bit lost: $MODE" >&2; exit 1 ;;
esac

echo
echo "Built $OUT ($(du -h "$OUT" | cut -f1))"
echo "Install it by opening the file with Claude."
