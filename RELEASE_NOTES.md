Slyy Mailr 0.11.0 — code check (CRIE): 44 fixes

Meetings and calendar
- Meetings you organise from an alias work like ones from your main address (invitations sent, no "Declined" mail to yourself).
- Meeting replies and cancellations find their event on the server directly, instead of downloading years of calendar.
- Long-running repeating events (e.g. a daily series started years ago) show again and load faster.
- The event editor's guest field works like the writer's: ↑/↓ and Return/Tab pick a suggestion.

Mail
- Unread numbers and the app badge agree everywhere; marking read in a conversation no longer miscounts other folders.
- Switching or removing an account starts clean (the calendar no longer stays empty).
- Reader and message window share one header and body: same To/Cc line, SENT tag and subject everywhere.
- One action menu: right-click and the ⋮ menu offer the same actions, including Unsnooze; "Move to Trash" everywhere; Read/Unread and Flag labels match what they do for a selection.
- "Call" mails get your sender address and signature.
- Not Junk, restoring from Trash and refreshes need fewer server round-trips.
- Cached mail is cleared if the server renumbers a mailbox.
- Replies to "AW:", "SV:" or "Antw:" mails get "Re: …"; forwards always "Fwd: …".
- List rows show attachment, replied and flagged as the same small icons everywhere; "Move to" menus label folders the same way.

Speed
- Faster: date parsing (~2.8×), conversation grouping (~3.5×), message display (rendered once), calendar grids, network reading.
