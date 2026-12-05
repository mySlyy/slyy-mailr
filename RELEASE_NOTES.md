Slyy Mailr 0.14.0 — ready for Slyy Haven

- New in the 0.14 line: Mailr speaks the Slyy Haven consumer contract (spec 003), the base for Ask Haven.
- Slyy Haven: Mailr now asks Slyy Haven for permission before it uses AI, and waits for your OK there. If you said no, it does not ask again too soon.
- Slyy Haven: the connection comes back by itself after Haven restarts. It no longer drops after 5 idle minutes. Settings shows when Slyy itself is not connected.
- Calendar: if the mails to attendees could not be sent after a save or delete, Mailr says so and offers "Send Again".
- Settings import: an account whose password cannot be stored in the Keychain is left out and listed, instead of being imported without its password.
- Servers without UIDPLUS: moving a message or saving a draft no longer risks removing other deleted mails in that folder.
- Calendars and contacts: your password is only sent to the server you set up (HTTPS, same host and port).
