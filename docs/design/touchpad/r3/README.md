# Touchpad r3 evidence (answers DesignGate r2, 2026-12-30)

Code: `a8cd5a0` (all fixes) + `e1a92c0` (key row ends before the Duo fold, from our own finish gate). All frames are **Release** simulator builds (`xcodebuild -configuration Release`, `build/ios-check`). Duo inner frames and Duo cover reconnecting frames are from `e1a92c0`; the rest from `a8cd5a0`, whose view code differs from `e1a92c0` only on the path that runs when a fold crosses the pad (the row's width). Pairing only to the dead address 192.0.2.1 (demo, three tabs). Turkish, light unless named. `-max` = Mac keyboard raised to its limit (saved lift 999, clamped).

## Fixes
| | Fix | Where |
|---|---|---|
| R-1 | The lift's limit comes from the pad's **measured** height (`onGeometryChange` → `padRest` = pad height + shown lift). Limit = min(200, padRest − 150): the pad keeps at least 150 pt. The saved lift is kept; the shown lift is clamped live, so fold, rotation and window size re-clamp it without losing the taller setting. | `TouchpadScreen.maxLift`, `appliedLift` |
| R-2 | `HostKeyboardView` background `ignoresSafeAreaEdges: []`. The dock draws the only background: bottom + sides on a phone (handle included), bottom only on iPad. Mac Screen's input view now paints its own background under the home indicator, and the terminal's keyboard fills its edge itself, so both look as before. | `MacKeyboardDock`, `TerminalKeyboardBridge`, `TerminalKeyboard` |
| R-3 | `DragGesture(minimumDistance: 1, coordinateSpace: .global)`; the start lift resets whenever the gesture ends in any way (`@GestureState dragging`). Hit area 40 pt, reaching 16 pt up into the free space above the visible 24 pt strip. | `MacKeyboardDock.handle` |
| R-4 | Duo inner frames below. The fold comes from `reservedRegions(kind: .division, options: .includeInactive)` (flat open reports it inactive). Pad text moves to the wider side; Click and Right Click sit either side of the fold; the key row (it scrolls) ends before it. | `TrackpadView.layoutSubviews`, `foldInsets` |
| R-5 | One modifier state: `TouchpadModifierLatch` (Core). Opening or closing the Mac keyboard clears the row's lit keys; clicks, the row's keys and shortcuts take the Mac keyboard's lit ⌘⌥⌃⇧ (`HostKeyboardModel.takeModifiers`, sticky ones clear). Closing the Mac keyboard clears its modifiers. | tests below |

Also: M-1 shortcuts now add lit modifiers; M-3 Mac keyboard dims when offline or without permission; M-4 "Sonra touchpad'e yeniden dokun."; M-5 VoiceOver reads the shown lift. Low-height permission/reconnecting text drops the icon and margins (E-4). At AX sizes the hint stops at AX2 and shrinks to fit; Settings' keyboard choice becomes one row each (the menu cut it to "Clau…vyesi").

## Evidence
| # | Files |
|---|---|
| E-1 | `duoinner-tr-light-idle-d3`, `-permission-d3`, `-reconnecting-d3`, `-mackeyboard-d3`, `-mackeyboard-max-d3` |
| E-2 | `duo-tr-light-mackeyboard(-max)-d1`, `ipad-tr-light-mackeyboard(-max)`, `iphone-tr-light-mackeyboard-max`, `se-tr-ax5-mackeyboard-max` (and `se-tr-light-mackeyboard-max`) |
| E-3 | `iphone-tr-light-handle-drag.mp4`: keyboard opens by the button (tab bar leaves), drag up starting 11 pt above the visible handle to the limit, drag back down to rest, keyboard closes. Keyboard top tracked frame by frame (20 fps): 0 reversals during the drags. |
| E-4 | `{se-tr-light,se-tr-ax5,duo-tr-light}-permission-mackeyboard(-max)`, `…-reconnecting-mackeyboard(-max)`, `iphone-tr-light-permission/reconnecting-mackeyboard(-max)`; landscape: `{iphone,se}-tr-light-landscape-permission(-mackeyboard)` |
| E-5 | `iphone-tr-light-ax5-settings-full`, `iphone-tr-light-ax5-settings-end` |
| E-6 | r2's dark frame stood 62 pt higher because the lift is saved and an AXe drag test (~60 pt) ran before it. Every "at rest" frame now sets lift 0 first: `iphone-tr-dark-mackeyboard` matches the light one. |
| E-7 | `iphone-tr-light-cmdlit-then-mackeyboard` (⌘ lit in the row, then the Mac keyboard opened: cleared in both). Tests: `RemoteInputTests.aLitRowModifierClearsWhenTheMacKeyboardOpens`, `RemoteInputTests.theMacKeyboardsLitModifiersReachAClick` (18/18 with the loopback suite). |
| E-8 | Release (see top). |
| E-9 | `skill-reviews.md` (r3 section). |

Not shown: Mac Screen and the terminal keyboard need a live Mac session; their change is the edge fill described under R-2 (code).
