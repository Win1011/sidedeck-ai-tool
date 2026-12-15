#!/usr/bin/env bash
# Package build/SideDeck.app into build/SideDeck.dmg. Does not install or upload it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export SIDEDECK_BUILD_DIR="${SIDEDECK_BUILD_DIR:-$ROOT/build}"

case "$SIDEDECK_BUILD_DIR" in
  /Applications|/Applications/*)
    echo "Refusing to write into /Applications." >&2
    exit 2
    ;;
esac

"$ROOT/build.sh"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/sidedeck-dmg.XXXXXX")"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

cp -R "$SIDEDECK_BUILD_DIR/SideDeck.app" "$STAGE/SideDeck.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$SIDEDECK_BUILD_DIR/SideDeck.dmg"
diskutil image create from \
  --format UDZO \
  --volumeName "SideDeck" \
  "$STAGE" \
  "$SIDEDECK_BUILD_DIR/SideDeck.dmg"

echo "Wrote $SIDEDECK_BUILD_DIR/SideDeck.dmg"
