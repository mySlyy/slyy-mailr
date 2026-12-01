# Settings transfer: export on one device, import on another

Status: v1 built in Mailr 0.12.18 (backlog #200: done on the Mac, built on iPhone/iPad, import only). See "Built in v1" below.

> **Owner decisions (1 Dec 2026), these override the recommendations below where they differ:**
> 1. **Passwords are included, for now in clear text.** Light encryption comes later. The file is therefore sensitive: the export screen and the file name say "contains passwords", the file is written with owner-only permissions (0600), and the import offers to move the file to the Trash after a successful import. The section 3 design (passphrase, AES-GCM) is kept as the future step.
> 2. **No snoozes and no mail payload in the file.** All mail comes from the server. Local lists that are not mail (image senders, not-junk senders, recent recipients) stay as described.
> 3. **iCloud Keychain sync for passwords: yes, but not in v1.**
> 4. **Accounts whose connection test failed are kept**, shown red with a Fix link.
> 5. **Export on iPhone/iPad: later.** v1 exports on the Mac only; iPhone/iPad can import.

## Built in v1 (0.12.18) and deferred

**Built.**
- SlyyMailKit `SettingsTransfer` (Account/SettingsTransfer.swift): `format` "slyy-mailr-settings" (the draft name
  "ai.slyy.mailr.settings" is accepted when reading), integer `version` 1, `exportedAt`, `appVersion`, `platform`, and the
  unsealed `payload` of §4 (`accounts`, `defaultAccount`, `preferences`, `local`, `secrets.passwords` in clear text).
  Unknown keys are ignored; unknown or mistyped `preferences` keys are counted ("n settings from a newer version were
  skipped"); a newer `version` is refused with the update hint; files over 5 MB are refused; `migrate` is the hook for
  older versions (none yet). `SettingsMerge.merge` is the pure merge of §6 (match by address, case-insensitive; Keep mine
  by default, Replace keeps the local id; an id clash gets a new id; a missing colour becomes the one shown on the other
  device; empty device: file order and default account).
- SlyyMailKit `AccountCheck` (Account/AccountCheck.swift): IMAP login + capabilities (amber without IDLE), SMTP AUTH +
  QUIT (no mail), CalDAV calendars, CardDAV address books; 15 s per check, all accounts at once; replaceable probes for
  tests. Contacts that cannot be found are amber, not red (CardDAV is only guessed on the calendar host); a refused
  password is red.
- App: UTType `ai.slyy.mailr.settings` / `.slyysettings` exported and declared as a document type on both platforms
  (project.yml); `.onOpenURL` opens the import sheet for such files. Mac: File ▸ Import Settings… / Export Settings…,
  Settings → Accounts → Export settings… (sheet with the accounts, preferences, list counts, a recent-recipients
  checkbox and the password warning; Save panel, default name "Slyy Mailr settings <date> (contains passwords)",
  written 0600). Mac and iOS: "Import settings…" on the first-run screen, the import preview (checkbox per account,
  Keep mine / Replace), Import and test, the checklist with Fix (switches to the account and opens Settings on
  Account, Servers or Calendar Server), "Move the file to the Trash" (iOS: "Delete the file"), Done shows the
  account and starts its sync. Settings → Accounts → Test connections shows the same checklist.
- `switchAccount` on an account without a password opens the password prompt ("Password needed") instead of the
  "remove and add again" error.

**Deferred (owner decisions, or later).** Passphrase sealing (§3 stays the plan), iCloud Keychain, export on
iPhone/iPad, snoozes, the Slyy Haven row of the checklist, "Test again" for the red rows only (it reruns all),
a separate password step for files without passwords (the prompt opens when the account is shown), and an Import
button in Settings → Accounts (import starts from the file, the setup screen or the File menu).

## 1. Goal and non-goals

**Goal.** A user who has Mailr set up on one device gets the same accounts and settings on a new Mac, iPhone or iPad
in a few clicks: export one file, open it on the new device, type one passphrase, and see every account's servers
tested green/red before the first sync starts.

**Non-goals.**
- No mail or data migration. Mail, folders, Drafts, Sent, calendars, tasks (follow-ups are VTODOs) and address-book
  contacts live on the IMAP/CalDAV/CardDAV servers; the new device syncs them as after a normal sign-in.
- No cloud service of ours, no account, no relay: the owner wants no paid services. The file is moved by the user.
- No live sync between devices (that is backlog #10, iCloud key-value store; independent of this).
- Not a replacement for macOS Migration Assistant / iPhone restore, which already carry the app's preferences
  (and, for encrypted iPhone backups and Migration Assistant, its Keychain items) when the whole device is migrated.
  This is for a clean new device, a second device, or a reinstall.

## 2. What exists today and what is exported

Facts from the code (Mailr 0.12.15):

- **Accounts**: `UserDefaults` key `accounts.v1` = JSON array of `AccountSettings` (Packages/SlyyMailKit/…/Account/
  AccountSettings.swift); list order is the switcher order (⌃⌘1…9). Shown account: key `activeAccount` (UUID).
- **Passwords**: Keychain generic passwords, service `ai.slyy.mailr`, account = account UUID, accessibility
  `kSecAttrAccessibleAfterFirstUnlock` (App/Sources/Support/Keychain.swift). **Not synchronizable**: no
  `kSecAttrSynchronizable`, no `kSecUseDataProtectionKeychain`, no `keychain-access-groups` entitlement. So iCloud
  Keychain does not carry them today.
- **OAuth**: `AuthMethod.oauth` exists in the model, but the app wires no token source; no tokens are stored.
- **App preferences**: `AppModel` properties stored in `UserDefaults` (see table) plus `@AppStorage("notifyNewMail")`
  (Settings → Reading and Writing) and `@AppStorage("phoneCalendarMode")` (iPhone calendar view).
- **Local lists**: `imageSenders`, `notJunkSenders` (lower-cased addresses); snoozes per account in
  `snoozes.v1.<account UUID>` (SnoozeStore, keyed by Message-ID or folder#UID, with a local notification each);
  recent recipients for autocomplete in Application Support `contacts.json` + `contacts-seen.json` (ContactsStore,
  up to 5000 addresses).
- **Device state**: `notify.lastUID.<UUID>` (MailNotifier), `cleanup.lastSummary` (Mac installer cleanup), the
  message cache (MessageCache), the crash journal `Unsent/*.json` (DraftJournal, also holds Send Later mails).
  `hiddenCalendars` (single calendars switched off) is memory-only, not stored.
- **Haven**: no setting. The socket is `haven.sock` in the `<Team ID>.ai.slyy` app-group container;
  `HAVEN_SOCKET` is an environment override for development/tests only (HavenClient.defaultSocketPath). Mac only.
- **Updates (Mac)**: Sparkle keeps "check automatically" / "install automatically" in its own defaults
  (AppUpdater); feed and key come from Info.plist.
- **Existing verification**: `MailService.verify(_:password:)` = IMAP connect + login + logout, then SMTP connect +
  AUTH + QUIT (no mail sent). Used by `addAccount` / `updateAccount`. It does **not** check IDLE or DAV.
  `IMAPClient.capabilities` / `has(_:)` are read on connect. `CalDAVClient.discover()/calendars()`,
  `CardDAVClient.discover()/addressBooks()` exist (CardDAV is found on the CalDAV host). `SignInError.explain` and
  `appPasswordProvider` turn failures into plain sentences. Haven has "Check again" (`connectHaven`).

| Setting | Source | Exported? | Why |
|---|---|---|---|
| Accounts: email, display name, username, IMAP/SMTP host·port·security, CalDAV URL, Jitsi URL, signature, aliases (name, email, signature), default sender, auth method, booking link, label, colour | `accounts.v1` (`AccountSettings`) | **Yes**, all fields, in list order | The whole point; same encoding as storage |
| Shown/default account | `activeAccount` | Yes (as `defaultAccount`) | New device opens on the same account |
| Passwords / Gmail app passwords | Keychain | **Sealed only** (§3) | Secret |
| Group by conversation | `threaded` | Yes | User taste |
| Mail text size | `bodyZoom` | Yes | User taste |
| Write my text in colour / reply colour | `blueReplies`, `replyColor` | Yes | User taste |
| Auto-save | `autoSave` | Yes | User taste |
| Send delay | `sendDelay` | Yes | User taste |
| Notify about new mail | `notifyNewMail` | Yes | User taste (iOS still asks for permission) |
| Calendar accounts switched off | `hiddenCalendarAccounts` | Yes, ids remapped | Cheap; per account |
| Contacts account filter | `contactsAccountFilter` | No | A view filter |
| iPhone calendar view | `phoneCalendarMode` | No | Layout per device |
| Images from these senders | `imageSenders` | Yes | Local-only, small, useful |
| Not-junk senders | `notJunkSenders` | Yes | Local-only; drives "rescue from Junk" |
| Recent recipients (autocomplete) | `contacts.json`, `contacts-seen.json` | **Sealed only**, toggle, default on | Local-only; up to 5000 third-party addresses |
| Snoozes | `snoozes.v1.<UUID>` | Toggle, default **off** (Q2) | Short-lived; both devices would remind |
| Send Later / unsent drafts | `Unsent/*.json` | No | Would send twice; drafts are on the server |
| Message cache, notifier UIDs, cleanup summary | various | No | Device state, rebuilt |
| Haven socket | app group | No | Nothing to export; tested only |
| Sparkle update toggles | Sparkle defaults | No | Mac-only, defaults are on |

## 3. Secrets

Options:
- **(a) Not exported.** Import asks for each account's password. Safest file, but N password prompts and Gmail users
  must find or create an app password again: not "a few clicks".
- **(b) Sealed with a passphrase** typed on both devices. One prompt for all accounts.
- **(c) iCloud Keychain.** Free, no file secret, but only for the same Apple ID with iCloud Keychain on, and today's
  items are not synchronizable. It needs `kSecAttrSynchronizable = true`, on macOS also
  `kSecUseDataProtectionKeychain` plus a keychain access group, and a one-time migration of existing items. It changes
  behaviour for every user (a password change or account removal then propagates to all devices), so it is a
  separate decision (Q3), not part of v1.

**Recommendation: (b) by default, (a) as the fallback** ("Export without passwords": the file has no sealed part and
import asks per account).

**Sealing (v1 parameters).** When a passphrase is set the **whole payload** is sealed, not only the passwords:
otherwise someone could edit a plaintext server host in the file and the new device would send the decrypted password
to that host during the test.
- KDF: PBKDF2-HMAC-SHA256 (`CCKeyDerivationPBKDF`, CommonCrypto; CryptoKit has no password KDF; HKDF alone is unfit for
  passphrases), **600 000** iterations, 16-byte random salt, 32-byte key. Iterations and salt are stored in the file so
  later versions can raise them. About 0.3–0.6 s on a current iPhone.
- Cipher: AES-256-GCM (CryptoKit `AES.GCM`), 12-byte random nonce, 16-byte tag; AAD = the UTF-8 bytes of
  `format|version|exportedAt`. A wrong passphrase or any change to the file fails authentication: "This passphrase
  does not open the file" (no hint which; unlimited retries, it is offline anyway).
- Passphrase: at least 8 characters; a hint below 12 ("longer is safer: the file may travel by mail"). Never stored,
  never in the file.
- Export compliance: iOS ships `ITSAppUsesNonExemptEncryption: false`. Encrypting the user's own data with Apple's OS
  crypto is expected to stay exempt; confirm once before the iOS release.

## 4. File format

- Name: `Slyy Mailr settings 2026-12-01.slyysettings` (date of export).
- UTType: exported `ai.slyy.mailr.settings`, conforms to `public.data`, extension `slyysettings`, MIME
  `application/vnd.slyy.mailr-settings+json`. Both Info.plists get `UTExportedTypeDeclarations` and
  `CFBundleDocumentTypes` (role Editor, `LSHandlerRank` Owner); iOS also `LSSupportsOpeningDocumentsInPlace: NO`
  (the file is copied in). Double-click (Mac), AirDrop "Open in Slyy Mailr" and Files (iOS) all arrive via the
  existing `.onOpenURL` in SlyyMailApp, which today handles only `mailto`.
- UTF-8 JSON, sorted keys, written with file protection (`.completeFileProtectionUntilFirstUserAuthentication` on iOS,
  like DraftJournal) and mode 0600 on the Mac.

```json
{
  "format": "ai.slyy.mailr.settings",
  "version": 1,
  "exportedAt": "2026-12-01T10:15:00Z",
  "appVersion": "0.13.0 (812)",
  "platform": "macOS",
  "sealed": { "kdf": "pbkdf2-sha256", "iterations": 600000, "salt": "<b64 16>",
              "cipher": "aes-256-gcm", "nonce": "<b64 12>", "ciphertext": "<b64, tag appended>" }
}
```

The plaintext inside `sealed` (or, unsealed, the same object at top level under `payload`):

```json
{
  "accounts": [ /* AccountSettings exactly as in accounts.v1, in list order */ ],
  "defaultAccount": "<UUID>",
  "preferences": { "threaded": true, "bodyZoom": 1.0, "blueReplies": true, "replyColor": "#2B3BFF",
                   "autoSave": true, "sendDelay": 10, "notifyNewMail": true,
                   "hiddenCalendarAccounts": ["<UUID>"] },
  "local": { "imageSenders": ["…"], "notJunkSenders": ["…"],
             "recentRecipients": [{"name": "…", "address": "…"}],   /* sealed files only */
             "snoozes": { "<account UUID>": [ /* SnoozeEntry */ ] } },  /* when chosen */
  "secrets": { "passwords": { "<account UUID>": "…" } }              /* sealed files only */
}
```

**Versioning.**
- `version` is an integer and rises only for incompatible changes (a field's meaning changes or a required field
  appears). New optional fields do not raise it: `AccountSettings` already follows "every field added later is
  optional", and synthesized `Decodable` ignores unknown keys.
- An older Mailr opening a newer `version`: refused with "This file is from a newer Slyy Mailr. Update Mailr, then open
  it again." (Sparkle/TestFlight). Same `version`, unknown keys: ignored silently; unknown `preferences` keys are
  counted and shown once ("2 settings from a newer version were skipped").
- A newer Mailr opening an older `version`: migrated in code (one function per step), never refused.
- Size: a few KB per account; with 5000 recent recipients about 400 KB after base64. Files over 5 MB are refused.

## 5. Transfer paths

| Path | Clicks | Cost | v1 |
|---|---|---|---|
| File via AirDrop (Mac↔Mac, Mac→iPhone/iPad) | Share ▸ AirDrop ▸ device; accept ▸ opens Mailr | Free, offline | **Yes** |
| File via USB stick / Files / iCloud Drive | Save; open on the other side | Free | **Yes** (same file) |
| Mail it to yourself | Attach in any mail app; open the attachment on the new device | Free; mailbox keeps a copy, so seal it | **Yes** (same file) |
| QR / one-time code over the local network (Bonjour) | Scan or type 6 digits | ~400 lines, Local Network permission prompt + `NSBonjourServices`, pairing protocol, camera on Mac | No, later |

**Recommendation: file only in v1.** One code path covers all three ways; the share sheet / Save panel already
offers them. The QR/LAN path saves one step at best and adds a permission prompt and a protocol to secure.

## 6. Import flow

Entry points: open a `.slyysettings` file (double-click, AirDrop, Files), **"Import settings…" on the first-run
account setup screen** (AccountSetupView; Settings is empty without an account), Settings → Mail → Accounts
"Import…", and on the Mac File ▸ Import Settings… . A file importer is shown where no file came with the request.

1. **Unlock.** Sealed file: one passphrase field + Open. Unsealed: skipped, with a line "This file has no passwords;
   you will type them in step 3."
2. **Preview** (one sheet). Accounts with their colour dot, label, address and server host (`imap.host`); preferences
   as one line ("Conversation view, text 115 %, send after 10 s, …"); local lists as counts ("312 recent recipients,
   4 image senders, 2 not-junk senders"). A checkbox per account and per group, all on. **Merge rules**, decided per
   account in the row:
   - Address not on this device → *Add* (keeps its UUID, colour, label, aliases, signatures; a UUID clash gets a new
     UUID and every id in the file is remapped).
   - Same address already here (case-insensitive; the rule `signIn` uses) → *Keep mine* (default) or *Replace with
     imported* (keeps the local UUID, so snoozes and Keychain stay attached).
   - Order: on an empty device the file's order and default account; otherwise imported accounts go to the end and
     the shown account stays.
   - Preferences: applied by default on a device without accounts, off by default when accounts exist.
   - Lists: union (image senders, not-junk senders, recent recipients through `ContactsStore.add`); snoozes only for
     added accounts, re-scheduled with `SnoozeStore.scheduleReminder`.
   - Button: **Import and test**.
3. **Passwords.** From the sealed file. Missing ones (unsealed file, or account had none) are asked in one list, one
   secure field per account; Google accounts show the existing AppPasswordGuide link.
4. **Connection test** per account, all accounts in parallel, 15 s timeout per check. A checklist, one row per check:

   | Check | How | Green | Red / amber |
   |---|---|---|---|
   | Incoming mail | IMAP connect, TLS/STARTTLS, LOGIN, read CAPABILITY | "Signed in to imap.x.de" | Red: `SignInError.explain`; **amber** without `IDLE`: "No live updates; Mailr checks every few minutes" |
   | Outgoing mail | SMTP connect, EHLO, AUTH, QUIT (no mail) | "smtp.x.de accepts the password" | Red: `SignInError.explain` |
   | Calendar | `CalDAVClient.discover()` + `calendars()` | "4 calendars found" | Red: error text; grey "Not set up" when `caldavURL` is empty (Gmail) |
   | Contacts | `CardDAVClient.discover()` + `addressBooks()` | "2 address books found" | Red: error text; grey when no DAV |
   | Slyy Haven (Mac, once) | `HavenClient.connect` on the default socket | "Connected" | Grey "Not installed" (not an error) |

   Each red/amber row has a one-line reason and **Fix**, which opens Settings on the right section for that account:
   Servers (IMAP/SMTP host, port, security), Account (password), Calendar Server, Assistant. Google auth failures show
   the AppPasswordGuide inline. "Test again" reruns the red rows.
5. **Done.** Everything chosen is saved even when a test is red (servers can be unreachable for a moment, VPN, hotel
   Wi-Fi): passwords to the Keychain, accounts via `AccountList.upsert` + `persistAccounts`, preferences and lists to
   their keys. The default account is activated (`activate`), first sync starts, the other accounts sync on switch as
   today. A failed account shows the existing "password rejected" state in the sidebar.

Clicks on a new device: open file → passphrase → Import and test → Done (4).

**"Test connections" in Settings → Accounts.** The same checklist view and the same checks (one new
`AccountCheck.run(_:password:)` in SlyyMailKit returning `[CheckResult]`), for all accounts, usable any time.
`MailService.verify` stays as is for sign-in and Save.

## 7. Export flow

Settings → Mail → Accounts → **Export…** (also File ▸ Export Settings… on the Mac). One sheet:
- What to include, all on except snoozes: Accounts (each listed with its dot), App preferences, Image and not-junk
  senders, Recent recipients (only with passwords), Snoozed mails.
- **Include passwords** (on) with Passphrase + Repeat; strength hint. Off: "The file has no passwords; you will type
  them on the other device." Recent recipients is then off and disabled.
- **Save…** (Mac: Save panel, default folder Downloads; the sandbox already has `files.user-selected.read-write`)
  or **Share…** (AirDrop / Mail / Files; on iOS this is the only button).
- After saving: "Saved. Open this file on the other device." No reminder nags.

## 8. Security and privacy

- Never leaves the device: message cache, crash journal/Send Later mails, notifier and cleanup state, Haven socket,
  any OAuth token (none today; once OAuth is wired, the new device signs in again).
- Passwords and recent recipients only inside the AES-GCM sealed payload; plaintext export carries no secrets.
- Passphrase never stored or logged; key derived per export with a fresh salt and nonce.
- Files written 0600 / with file protection; Mailr never keeps a copy of an imported file (iOS copies it into the
  app's Inbox folder; delete it after import).
- The test connects only to the hosts shown in the preview, with the TLS rules of normal sign-in (no plaintext
  login unless the account was already set to `plain`).
- No telemetry, no server of ours; nothing is uploaded unless the user mails the file.

## 9. Edge cases

- **Gmail / Workspace app passwords** are not tied to a device; the exported one works. The Fix/guide offers making a
  new one per device. Google CalDAV stays off (empty `caldavURL`): grey row, not red.
- **Aliases and signatures** travel inside `AccountSettings` (aliases with own name and signature, `defaultSender`).
- **Multiple accounts**: order, labels, colours (an imported colour may equal a local one: kept, user can change).
- **Account already present**: §6 merge; never two accounts with one address.
- **Older app versions**: newer `version` refused with an update hint; older files migrated.
- **iOS import**: AirDrop or Files → `.onOpenURL`; Haven row skipped (Ask Haven is Mac-only); notifications still need
  iOS permission. iOS export uses the share sheet.
- **Failed tests / partial import**: everything chosen is saved; red rows stay fixable. Unticked accounts are not
  imported; importing the same file again adds them (the others match by address and are kept).
- **Account without a password on this device**: `switchAccount` today says "Remove the account and add it again";
  change it to open the password prompt (`askPassword`) instead (needed by unsealed imports).
- **Wrong or damaged file**: "This is not a Slyy Mailr settings file" / passphrase message; nothing is changed until
  Done.

## 10. Effort, plan, open questions

**Components (rough, production lines):**
- SlyyMailKit `SettingsTransfer` (Codable envelope + payload, seal/open, migration hook): ~180
- SlyyMailKit `AccountCheck` (IMAP+IDLE, SMTP, CalDAV, CardDAV checks with results): ~140
- App: export sheet ~120; import flow (unlock, preview/merge, passwords) ~260; checklist view shared with Settings
  ~90; `AppModel.importSettings` (merge, Keychain, lists, snoozes) ~110; menu commands, AccountSetupView button,
  `onOpenURL` ~30; UTType/document types in project.yml ~25.
- Tests: round-trip, wrong passphrase, tampered ciphertext, unknown keys, newer version, merge/remap, checks with
  fake servers: ~300.
- Total ≈ 950 production + 300 test lines, Mac and iOS from one code base.

**Phases.**
- **v1**: file export/import (sealed by default, unsealed fallback), preview with merge, connection checklist,
  "Test connections" in Settings, Mac + iOS.
- v1.1: snoozes default, nicer passphrase generator if users struggle.
- Later: iCloud Keychain synchronizable passwords (Q3), QR/local-network transfer, backlog #10 live sync.

**Open questions for the owner (recommended default in bold):**
1. Include passwords in the file by default (sealed with a passphrase)? **Yes; "without passwords" as an option.**
2. Export snoozed mails? **No by default (toggle), since both devices would remind; recent recipients yes (sealed).**
3. Make Keychain items iCloud-synchronizable so same-Apple-ID devices need no passwords at all? **Not in v1; decide
   with backlog #10.**
4. Save accounts whose test failed? **Yes, marked red with Fix, rather than dropping them.**
5. Offer export on iPhone/iPad too, not only import? **Yes, same code, share sheet.**
