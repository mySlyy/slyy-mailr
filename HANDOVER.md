# Slyy Mailr (macOS): handover for the next developer

You're taking over development of the macOS app. Read this file first, then `CLAUDE.md` in the repo: its rules are binding.

## What it is
- A native Swift/SwiftUI mail, calendar and video-call app for macOS 14+ on Apple Silicon, meant to replace Outlook.
- Mail, events and contacts go straight between the Mac and the user's own servers:
  - mail over IMAP/SMTP (IDLE push);
  - calendar over CalDAV with iTIP/iMIP invitations;
  - contacts over CardDAV;
  - video calls on Jitsi.
- There is no Slyy account or server.
- Website: https://slyy.ai. Latest release: 1.15.4.

## Repository
- `https://github.com/mySlyy/slyy-mailr`, branch `main`. Work directly on `main`; open no PRs unless the owner asks.
- Older clones may point at `euroblaze/slyy-mail`. Fix that once with
  `git remote set-url origin https://github.com/mySlyy/slyy-mailr`.

| Path | What |
| --- | --- |
| `Packages/SlyyMailKit` | Core library, platform-independent. It holds IMAP, SMTP, MIME, iCalendar/RRULE/iTIP, CalDAV, CardDAV, Jitsi and the Haven client, plus services such as MailService and CalendarService. Tests: `swift test --package-path Packages/SlyyMailKit`. |
| `App/Sources` | The SwiftUI app. Its code is shared with iOS, but **build and ship macOS only**. `AppModel.swift` holds the app state; `Views/` and `Support/` hold the rest. |
| `App/Tests` | App tests. CI also saves screenshots as the `screens` artifact. |
| `project.yml` | The XcodeGen spec. `xcodegen generate` writes `SlyyMail.xcodeproj` (scheme `SlyyMail-macOS`). |
| `Tools/dev-servers` | Local Dovecot, SMTP sink and Radicale for integration tests (`SLYY_IT=1`). |
| `Tools/release` | Entitlements and the icon script. |
| `.github/workflows/build.yml` | The build-and-release pipeline (see below). `haven.yml` and `sogo.yml` hold extra checks. |

## Build locally
```sh
brew install xcodegen
xcodegen generate && open SlyyMail.xcodeproj    # scheme SlyyMail-macOS
swift test --package-path Packages/SlyyMailKit
```
- You have a Mac, so run the app and its tests for real. Until now development ran without one (Linux, `swiftc -parse` only), so recent UI features are compiled but untested on a real Mac:
  - drag-to-create events (Day/Week);
  - trackpad swipe paging;
  - the Agenda button in the title bar;
  - link detection in HTML mail.

  Smoke-test these first.
- `CleanCopyTests.testStylesAndCommentsAreNotText` fails on Linux only; it should pass on macOS.

## CI and release (fully automatic)
Every push to `main` runs `build.yml` on `macos-15`, in this order:
1. Line cap check.
2. Core tests.
3. Xcode project generated.
4. App build (arm64).
5. App tests.
6. Developer ID signing.
7. DMG (LZMA) packaging.
8. Notarization and stapling.
9. Sparkle appcast written.
10. **Release.** It runs only when `MARKETING_VERSION` in `project.yml` has no GitHub release yet.

**To release:**
1. Bump `MARKETING_VERSION` in `project.yml`.
2. Replace `RELEASE_NOTES.md` with this version's notes; they become the release text.
3. Commit as `Release X.Y.Z: <summary>`.
4. Push to `main`.
5. CI creates `vX.Y.Z` with the DMG, plus the stable `SlyyMailr.dmg` that the website's download button serves.

**Release only when the owner says so** ("release", "build and release"). Other pushes just build.

**Never push while a CI run on `main` is in progress or queued.** Wait until it's clear. For example:
```sh
gh api "repos/mySlyy/slyy-mailr/actions/runs?branch=main&per_page=20" \
  --jq '[.workflow_runs[]|select(.status=="in_progress" or .status=="queued")]|length'   # must be 0
```

**Secrets** live only as GitHub repo secrets, never in chat, code or commits:
- `MACOS_CERT_P12` and `MACOS_CERT_PASSWORD`;
- `ASC_KEY_P8`, `ASC_KEY_ID` and `ASC_ISSUER_ID`;
- `SPARKLE_PRIVATE_KEY`;
- `MAILCOW_TEST_*`.

**Slyy Haven** comes inside Mailr: `HAVEN_VERSION` and `HAVEN_SHA256` in `build.yml` name the release, empty means without. Mailr installs or updates the shared copy when it starts (`installHaven` in `AppModel.swift`; slyy-haven: `docs/desktop_apps.md`).

## Hard limits (CI fails otherwise)
- **Swift line cap: 33800**, counted as `git ls-files '*.swift' | xargs cat | wc -l` (tests included). The count is currently at the cap. The cap stays.
  - Pay for every new line with real refactors: remove duplication, extract shared helpers, simplify logic.
  - Never jam statements, blocks or modifier chains onto one line.
  - Never lose functionality.
- **DMG ≤ 6.3 MB.**
- **Haven client ≤ 80 KB compiled** (`haven.yml`).

## How the owner works
- **Defects:** for every defect, find the code-level root cause (file:line, the exact path that produces the symptom) and report it. Then check whether the touched code can be refactored to save lines with no behaviour change, and do it if so.
- **When unsure:** ask. No Java. No paid services.
- **Answers:** short and dense. The owner uses tags:
  - `#short` / `#1l` / `#1w`: very short answer;
  - `#jaa`: just answer, no action;
  - `#CRIE`: code review;
  - `#mem`: remember this.
- **SOGo calendar tests:** manual only.
- **Commits:** a clear message; keep any co-author trailer your tool adds.

## Code conventions worth knowing
- **Single-letter mail keys** (r reply, j junk, c/m/n sections, d/w/a/y calendar views): use `mailKey(...)` in `MessageListView.swift` or `hiddenShortcut(...)` in `Support/Theme.swift`. Both step aside while the user types (`model.typingInField`, `textFieldTakes`).
- **Look and feel:** `Slyy.*` in `Support/Theme.swift` holds colours, fonts and button styles such as `SlyyOutlineButtonStyle`. Use them; don't invent new ones.
- **Platform checks:** `Slyy.onMac` replaces `#if os(macOS)` blocks that only pick a different value per platform.
- **Text:** user-facing strings are localized (en, de) through `String(localized:)` / `LocalizedStringKey`.
- **Updates:** Sparkle 2, configured in `Support/AppUpdater.swift`.

## Bug reports
Reports sent to bugs@slyy.ai are read through the web UI of a mailcow/SOGo mailbox; `CLAUDE.md` has the exact steps.
- Read only, and leave read/unread state as you found it.
- Save replies as drafts. **Never send**; the owner sends.
- The password is never stored anywhere: ask the owner.
