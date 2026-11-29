Slyy Mailr 0.11.10

- Password changed elsewhere: Mailr no longer fails silently. The sidebar shows "Password rejected · Enter new password" (the status dot turns red) and a prompt asks for the new password; it is checked against the server, then mail syncs again. Push stops retrying the old password (which could lock the account).
- A message deleted on the server (e.g. by a server rule) now also leaves the reader, not just the list.
- Writer: switching between Preview and Write (⇧⌘P) no longer shifts the window under its title bar; the preview follows ⌘+ / ⌘−.
