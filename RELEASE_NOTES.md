Slyy Mailr 0.13.1 — sent mail lands in Sent

- Sent mails (also sent drafts) are filed in the right Sent folder. On servers with several "sent" folders (mailcow: Sent, Gesendet, Gesendete Objekte, Sent Items) Mailr picked the alphabetically first one; it now uses "Sent", the one webmail and other apps use.
- If the copy can't be saved (mailbox full, folder missing), Mailr now says so instead of failing silently; the mail itself still goes out.
- The Sent list refreshes right after a mail goes out.
