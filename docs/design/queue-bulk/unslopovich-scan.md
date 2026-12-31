# unslopovich scan — queue bulk buttons (2027-01-01)

Command: `node ~/.claude/skills/unslopovich/scripts/detect.js Sources/ClaudeDeck/QueueStrip.swift iOS/ClaudeDeckRemote/ConversationView.swift --platform mobile --json`

QueueStrip.swift (Mac): 0 hits.

ConversationView.swift (iPhone): 7 hits, none in the new code (queue header, Send All / Remove All, blocker text, Remove All dialog: lines 435-520).

| Rule | Line | Where | Verdict |
|---|---|---|---|
| fixed-text-size | 479 | queue row "…" menu icon (18 pt, 30x26 frame) | Pre-existing, not changed here. Icon glyph, not text; does not scale with Dynamic Type. Note for later. |
| fixed-text-size | 286, 321 | composer paperclip / send icons | Outside scope, pre-existing. |
| fixed-text-size | 1100 | terminal font builder | Terminal grid font, intended. |
| sparkle-icon | 248, 1172, 1214 | "Ask" agent action / agent badge | Outside scope; Ask an agent is an AI feature, sparkles name it. Pre-existing. |

New-code checks by hand: buttons are system text buttons (no tinted icon tiles), labels are verbs with the count in the dialog title, the destructive action is role .destructive with "This can't be undone.", the disabled Send All says why (blocker text under the header on iPhone, help tooltip on Mac), 44 pt hit areas inside the labels, header falls back to two/three rows at narrow widths and accessibility text sizes.

Not checked: performance (not profiled), VoiceOver read-out order on device.
