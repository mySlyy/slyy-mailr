Slyy Mailr 0.12.6 — clean-ups from code check 2

- Faster launch: the cached Inbox and the stored account are read once, the list grouped once.
- Writer: "New Message" title everywhere; Delete styled like Discard; ⇧⌘P hint only with a keyboard; ⌘K acts only on your own text, not the quote.
- Reader: "In address book" shows for addresses in any account's address book.
- Sending without a delay takes the same safe path as a delayed send (problems reported, mail kept).
- Leaner mail engine: one search path, one connection path, subjects and invites decoded once, less copying on the network.
