# Working notes for Claude

## Bug reports (bugs@slyy.ai)
- Reports to bugs@slyy.ai land in the mailbox uao@mc1.simplify-erp.de (mailcow, mail.mc1.simplify-erp.de).
- IMAP (993) is blocked from cloud sessions; HTTPS works: sign in through the mailcow UI (form fields
  login_user / pass_user on https://mail.mc1.simplify-erp.de/), which hands over to SOGo at /SOGo/so/<user>/Mail.
- The password is never stored here: ask the owner.
- Read only, and leave read/unread state as found.
- Feedback to a reporter: save it as a reply to the original mail in that mailbox's Drafts folder, From
  "Ashant Chalasani <bugs@slyy.ai>", signed "Ashant". Never send it; the owner sends.
  SOGo: GET .../folderINBOX/<uid>/reply creates the draft, POST .../folderDrafts/<draftId>/save fills it.
  Creating the reply marks the original read: mark it unread again (GET .../<uid>/markMessageUnread).
- Owner's mail style: short, warm, plain. "Hi <first name>," then a thank-you with "!", a line or two of
  substance, one practical tip; no corporate phrases; sign-off just "Ashant".

## Checks on every defect
- Always find the code-level root cause (file:line, the exact path that produces the symptom), not just the symptom.
- Then ask: can the touched code be refactored to save lines without changing any existing behaviour? Do it if so,
  and report the saving.

## Reducing lines of code
- Only real refactors: remove duplication, extract shared helpers, simplify logic.
- Never jam statements, blocks or modifier chains onto one line to save lines. Code stays readable.
- Every refactor, for any reason: no loss of functionality, ever.
- The CI Swift line cap (`.github/workflows/build.yml`, now 33800) stays: new code is paid for with real refactors, never a higher cap (raised once to 33800 for the signature library, by the owner's decision).
