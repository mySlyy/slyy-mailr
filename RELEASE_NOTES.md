Slyy Mailr 0.12.15 — lighter on memory and CPU

- Long conversations no longer open one web view per mail: only the newest 3 unread unfold, only what is on screen is built, and conversation windows start with older mails folded. All mail views share one memory store.
- Push no longer triggers a full refresh on every server notice: notices are bundled, and the echoes of your own flag changes (read, flag, junk) only update flags.
- One push connection per account (switching accounts quickly could leave extra ones running), and reconnects back off properly after errors.
- Memory is freed when you leave a conversation; calendar connections are released; the address list is capped, indexed and saved less often; timers tick only while a countdown shows.
