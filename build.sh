#!/bin/sh
# DJControl Mix Ultra (app): built ONLY by GitHub Actions (.github/workflows/build.yml of the public repo
# DJCONTROL_MIX_ULTRA_APP; MANTRA_MANIFEST compile-on-github). Never run on the Mac: the Mac installs the release.
set -e
cd "$(dirname "$0")"
V=$(sed -n 's/^let VERSION = \([0-9]*\)/\1/p' app/App.swift)
NAME="DJControl Mix Ultra (app)"
APP="build/$NAME.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset
swiftc -O -swift-version 5 -parse-as-library -o "$APP/Contents/MacOS/$NAME" app/*.swift \
  -framework AppKit -framework WebKit -framework CoreMIDI
cp -R web "$APP/Contents/Resources/web"
for s in 16 32 128 256 512; do
  sips -z $s $s icon_1024.png --out "build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d icon_1024.png --out "build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$V/g" Info.plist > "$APP/Contents/Info.plist"
codesign --force -s "${SIGN:-Mantra Apps}" "$APP"
echo "built $APP (v$V)"
if [ "${NO_INSTALL:-0}" = "1" ]; then echo "not installed (NO_INSTALL=1)"; exit 0; fi
echo "This script does not install: the Mac installs the GitHub release (README, Install)."
