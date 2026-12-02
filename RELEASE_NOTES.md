Slyy Mailr 0.13.0 — opening mail no longer waits

- Opening a mail has its own server connection: it no longer waits behind searches, syncs or the previous conversation. Clicking on cancels work nobody needs.
- Text first: the mail's text shows at once; attachments download when you click them (a small spinner on the chip). Large inline images follow a moment later.
- Conversation windows open at once and fill in message by message.
- Forward of a mail whose attachments aren't loaded yet fetches them first, so nothing is left out. Try again after a stall reconnects immediately.
