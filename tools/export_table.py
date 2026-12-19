#!/usr/bin/env python3
"""Export the emulator's control table (layout + resolved MIDI numbers) as web/table.json for the Swift app.
One source of truth: MIX_ULTRA_EMULATOR/midimap.py resolves the numbers; the app only reads the result."""
import json, sys
from pathlib import Path
EMU = Path("~/Developer/MIX_ULTRA_EMULATOR").expanduser()
sys.path.insert(0, str(EMU))
import midimap  # noqa: E402

layout, midi = midimap.load()
out = {"name": layout["name"], "w": layout["w"], "h": layout["h"],
       "body": next(c for c in layout["controls"] if c["shape"] == "body"), "controls": []}
for c in layout["controls"]:
    if c["shape"] == "body":
        continue
    m = midi.get(c["id"], {})
    mm = {"known": bool(m.get("known"))}
    for k in ("source", "channel", "note_channel", "note", "cc", "lsb", "cc_ring"):
        if m.get(k) is not None:
            mm[k] = m[k]
    out["controls"].append({k: c[k] for k in ("id", "label", "shape", "x", "y", "w", "h")} | {"midi": mm})
dst = Path(__file__).resolve().parent.parent / "web" / "table.json"
dst.write_text(json.dumps(out, indent=1))
print("wrote", dst, len(out["controls"]), "controls,", sum(c["midi"]["known"] for c in out["controls"]), "known")
