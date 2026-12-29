# Touchpad (ClaudeDeckRemote iOS): skill reviews for DesignGate E-10 (r2)

Commit reviewed: `ab9589a`. Inputs: `iOS/ClaudeDeckRemote/TouchpadScreen.swift` (whole file), Touchpad tab wiring in
`iOS/ClaudeDeckRemote/Views.swift` (lines 248-249, 341, 395, 514, 725), the r2 shots in this folder
(Release build; iPhone 17 Pro sim unless the name says se/ipad/duo), and the DesignGate review
`DesignGate/docs/reviews/ClaudeDeckRemote-Touchpad-2026-12-30.md`.
Static review only: nothing was built, run or profiled for this file. Feel, latency and real Mac injection are not judged.

## B-1..B-5 status (read from code + shots at ab9589a)

| Item | Status | Evidence |
|---|---|---|
| B-1 TR VoiceOver labels | Fixed | Key row uses own keys `"Up Arrow"` (TouchpadScreen.swift:510) and `"Command Key"` (:500). Catalog `Support/Localizable.xcstrings`: "Up Arrow" → "Yukarı Ok", "Command Key" → "Komut tuşu". Old `Up` ("Çalışma süresi") and `Command` ("Komutlu") untouched. Not heard with VoiceOver. |
| B-2 contrast | Fixed (computed) | Hint `Color.primary.opacity(0.7)` (:245), permission text `opacity(0.8)` (:221), on `secondarySystemBackground`. Estimated light ≈ 8:1, dark ≈ 9:1 (alpha blend of black/white over #F2F2F7 / #1C1C1E). Shots `iphone-tr-light-idle`, `-permission` read clearly. Not pixel-measured. |
| B-3 pad jump / dead controls | Fixed | Status is an overlay on the pad with `allowsHitTesting(false)` (:163), faded via `.transition(.opacity)` + `.animation(..., value: locked/offline/touched)` (:164-166, :239, :250). Pad frame identical in `iphone-tr-light-idle` vs `-permission`. Buttons and key row `opacity(0.6)` when locked/offline (:176, :185), `.disabled(offline)`; pad stays live. Text ends "Sonra pede yeniden dokun." |
| B-4 44 pt key row | Fixed | Row `.frame(height: 44)` (:525); keys `frame(minHeight: 44)` + `contentShape` (:559-560); keyboard button 44×34 cap inside 44 pt frame + `contentShape` (:489-493). |
| B-5 drag keep-alive | Fixed (code) | `Timer` every 1.5 s sends `sender.add(.move(dx: 0, dy: 0))` while holding (:424-426), invalidated on end/cancel. `add` is not coalesced, and the Mac injector reschedules its 4 s release on every batch (`Sources/ClaudeDeck/RemoteInputInjector.swift:30-31`). Not run against a real Mac. |

## 1. unslopovich (review mode)

Checked: task path (move pointer, click, type a key without looking), truth of states, native fit, states, access,
specificity; detector `detect.js --platform mobile` on `TouchpadScreen.swift`. No `.unslopovich/chart.md` in the repo;
visit file not saved (task scope: this one file only).

Detector: **0 hits** (the r1 `fixed-text-size` hit at the key labels is gone).

Findings, ranked:
1. **Evidence gap (blocks the gate, not the code; see §3, five more se/duo/ipad shots have the same alert): `se-tr-light-mackeyboard.png` shows the iOS "Deck Would Like to Send You
   Notifications" alert over a greyed screen; no Mac keyboard is visible.** E-7 (375×667 with the Mac keyboard) is not
   actually evidenced. Re-shoot with notifications pre-granted (`simctl privacy grant` or dismiss first).
2. **E-1 only partly shown:** every iPhone shot has three tabs (Oturumlar, Mac Ekranı, Touchpad). DesignGate asked for all five
   tabs incl. Inbox and Portfolio. Those tabs are gated on Mac support, so the demo Mac hides them; either shoot against a Mac
   that reports them or state that in the request.
3. **Under the Mac keyboard a rounded grey shape still shows** at the bottom edge (`iphone-tr-light-mackeyboard`,
   `iphone-tr-dark-landscape-mackeyboard`). N-10 not addressed. Polish, but it is the first thing the eye catches in light mode.
4. **Landscape + Mac keyboard:** click buttons are hidden (good, E-6 resolved), the pad is left ≈ 90 pt high. Usable for
   short moves; tight. Acceptable.
5. AX5: permission text fits inside the pad (capped at accessibility2 + 0.6 scale); click-button labels grow to fill the
   buttons edge to edge ("Sağ Tık" nearly touches the sides). Not clipped in the shot; no action required.
6. Tells: none. No gradient, no card grid, no decorative icon tiles. The orange `lock.shield` is the only colour accent and
   is earned (permission state). Looks like a system utility, not a template.

Score (r2, from shots + code): Task path 4 · Truth 4 · Native fit 4 · States 3 (Not Connected / Update states not re-shot
here beyond `notconnected`/`reconnecting`) · Access 3 (not run with VoiceOver) · Specificity 4 → **22/24**.
Performance: not profiled.

**Verdict: Admitted (healthy screen).** Remaining items are evidence/polish, not slop.

## 2. design-review

Dimensions: hierarchy, contrast (computed), touch targets, states, motion/layout stability, typography, localisation.

Blocking
- None in the code. (Evidence gap in §1.1 still blocks the *request*.)

Important
- **Mac keyboard bottom fill (N-10).** What: dark keyboard fill stops at the safe area; the light background's rounded
  corner shows below it. Fix: extend the keyboard container's background with `.ignoresSafeArea(edges: .bottom)`.
- **Light mode Mac keyboard is fixed dark (E-11).** In `iphone-tr-light-mackeyboard` a black slab sits under a light UI.
  Defensible (it mirrors a physical Mac keyboard and the terminal uses the same view), but DesignGate must accept it
  explicitly; otherwise follow the colour scheme.
- **Key caps in light mode** are `secondarySystemBackground` on `systemBackground` (~1.1:1 boundary). Glyphs are dark and
  fine; the caps' edges are faint. Acceptable for iOS, worth a 1 pt `separator` stroke if DesignGate asks.
- **Turkish register (N-6):** hint uses informal imperatives ("Dokun: tıkla · basılı tut: sürükle", "dokun") while the
  click button says "Tıkla" next to "Sağ Tık". Consistent informal now in the touchpad strings; "Sol Tık" would still
  pair better with "Sağ Tık".

Polish
- ⌘Q now sits with a wider gap after ⌘W (landscape shot) – N-2 improved; a long-press would be safer.
- Shortcut closure sends `.key(key, modifiers: held)` (TouchpadScreen.swift:~181) and does not clear `modifiers`;
  check whether `held` already includes the lit ⌘⌥⌃⇧ (N-1 remainder for combo keys, not verified).

Strengths
- One large pad, fixed frame in every state; status lives inside it and fades.
- Disabled-looking controls now match reality (0.6 opacity, offline disables).
- Landscape keyboard layout drops the click buttons instead of crushing the pad.
- Same tint, bars and system type as the rest of the app.

**Verdict: PASS with notes** (no blocking craft defect; fix the evidence gap and N-10 first).

## 3. ui-finish-gate-reviewer (agent)

Agent run on the code path and this shot folder (read-only). **Decision: HOLD** (on evidence, not on B-1..B-5).
Ranked findings:
1. **Blocking evidence:** a notification permission alert covers `se-tr-light-mackeyboard`, `se-tr-light-permission`,
   `duo-tr-light-idle-d1`, `duo-tr-light-mackeyboard-d1`, `ipad-tr-light-idle`, `ipad-tr-light-permission`. SE width, the Duo
   fold band and iPad cannot be judged: E-5, E-7, E-9 unmet.
2. **Blocking evidence:** `iphone-tr-dark-reconnecting` is inconsistent (drag border, ⌘ lit, Mac keyboard up, keyboard button
   unlit, modifier row still shown although :499 hides it while typing). Stacked debug states (:134-143) or a real
   keyboard-state desync; the light reconnecting shot is clean. Reshoot from a clean state and confirm.
3. E-1/E-5: phone shots show three tabs, not five; neither iPad shot shows the Touchpad sidebar row (Views.swift:514 is
   gated on `supportsInput`; both iPad shots are not connected).
4. Code: `.disabled(offline)` on the whole key bar (:186) also disables the keyboard toggle and sticky modifiers, so an
   open keyboard cannot be hidden and a lit ⌘ cannot be cleared while offline. Keep those two live.
5. Verify: click-button labels have no type cap or scale factor (:253-265); "Sağ Tık" nearly fills its button at AX5;
   "Right Click" at AX5 or on SE may truncate. No frame shows it.
6. Non-blocking: N-10 grey shape under the Mac keyboard; permission text says "pede" while the screen is "Touchpad".
B-1..B-5: all fixed per the agent (same evidence as the table above; B-4/B-5 code only, VoiceOver not run).
Required before PASS: clean SE/Duo/iPad shots (connected), clean dark reconnecting reshoot, a five-tab phone shot,
fix or justify finding 4, English AX5 + SE AX5 frames for finding 5.

## Remaining real problems (summary)
1. Six se/duo/ipad shots are covered by the notification permission alert → E-5, E-7, E-9 not evidenced. Re-shoot.
1b. `iphone-tr-dark-reconnecting` shows contradictory keyboard/modifier state; reshoot clean (possible desync).
1c. Offline disables the keyboard toggle and modifiers (TouchpadScreen.swift:186); keep them live.
2. E-1 shows three tabs, not five (Inbox/Portfolio hidden by the demo Mac). Re-shoot or explain.
3. N-10 grey rounded shape under the Mac keyboard, portrait and landscape.
4. Not verified by running: VoiceOver reading of the new labels, drag keep-alive on a real Mac, Duo fold band (467.5–483.5 pt) measurement.
