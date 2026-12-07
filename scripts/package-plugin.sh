#!/usr/bin/env bash
# Build the YTPlaylistPlugin framework with Xcode and assemble a
# YTPlaylistPlugin.gnoixplugin directory (manifest.json + framework),
# then zip it for installation into Gnoix (Documents/Plugins).
#
#   GNOIX_PATH=~/workspace/Gnoix ./scripts/package-plugin.sh
#
# GNOIX_PATH must point at a checkout of https://github.com/iSkyJIE/Gnoix
# containing a built GnoixPluginKit.framework (build the GnoixPluginKit
# target in the Gnoix Xcode project first:
#   xcodebuild -project Gnoix/Gnoix.xcodeproj -target GnoixPluginKit \
#     -destination "generic/platform=iOS" CODE_SIGNING_ALLOWED=NO build
# then point GNOIX_PATH at the directory containing the built framework).
# The plugin links against the host's GnoixPluginKit; it does NOT vendor a
# copy of the host code.
#
# Requires macOS + Xcode. Fails loudly on Linux / without xcodebuild.
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "error: 'xcodebuild' not found. This script needs macOS + Xcode." >&2
  echo "On Linux/macOS without Xcode you can still verify the pure-Swift core:" >&2
  echo "  ./scripts/build-core-linux.sh" >&2
  exit 1
fi

GNOIX_PATH="${GNOIX_PATH:-$HOME/workspace/Gnoix}"
if [[ ! -d "$GNOIX_PATH" ]]; then
  echo "error: GNOIX_PATH does not exist: $GNOIX_PATH" >&2
  echo "Clone the host repo first: git clone https://github.com/iSkyJIE/Gnoix \"\$GNOIX_PATH\"" >&2
  exit 1
fi
if [[ ! -d "$GNOIX_PATH/GnoixPluginKit.framework" && ! -d "$GNOIX_PATH/build/GnoixPluginKit.framework" ]]; then
  echo "warning: no GnoixPluginKit.framework found under \$GNOIX_PATH." >&2
  echo "Build the PluginKit scheme in the Gnoix Xcode project first, or set" >&2
  echo "GNOIX_PATH to the directory containing GnoixPluginKit.framework." >&2
fi

VERSION="$(python3 -c "import json; print(json.load(open('manifest.json'))['version'])")"
BUILD_DIR="$(pwd)/build"
PLUGIN_DIR="$BUILD_DIR/YTPlaylistPlugin.gnoixplugin"

rm -rf "$BUILD_DIR"
mkdir -p "$PLUGIN_DIR"

echo "==> Building YTPlaylistPlugin.framework (iOS, generic)..."
xcodebuild \
  -project YTPlaylistPlugin.xcodeproj \
  -scheme YTPlaylistPlugin \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  GNOIX_PATH="$GNOIX_PATH" \
  build

FRAMEWORK="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/YTPlaylistPlugin.framework"
if [[ ! -d "$FRAMEWORK" ]]; then
  echo "error: framework not produced at $FRAMEWORK" >&2
  exit 1
fi

echo "==> Assembling $PLUGIN_DIR ..."
cp -R "$FRAMEWORK" "$PLUGIN_DIR/"
cp manifest.json "$PLUGIN_DIR/"
# The framework's own Info.plist is the embedded-manifest source; make sure
# the GnoixPlugin* keys from GnoixPlugin-Info.plist are the ones shipped.
cp GnoixPlugin-Info.plist "$PLUGIN_DIR/YTPlaylistPlugin.framework/Info.plist"

# Sanity checks on the packaged plugin (fail loudly instead of shipping
# a broken .gnoixplugin).
python3 scripts/check-project.py
python3 -c "
import json, plistlib
m = json.load(open('$PLUGIN_DIR/manifest.json'))
assert m['id'] == 'ytplaylist' and m['entryClass'] == 'YTPlaylistPluginEntry', m
with open('$PLUGIN_DIR/YTPlaylistPlugin.framework/Info.plist', 'rb') as f:
    info = plistlib.load(f)
assert info['GnoixPluginID'] == 'ytplaylist', info
assert info['GnoixPluginEntryClass'] == 'YTPlaylistPluginEntry', info
print('packaged manifest + embedded Info.plist agree')
"

cd "$BUILD_DIR"
zip -qr "YTPlaylistPlugin-${VERSION}.gnoixplugin.zip" "YTPlaylistPlugin.gnoixplugin"

echo
echo "Done:"
echo "  $PLUGIN_DIR"
echo "  $BUILD_DIR/YTPlaylistPlugin-${VERSION}.gnoixplugin.zip"
echo
echo "Install: copy YTPlaylistPlugin.gnoixplugin into Gnoix Documents/Plugins"
echo "(Files app -> Gnoix -> Plugins, or via the host's plugin import),"
echo "then restart Gnoix. The host re-signs the plugin with its own"
echo "certificate on first load; a restart is required after install."
