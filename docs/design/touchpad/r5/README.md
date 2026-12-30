# Touchpad r5 evidence: DesignGate C-1 and ReleaseGate H-15 (2)

App code: `699085f6104aff1701a387d8a78f876dfa6e7745`. The only app change since r4 (`76f328c`) compiles `DebugHooks` out of device builds (`#if DEBUG || targetEnvironment(simulator)`); layout code is unchanged.
Build: Release, iOS Simulator, iPhone Duo (pool sim 86C03A4C), opened (`axe hinge set open`), inner display rotated to portrait (`axe rotate left`, 669×951 pt). Turkish, light, default text size. Paired only to the dead address 192.0.2.1.

## C-1: open Duo in portrait, system keyboard up
- `duoinner-port-systemkeyboard.png` (inner display, 3x) and `duoinner-port-systemkeyboard-band.png` (band 467.5–483.5 pt drawn in red).
- Measured (pixel scan, pt from the top of the inner display):
  - pad surface 90–506; pad hint text 429.7–440.7
  - click buttons ("Tıkla", "Sağ Tık") 517–569
  - key row 584–617.7
  - system keyboard from 639
  - rows 467.5–483.5, x 20–650: every pixel gray 243, the pad's surface only. No text, button or key row in the band.

## H-15 (2): Mac keyboard raised, then fold, open, rotate
- Script: lift set to the maximum (the fold limit, as in r4 `mackeyboard-max`), Mac keyboard up, then: hinge closed → hinge open → rotate right (landscape) → rotate left (portrait). 4 s per step.
- `foldrotate/inner.mp4`: one 30 fps recording of the inner display (37 s). Step times are in `foldrotate/steps.txt`. The inner display is blank while folded; the outer display could not be recorded in the same run (simctl stops a recording of a display that is inactive at its start), so the folded state is a still: `foldrotate/2-folded-d1.png`.
- Frames: `1-raised-portrait`, `2-folded` (outer display), `3-reopened`, `4-landscape`, `5-portrait-again`; side by side in `foldrotate/sheet.png`.
- Results:
  - Folded (outer display, landscape phone): pad, key row and Mac keyboard; the click buttons hide as designed for a landscape phone with a keyboard up (`squeezed`, unchanged since r1).
  - Reopened and back in portrait: both frames are pixel-identical to the starting frame (difference bbox empty at threshold 24). The keyboard stays up, the lift comes back to the same limit, and the pad ends at 486 pt, below the band.
  - Landscape: the keyboard stays up and crosses the vertical fold under the H-15 exception; the click buttons are split around the fold as in r4.

## DebugHooks out of store builds
Release builds of `699085f`, `CODE_SIGNING_ALLOWED=NO`:

| Binary | `DebugHooks` strings | `DebugHooks` symbols (nm) | `CLAUDEDECK_DEBUG` string |
|---|---|---|---|
| Release-iphoneos (device) | 0 | 0 | 0 |
| Release-iphonesimulator | 6 | 102 | 2 |

`inputs.txt` is 10 bytes, so Swift stores it as an immediate small string in the instructions rather than in the string table: `strings` finds it in neither binary, which proves nothing. The type, its symbols and the environment key it checks are the evidence. The same check runs on the archived IPA before upload.
