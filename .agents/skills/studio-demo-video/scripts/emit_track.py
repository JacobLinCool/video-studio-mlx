#!/usr/bin/env python3
"""Append one interaction event to a scene's track JSON (array of events).

Both recorders call this so compose.py can derive zoom/ring effects:
  emit_track.py <track.json> <t> <type> <fx> <fy> <fw> <fh> [label]
  - t          : seconds from the start of THIS scene's recording
  - type       : click | focus | scroll | hover
  - fx fy fw fh: target rect in FOOTAGE pixels (after crop), the coord space
                 compose.py's effects use
  - label      : optional human label

Also exposes track_to_effects(track) -> an effects dict (zoom + ring per click),
used by compose.py when a scene points at a track instead of inline effects.
"""
import json, os, sys


def append(track_path, ev):
    data = []
    if os.path.exists(track_path):
        data = json.load(open(track_path))
    data.append(ev)
    json.dump(data, open(track_path, "w"), indent=2)


def track_to_effects(track, hold_pad=1.4, lead=0.3):
    """Default mapping: each click/focus -> a zoom + ring around its rect.
    The zoom holds from just before the event to hold_pad after; multiple events
    in one scene keep the last zoom (simple, predictable). Tune in the storyboard
    by replacing this with an explicit effects block."""
    rings, zoom = [], None
    for ev in track:
        if ev["type"] not in ("click", "focus"):
            continue
        rect = ev["rect"]; t = ev["t"]
        rings.append({"rect": rect, "t": [max(0, t - lead), t + hold_pad], "color": [96, 170, 255]})
        zoom = {"rect": rect, "scale": 1.8,
                "t": [max(0, t - lead - 0.3), max(0.1, t - lead), t + hold_pad, t + hold_pad + 0.6]}
    eff = {}
    if zoom:
        eff["zoom"] = zoom
    if rings:
        eff["rings"] = rings
    return eff


def main():
    a = sys.argv
    if len(a) < 8:
        sys.exit(__doc__)
    ev = {"t": round(float(a[2]), 3), "type": a[3],
          "rect": [int(float(a[4])), int(float(a[5])), int(float(a[6])), int(float(a[7]))]}
    if len(a) > 8:
        ev["label"] = a[8]
    append(a[1], ev)


if __name__ == "__main__":
    main()
