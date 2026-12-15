#!/usr/bin/env bash
# Build a local SideDeck.app. Does not replace /Applications/SideDeck.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${SIDEDECK_BUILD_DIR:-$ROOT/build}"

case "$OUT" in
  /Applications|/Applications/*)
    echo "Refusing to write into /Applications. Set SIDEDECK_BUILD_DIR to another folder." >&2
    exit 2
    ;;
esac

ARCH="$(uname -m)"
case "$ARCH" in
  arm64) TARGET="arm64-apple-macosx13.0" ;;
  x86_64) TARGET="x86_64-apple-macosx13.0" ;;
  *)
    echo "Unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

APP="$OUT/SideDeck.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/sidedeck-bridge"

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$ROOT" -maxdepth 1 -name '*.swift' | sort)

if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "No Swift sources in $ROOT" >&2
  exit 1
fi

swiftc -O -target "$TARGET" \
  -framework Cocoa -framework WebKit -framework QuartzCore \
  -lsqlite3 \
  -o "$APP/Contents/MacOS/SideDeck" \
  "${SOURCES[@]}"

cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/ui/index.html" "$ROOT/ui/settings.html" "$ROOT/ui/illustrated-icons.js" "$APP/Contents/Resources/"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/bridge/"* "$APP/Contents/Resources/sidedeck-bridge/"

# Ad-hoc signature so the local bundle can launch. This is not a Developer ID signature.
codesign --force --sign - "$APP"

echo "Built $APP"
echo "Version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")), minimum macOS $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")"
