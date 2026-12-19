#!/usr/bin/env python3
"""Client for the DJControl Mix Ultra emulator API (127.0.0.1 only). Default port 8851 (web);
the app uses 8852 (same routes): --port 8852.

  mixultra_api.py controls                 list every control
  mixultra_api.py state                    lit controls + last MIDI messages
  mixultra_api.py press "A play" [ms]      tap a button (note_on, note_off after ms)
  mixultra_api.py down "A play" | up "A play"   hold / let go
  mixultra_api.py set "A volume" 100 [--ring]   knob/fader/wheel CC 0-127
  mixultra_api.py jog "A jog" 3            relative turn, negative = counter-clockwise
  mixultra_api.py light "A play" on|off    panel light only (no MIDI)
  mixultra_api.py deck A play|cue|sync|load|pad1..pad8|volume 90|jog -2 ...
  mixultra_api.py release_all              note_off for every held note
"""
import json
import sys
import urllib.error
import urllib.request


def call(port, method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("http://127.0.0.1:%d%s" % (port, path), data=data, method=method,
                                 headers={"Content-Type": "application/json"} if data else {})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def main(argv):
    port = 8851
    if "--port" in argv:
        i = argv.index("--port")
        port = int(argv[i + 1])
        del argv[i:i + 2]
    ring = "--ring" in argv
    argv = [a for a in argv if a != "--ring"]
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    c, a = argv[0], argv[1:]
    try:
        if c in ("controls", "state", "layout"):
            r = call(port, "GET", "/" + c)
        elif c == "press":
            b = {"id": a[0]}
            if len(a) > 1:
                b["hold_ms"] = int(a[1])
            r = call(port, "POST", "/press", b)
        elif c in ("down", "up"):
            r = call(port, "POST", "/" + c, {"id": a[0]})
        elif c == "set":
            r = call(port, "POST", "/set", {"id": a[0], "value": int(a[1]), "ring": ring})
        elif c == "jog":
            r = call(port, "POST", "/jog", {"id": a[0], "delta": int(a[1]), "ring": ring})
        elif c == "light":
            r = call(port, "POST", "/light", {"id": a[0], "on": a[1] == "on"})
        elif c == "deck":
            b = {"deck": a[0], "action": a[1]}
            if len(a) > 2:
                b["value"] = int(a[2])
            r = call(port, "POST", "/deck", b)
        elif c == "release_all":
            r = call(port, "POST", "/release_all", {})
        else:
            print("unknown command %r\n%s" % (c, __doc__))
            return 2
    except (IndexError, ValueError):
        print("bad arguments\n" + __doc__)
        return 2
    except urllib.error.URLError as e:
        print("no emulator on 127.0.0.1:%d (%s)" % (port, e.reason))
        return 3
    print(json.dumps(r[1], indent=1) if c in ("controls", "state", "layout") else json.dumps(r[1]))
    return 0 if r[0] == 200 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
