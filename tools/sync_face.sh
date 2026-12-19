#!/bin/sh
# One face, two shells: copy the web emulator's panel and vector face into the app bundle sources, then the table.
set -e
cd "$(dirname "$0")/.."
E=~/Developer/MIX_ULTRA_EMULATOR
cp "$E/panel.html" "$E/favicon.png" web/
cp "$E/face/face.svg" "$E/face/01.jpeg" "$E/face/03.jpeg" web/face/
python3 tools/export_table.py
