# UI finish gate: ClaudeDeck queue strip, Send All / Remove All (commit 75082cd)

Decision: **HOLD**

## Product lens
The user supervises several running agents. In this strip they decide which waiting messages reach the session: now (Send All / paperplane), later (default), or never (Remove All, rare and irreversible).

## Evidence
- Mac: `mac-tr-light-wide`, `mac-tr-split`, `mac-tr-narrow-3pane`, `mac-tr-remove-dialog`, `mac-tr-prompt-on-screen`, `mac-tr-one-message`, `mac-en-wide` (all .png, this folder).
- iPhone: code only (`iOS/ClaudeDeckRemote/ConversationView.swift:435-515`). No screenshots.
- `mac-tr-dark-wide.png` shows the light appearance, so dark mode has no evidence.
- Turkish strings for the new copy and blocker reasons are present in `Support/Localizable.xcstrings`.
- Not run: unslopovich scan, live tooltip, VoiceOver, keyboard focus.

## Required before PASS
1. **iPhone 44 pt targets are probably not real** (`ConversationView.swift:497-506`). `.frame(minHeight: 44)` and `.contentShape` are applied outside the `.borderless` button; that reserves layout space but does not normally enlarge the tap area. Move both into the label: `Button { } label: { Text("Send All").frame(minHeight: 44).contentShape(Rectangle()) }`. Verify by tapping near the top and bottom edges of each label.
2. **iPhone largest text** (`ConversationView.swift:441-451`). The fallback moves the buttons under the title but keeps them in one `HStack`. At accessibility sizes "Tümünü Gönder" and "Tümünü Kaldır" are unlikely to fit side by side on a phone width. Add a third `ViewThatFits` child that stacks them vertically, as the Mac does (`QueueStrip.swift:36-43`). Verify at AX5 on the narrowest iPhone.
3. **The remove question can outlive its button** (`QueueStrip.swift:105-113`, iOS `:502-514`). The dialog hangs on a button that exists only while count > 1, and its flag lives in the parent. If the queue drains to 1 while the question is open, the dialog loses its host and the flag may stay set, so the question could reappear unprompted at the next 2+. Reset the flag when count < 2, or attach the dialog to the strip container. The Mac flag should also reset on session change (`ContentView.swift:218` gives `QueueStrip` no `.id`). Verify: open the question, let one of 2 messages send, queue another. (Read from code, not reproduced.)
4. **Missing frames:** a real Mac dark capture; iPhone Turkish light and dark, largest text, remove question, prompt on screen, both unfolded Duo positions.

## Minor, not blocking
- Enabled and disabled bulk buttons differ only by two close greys in a caption font (`mac-tr-prompt-on-screen.png`, `mac-tr-narrow-3pane.png`). The reason is tooltip-only on Mac; confirm the tooltip actually appears on the disabled button.
- The remove dialog counts messages when it asks; `.removeAll` also removes any queued after that (iOS title keeps the old count).
- iPhone row menu target is 30x26 (`ConversationView.swift:477`), pre-existing; check it does not crowd the Remove All target once item 1 is fixed.
- Outside this change: "Waiting for You" is untranslated in the Turkish sidebar.

## Keep
- Button placement (queue header, beside +) and wording.
- One message shows no bulk buttons (`mac-tr-one-message.png`).
- Narrow behaviour: hint drops first (`mac-tr-split.png`), then buttons take a second row with no clipping at about 240 pt (`mac-tr-narrow-3pane.png`).
- Remove All asks with the count, destructive styling, "Bu geri alınamaz." (`mac-tr-remove-dialog.png`); Send All does not ask.
- Send All and every paperplane disable together when a prompt is on screen; `queueAction` enforces the same blocker (`AppModel+Queue.swift:54`).
- iPhone shows the blocker reason as visible text (`ConversationView.swift:453-455`).
- No template tells: native controls, no decoration.
