# Queue bulk buttons (Send All / Remove All) — evidence for DesignGate

Code: Sources/ClaudeDeck/QueueStrip.swift (Mac), iOS/ClaudeDeckRemote/ConversationView.swift (queueList / queueBulkButtons), AppModel+Queue.swift (queueSendBlocker), PromptQueue.swift (.sendAll/.removeAll).

Mac (demo mode, real app build):
- mac-tr-light-wide.png, mac-tr-dark-wide.png: TR, one wide pane, 3 queued, session running.
- mac-tr-narrow-split.png (2 panes), mac-tr-narrow-3pane.png (3 panes, narrowest: buttons stack).
- mac-tr-remove-dialog.png: "Kuyruktaki 3 mesaj kaldırılsın mı?" / "Bu geri alınamaz." / Vazgeç / Tümünü Kaldır (destructive).
- mac-tr-prompt-on-screen.png: session waiting for permission: Send All and the row paperplanes off, the reason in their help text.
- mac-tr-one-message.png: 1 message: no bulk buttons.
- mac-en-wide.png: English.

iPhone 17 Pro (simulator, offline demo hook, no Mac paired):
- iphone-tr-light-3msg.png, iphone-tr-dark-3msg.png
- iphone-tr-blocked.png: prompt on screen: Send All off, "Önce ekrandaki soruyu yanıtla." under the header.
- iphone-tr-largest-text.png, iphone-tr-largest-text-dark.png: AX5 text: title, Send All, Remove All stacked.
- iphone-tr-remove-dialog.png: the confirmation (iOS 26 popover from the list).

iPhone Duo (open, inner display):
- duo-tr-open-a.png: landscape posture, sidebar + conversation.
- duo-tr-open-b.png: portrait posture (fold horizontal).

Checks: ui-finish-gate.md (HOLD, its 3 findings fixed in 0b822dd: 44 pt targets inside the labels, vertical fallback, dialog on the container); unslopovich-scan.md (0 hits in new code).

Not part of this change (pre-existing, seen in the shots): queue rows truncate to one line at AX5; Duo portrait sidebar wraps "Kararların" mid-word; the demo conversation shows a spinner (no transcript in the offline hook).
