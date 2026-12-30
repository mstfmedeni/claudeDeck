# Touchpad r4 evidence (DesignGate r3: S-1, S-2; ReleaseGate H-15 key check)

All files come from one Release simulator build of `76f328c` (no app-code change after it).
Pairing was only to the dead address 192.0.2.1; the pad runs in preview mode (no Mac).

## S-1: open iPhone Duo held in portrait
Inner display 669 x 951 pt, fold band y 467.5-483.5 pt (pixel rows 1402-1451 at 3x).

Fix (`TouchpadScreen.swift`):
- `TrackpadView.layoutSubviews` asks the window (not the pad) for division regions, so a fold
  above or below the pad is seen. A vertical region stays the x range it was; a horizontal one is
  reported as a y range in the window space (`foldAcross`).
- `maxLift`: with a fold across the screen above the click buttons, the lift stops where the
  buttons' top meets the fold's lower edge (`padTop + padRest + 10 - fold.maxY`).
- `foldInsets`: the pad's text keeps to the taller half of the pad when the fold crosses it.

| Frame | State | Measured (pt) |
|---|---|---|
| `duoinner-port-idle.png` | keyboard closed | hint 430-440, buttons below 740 |
| `duoinner-port-permission.png` | permission | text in the top half |
| `duoinner-port-reconnecting.png` | reconnecting | text in the top half |
| `duoinner-port-mackeyboard.png` | Mac keyboard at rest | pad ends 532, buttons 542-594 |
| `duoinner-port-mackeyboard-lift30.png` | lift 30 | pad ends 502, buttons 512-564 |
| `duoinner-port-mackeyboard-lift60.png` | lift 60 asked, clamped | pad ends 486, buttons 496-548 |
| `duoinner-port-mackeyboard-max.png` | lift 999 asked, clamped | same as above: the limit |
| `duoinner-port-fold-band-sheet.png` | all seven, band in red | |

Scan of the band rows: no text pixel, button or key row in any frame. Only the pad's own surface
crosses the band. In portrait the Mac keyboard starts below 590 pt, so no key meets the band.

Landscape frames from the same build (vertical fold, unchanged behaviour):
`duoinner-land-idle.png`, `duoinner-land-mackeyboard.png`, `duoinner-land-mackeyboard-max.png`.

## S-2: keyboard button stays in its row
Fix: the key row has `.geometryGroup()`, so the scrolling keys and the keyboard button move as one
piece. Before, the scrolling keys jumped to their new place while the button slid behind them.
The button is one view; its fill animates and the symbol uses `.contentTransition(.symbolEffect(.replace))`.

`iphone-tr-light-keyboard-open-close-60fps.mp4` (iPhone 17 Pro, 60 fps, recorded with the button tapped through AXe):
- open 2.55-2.82 s, close 5.22-5.45 s, open 7.48-7.75 s, close 9.68-9.93 s.
- The ⌘⌥⌃⇧/esc/tab/delete keys fade in or out within the row (the Mac keyboard has its own).

## ReleaseGate H-15: keys across the fold (inner display, landscape)
Keys whose frames cross the band x 467.5-483.5: `7`, `u`, `j`, `n`, and the space bar.
`keys/duoinner-land-foldkeys.txt` lists each tap (AXe, inner-display points) and the input the
touchpad sent (debug log `tmp/debug/inputs.txt`, added in `76f328c`). For each row: one tap left of the band (x 465, the
neighbouring key, or the crossing key where it starts there), one inside it (x 474) and one right of it (x 486):

| Row y | x 465 | x 474 | x 486 |
|---|---|---|---|
| 411 | 6 | 7 | 7 |
| 456 | y | u | u |
| 501 | h | j | j |
| 546 | n (key starts at 467) | n | n |
| 591 | space | space | space |

All 15 characters are the expected ones. `keys/duoinner-land-foldkeys.mp4` is the recording;
`-before.png` / `-after.png` are the frames around it. Click buttons and the key row are outside
the band in every frame above.

## Notes and gaps
- `7`, `u` and `j` start inside the band (x 469-472), so no part of them lies left of it; their
  x 465 taps land on the neighbouring key, which is the correct result there.
- The lift limit in portrait is about 45 pt, so `lift30` is the only frame between rest and the limit.
- Not shown: the open Duo in portrait with the system keyboard. The fold limit governs only the
  Mac keyboard's lift.
- In the recording the whole layout first moves about 45-50 pt as the tab bar hides or shows, and
  then settles. This tab bar movement predates this change and is untouched by it.
- Own finish gate (ui-finish-gate-reviewer) on `76f328c`, S-1 and S-2 only: PASS.
- unslopovich scan of the diff: no new fixed sizes, colours or template patterns. The only new
  view code is the button's fill, symbol transition and `.geometryGroup()`.
