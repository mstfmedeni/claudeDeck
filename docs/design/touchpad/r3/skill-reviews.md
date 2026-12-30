# Touchpad r3: our own skill passes (E-9)

## ui-finish-gate-reviewer (agent, on the r3 frames and code at a8cd5a0)
First run: **HOLD**, 3 findings, all handled:
1. A key-row key (⌘W, with the keyboard open) sat on the Duo inner fold → `e1a92c0`: the row ends before the fold. Reshot `duoinner-*`.
2. ← and ↑ ran into the fold with the keyboard closed → same fix.
3. `duo-tr-light-reconnecting-mackeyboard(-max)-d1` showed the idle state (the capture lost the offline state) → recaptured; they show "Mac'e yeniden bağlanılıyor…", dimmed buttons and keyboard.

Kept as OK by the gate: pad ≥ ~150 pt at max lift (SE, Duo inner), ~163 pt Duo cover, more on iPad; no stray strips, holes or sidebar slab; permission and reconnecting text readable with the keyboard open (SE, SE AX5, landscape); no truncation at AX5; ⌘ cleared in `cmdlit-then-mackeyboard`.
It did not watch the recording; E-3 in README gives the frame-by-frame measure (0 reversals).

## unslopovich (review of the raised keyboard)
- No template tells: no ornamental gradients, badges or tinted cards; the only accent is the shield on the permission state and the lit keyboard button.
- The dark band under raised keys is the lift itself (largest on iPad, 200 pt cap): it reads as the keyboard's own surface, continuous with the keys, not a gap.
- Native fit: the handle is a system-like grabber, VoiceOver-adjustable ("Klavye yüksekliği", value in points, now the shown value).
- States: offline and no-permission dim the Mac keyboard as well as the buttons (M-3), so nothing looks live that isn't.
- Scan of `TouchpadScreen.swift`: no new hits.
