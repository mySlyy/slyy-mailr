import json, re, html, glob, os, subprocess, sys
# Builds the Slyy Mailr Project Book from this folder. Run from anywhere: python3 docs/project-book/build.py
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
os.chdir(HERE)
env = {**os.environ, 'PYTHONPATH': os.path.join(ROOT, 'Tools', 'slyy-analytics')}
if '--no-analytics' not in sys.argv:
    subprocess.run([sys.executable, '-m', 'slyy_analytics', '--config', 'analytics.json'], cwd=ROOT, env=env, check=True, stdout=subprocess.DEVNULL)
    subprocess.run([sys.executable, '-m', 'slyy_analytics.export', '--review', os.path.join(HERE, 'data', 'review.json'),
                    '--cleanup', os.path.join(HERE, 'data', 'cleanup.json')], cwd=ROOT, env=env, check=True, stdout=subprocess.DEVNULL)
D = 'wireframes/'
A = os.path.join(ROOT, 'build', 'analytics', 'dash') + '/'
canvas = json.load(open(D + 'canvas.json'))
esc = html.escape
import datetime
VERSION = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', open(os.path.join(ROOT, 'project.yml')).read()).group(1)
def day(iso):  # '2026-11-30...' -> '30 Nov 2026'
    d = datetime.date.fromisoformat(iso[:10])
    return f'{d.day} {d:%b %Y}'
try:
    BOOK_DATE = day(subprocess.run(['git', 'log', '-1', '--format=%cs'], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip())
except (subprocess.CalledProcessError, ValueError, OSError):
    BOOK_DATE = day(datetime.date.today().isoformat())

# ---------- wireframes ----------
boards = []
for name, b in canvas['boards'].items():
    src = open(D + name).read()
    inner = re.search(r'<x-dc>(.*)</x-dc>', src, re.S).group(1)
    inner = re.sub(r'<helmet>.*?</helmet>', '', inner, flags=re.S).strip()
    inner = re.sub(r'href="([A-Za-z]+)\.dc\.html"', lambda m: f'href="#wf-{m.group(1)}"', inner)
    code = re.search(r'<script type="text/x-dc"[^>]*>(.*?)</script>', src, re.S).group(1).strip()
    group = 'mobile' if b.get('page') == 'mobile' else ('agent' if name.startswith('Agent') else 'desktop')
    boards.append({'id': 'wf-' + name.replace('.dc.html', ''), 'title': b['title'], 'group': group, 'x': b['x'], 'y': b['y'],
                   'mobile': group == 'mobile', 'tpl': inner, 'code': code})
boards.sort(key=lambda b: (['desktop', 'agent', 'mobile'].index(b['group']), b['y'], b['x']))
groups = [('desktop', 'wf-desktop', 'Mac app', 'The six main windows: mail with an invitation, compose, account setup, calendar, new meeting, video call. Buttons work: answer the invite, add or remove the video link, mute in the call.'),
          ('agent', 'wf-agent', 'Ask Haven proposal', 'The AI agent in the writer, the reader and in search across all mail. Writes always ask first. Shipped in 0.6.0.'),
          ('mobile', 'wf-mobile', 'iPhone', 'Inbox, an invitation, the day view, a reminder with Join, and Ask Haven as a sheet.')]
wf_html = []
for g, gid, gname, gdesc in groups:
    wf_html.append(f'<h3 id="{gid}">{gname}</h3><p class="lead">{gdesc}</p>')
    bs = [b for b in boards if b['group'] == g]
    wf_html.append('<div class="boards' + (' phones' if g == 'mobile' else '') + '">')
    for b in bs:
        wf_html.append(f'<figure class="board" id="{b["id"]}"><figcaption>{esc(b["title"])}</figcaption><div class="frame"><div class="wf" data-wf="{b["id"]}"></div></div></figure>')
    wf_html.append('</div>')
wf_defs = ',\n'.join('{id:%s,tpl:%s,make:(DCLogic)=>{%s; return Component;}}' % (json.dumps(b['id']), json.dumps(b['tpl']).replace('</', '<\\/'), b['code']) for b in boards)
wf_toc = {g: [(b['id'], b['title']) for b in boards if b['group'] == g] for g, *_ in groups}

# ---------- backlog ----------
bl = open('backlog/backlog-source.html').read()
bl_js = re.search(r'<script>(.*?)</script>', bl, re.S).group(1)
upd = {22: ('D', 'B'), 30: ('N', 'B'), 31: ('D', 'B'), 44: ('N', 'B'), 58: ('N', 'B'), 68: ('D', 'B'), 69: ('N', 'B'), 78: ('N', 'D'),
       89: ('D', 'B'), 90: ('D', 'N'), 91: ('D', 'N'), 92: ('D', 'N')}
def fix(m):
    n = int(m.group(1)); line = m.group(0)
    if n in upd:
        mac, ios = upd[n]
        line = re.sub(r'", ([DBPTNW]), ([DBPTNW])', f'", {mac}, {ios}', line, count=1)
    if n == 77:
        line = line.replace('Needs the App Store Connect app record.', 'Blocked: needs the App Store Connect app record and an Admin API key.')
    return line
bl_js = re.sub(r'^\s*\[(\d+), "[a-z]+",.*$', fix, bl_js, flags=re.M)
new_items = '''
  [97, "acc", "Gmail and Google Workspace, with an app-password guide", "Google is detected from the address; sign-in uses an app password.", D, B],
  [98, "acc", "Settings: a section list per tab, each pane saves on its own", "", D, B],
  [99, "acc", "Default sender address", "", D, B],
  [100, "write", "Auto-save with crash recovery, on by default", "Writer, new messages and drafts survive a crash.", D, B],
  [101, "write", "Pick your reply colour; Slyy blue by default", "", D, B],
  [102, "read", "Fetch mail button; reply, reply all and forward shortcuts; text size", "⌘R, ⌘A, ⌘F; ⌘+ and ⌘− change the body size.", D, N],
  [103, "read", "Double-click opens the whole conversation in its own window", "", D, N],
  [104, "ai", "Ask Haven across all mail, with sources; Ask Haven sheet on iPhone", "", D, B],
  [105, "mac", "Apple Silicon only", "Smaller download from 0.4.0.", D, N],
  [106, "mac", "Slyy update window with plain release notes", "", D, N],
  [107, "q", "Shared test setup; manual calendar test on the real SOGo server", "", D, D],
  [108, "q", "Fix the 9 bugs from the code review", "Done 28 Nov, each with a regression test. See Code analytics.", D, D],
  [109, "q", "Remove the redundant code C1–C11", "Done 28 Nov: 474 lines of production code removed.", D, D],
  [110, "read", "… menu on every message: reply, reply all or forward just that one", "In conversations, the thread window and a single mail; a folded message loads first.", D, B],
  [111, "read", "Reply or forward only the selected text", "Selected text in a mail is all that is quoted; a forward of a selection carries no attachments.", D, B],
  [112, "read", "Double-click a message header opens just that message in its own window", "Also … → Open in New Window.", D, N],
  [120, "write", "Writer in its own resizable window on the Mac", "Each new message, reply or forward opens in a window you can resize; iPhone and iPad keep the sheet.", D, N],
  [121, "write", "Video link button as an icon; the link can be edited in the mail", "Only a full http(s) link is taken.", D, B],
  [122, "write", "Meeting invitation from the writer (calendar icon)", "Title, date, time, length and video link; To and Cc are invited, the event is saved in your calendar and the mail carries the invitation.", D, B],
  [123, "write", "Slyy-styled “Save as draft?” prompt; quieter footer", "Esc closes an untouched message without asking; the footer only shows the draft status or a warning if not encrypted.", D, B],
  [124, "vid", "Your own meeting link (e.g. vid.rocket.re-cloud.io/YourName) for mails, meetings and Meet now", "Only a server address: a private room per meeting, as before.", D, B],
  [130, "read", "Snooze & remind: dates in a mail (e.g. “back on Monday December 7th”) offer a reminder", "A quick on-device check of the text (English and German) shows “Back on …” under the header; pick the date and time, the mail is hidden until then and comes back unread with a notification. Also Snooze… in the … and list menus; kept on this device.", D, B],
  [131, "org", "Delete one message of a conversation; the rest stays open", "Delete in the reader, the Delete key and Move to Trash in the … menu act on the current message.", D, B],
  [132, "org", "⌘⌫ moves the current message to the Trash; ⌘Z brings it back", "", D, B],
  [133, "write", "Replies and forwards of HTML mail quote the HTML; the text part is clean text", "No code or styles in quotes; <br> is one line break, a paragraph two.", D, B],
  [134, "write", "Replies start with the cursor on the first line", "", D, N],
  [135, "write", "Reply from the first sender address of the domain the mail was sent to", "When no sender address matches exactly.", D, B],
  [136, "write", "Several addresses in To, Cc and Bcc add cleanly", "Chips flow and wrap; comma, semicolon, Return, a space after an address or a pasted list each make chips; backspace deletes the last chip.", D, B],
  [137, "read", "Search: sender/subject hits first, text mentions below, no doubles; stays put during refresh", "Searches as you type.", D, B],
  [138, "org", "Drag to a folder: a small tag instead of the whole row, the target folder highlighted; whole conversations move", "", D, N],
  [139, "write", "Edit as New Message: any mail as a new one to change and send again", "Right-click menu and the … menu.", D, B],
  [140, "read", "Click \u201cn unread\u201d to show only unread mail of the folder", "From the server, so older unread mail shows too; click again for all.", D, B],
  [141, "write", "⌘K inserts a link (selected text becomes its label)", "Sent as a real link in HTML, as text (address) in plain text.", D, B],
  [142, "write", "↑/↓ and Return/Tab in address suggestions", "", D, B],
  [150, "cal", "Contacts from the server's address books (CardDAV, e.g. SOGo), below the Calendar", "Read-only: searchable list and details; Write mail, Video call, copy a number. The writer suggests these contacts.", D, B],
  [151, "read", "Quotes shown as a line on the left instead of \u201c>\u201d", "Nested quotes get nested lines; plain text keeps \u201c>\u201d.", D, B],
  [152, "org", "Folder numbers match the list", "Deleted-flagged and duplicate copies hidden; Drafts counts rows; unopened folders learnt once in the background.", D, B],
  [153, "q", "Settings window sizes itself to the shown form", "Within the screen; top edge and width stay.", D, N],
  [154, "read", "Message window: Reply / Reply all / Forward right of the subject; click on the sender line shows the headers", "", D, N],
  [155, "org", "\u2318A selects all mail in the list, \u2318\u232b deletes the selection; Reply all on \u21e7\u2318R", "As in Apple Mail; \u2318Z brings deleted mail back.", D, B],
  [156, "write", "Booking-link button: new person-with-clock icon, distinct from the invitation calendar", "Removed in 0.9.2, back in 0.9.3; pastes the link from Settings \u2192 Calendar.", D, N],
  [157, "write", "Links-only rich-text writer (added 0.10.0, removed 0.10.1: -283 lines)", "Back to the plain text box; \u2318K selection fix stays.", D, B],
  [158, "write", "Preview in the writer footer (\u21e7\u2318P): the mail as sent, read-only", "Plain text box stays; Markdown rendering (bold, lists) would follow with Markdown-to-HTML on send.", D, B],
  [159, "write", "\u2318K wraps the selection as a Markdown link; link icon and popover removed (-92 lines)", "Clipboard address used at once, else the cursor waits in the brackets.", D, B],
  [160, "read", "After a delete: move to the next message and leave it unread", "Next row below, else above; conversations count as one row; a click then marks it read.", D, B],
  [161, "cal", "Contact page: all correspondence with the contact; double-click opens the conversation", "From/To/Cc search over all folders but Trash, Junk, Drafts; Mac double-click opens the conversation window.", D, B],
  [162, "write", "Forwards: the forwarded mail is the quote (normal colour), only my text in my colour", "", D, B],
  [163, "read", "Unread mail becomes read after 10 s in focus; U toggles at once", "Moving on earlier leaves it unread; U stops the timer. The conversation window still marks read on open.", D, B],
  [164, "cal", "Sender menu: Add to address book (stored on the CardDAV server)", "vCard 3.0 in the default book (SOGo personal); shows in Contacts at once; already there: In address book.", D, B],
  [165, "write", "Send delay (default 10 s) with Stop send in the sidebar; stopped mails go to Drafts", "Settings \u2192 Reading and Writing \u2192 Send after (0\u201360 s). Recipient errors still shown in the writer.", D, B],
  [166, "write", "Draft editor: Delete instead of Cancel, Esc saves and closes; reopened drafts keep the quote apart", "", D, B],
  [167, "read", "Default text size in reader and writer: 14 pt (Mac; 12 pt in 0.11.5)", "", D, B],
  [168, "write", "Icon buttons take the click on their whole square (booking link button did nothing)", "Plain buttons only reacted on the icon\u2019s thin lines.", D, B],
  [169, "org", "Unread numbers = what \u201cUnread only\u201d lists (no more \u201c1 unread\u201d with nothing shown)", "Learnt from the same unread query; relearnt when the server count changes; background badge uses it too.", D, B],
  [170, "q", "Launch opens straight on the mail view (no flash of account setup)", "Stored account and cached Inbox loaded before the first frame.", D, B],
  [171, "q", "Password changed elsewhere: visible warning + prompt for the new password (no silent failure)", "Push watcher stops on a refused login; sidebar warning, red dot; new password verified, then resync.", D, B],
  [172, "read", "A message deleted on the server leaves the reader too", "After each reload; only judged within the loaded page.", D, B],
  [173, "write", "Preview lies over the editors (window no longer shifts after \u21e7\u2318P)", "Preview reads draft.html and follows the zoom.", D, B],
  [174, "cal", "Calendar keys D / W / M / Y; new year view (no button)", "Twelve small months, dots on busy days; click opens day or month.", D, B],
  [175, "cal", "Contacts newest first (vCard REV)", "Cards added from Mailr carry REV; cards without REV after, by name.", D, B],
  [176, "q", "Multiple mail accounts (phase 1): switcher, Settings \u2192 Accounts, other accounts\u2019 unread", "One account shown at a time; \u2303\u23181\u20269; label, colour, remove. Next: From across accounts, merged calendars/contacts.", D, B],
  [177, "read", "Conversation window has the reader\u2019s actions (shared component)", "Flag, Archive, Move to Trash \u2318\u232b, U; from Correspondence, search, double-click.", D, B],
  [178, "cal", "Follow-up tasks from mail (SOGo VTODO), shown subtly in the calendar", "Follow up\u2026 in the message menu; dashed outline + circle; open mail, done, delete; overdue on today.", D, B],
  [179, "read", "Search: \u201cMentioned in the text\u201d folds / unfolds", "", D, B],
  [180, "write", "From picker across accounts: mail goes out through the chosen account", "Grouped by account with colour dots; Sent/Drafts/signature of that account; meetings only from the shown account.", D, B],
  [181, "read", "Right-click any header address: write, call, copy, add to address book; readable names", "One AddressActions for sender menu and headers; displayValue instead of encoded header form.", D, B],
  [182, "read", "Trash icon in reader and conversation window", "", D, B],
  [183, "cal", "Merged calendars and contacts across accounts, tagged and filterable by account", "Per-account switch in the Calendar sidebar, All \u00b7 account filter in Contacts, account stripe on events; writes go to the record\u2019s account.", D, B],
  [184, "q", "Account switch: folders and Drafts/unread counts stay with their account; safer delayed send (CRIE check 2 highs)", "Results that arrive after a switch are dropped; waiting mails journalled, one Stop send each; replies flagged by Message-ID.", D, B],
  [185, "q", "CRIE check 2 medium findings fixed (CR53\u2013CR64)", "One read rule per window, one attachment rule, cleaned \u2318K labels, shared vCard/iCal line writer, address-book load race, draft alias, one mail text size.", D, B],
  [186, "q", "CRIE check 2 low findings fixed (CR65\u2013CR80): all 80 CRIE findings closed", "Shared IMAP search/connect helpers, message identity, single-pass launch, writer clean-ups; net \u22128 lines.", D, B],
  [187, "haven", "I-14: assistant loop moves to Pi-Host; Mailr only exposes its mail tools", "On-device loop and non-v1 calls removed (net \u2212111 lines); contract proposal docs/proposals/haven-v1.1-app-tools.md (assist/run, app_tools/call, assist/event, assist/confirm); Ask Haven says not available until Haven and Pi-Host follow.", D, B],
  [188, "q", "CRIE check 3 clean-up: net \u2212362 production lines, no behaviour change", "Library \u2212148, views \u2212163, app model \u221251; shared ReminderSheet, settingsField, pillButton, concurrentFlatMap, DateFormatter.posix.", D, B],
  [189, "write", "Send Later: right-click / long-press Send, pick a time; waits in the sidebar with Stop send", "Reuses the send-delay queue, crash journal (survives quitting) and the reminder sheet; net +36 lines. Sent from this device while Mailr runs.", D, B],
'''
bl_js = bl_js.replace('  [88, "q", "Privacy-friendly crash reports", "", T, T, 3]', '  [88, "q", "Privacy-friendly crash reports", "", T, T, 3],' + new_items.rstrip().rstrip(','))
assert '[109,' in bl_js
bl_js = bl_js.replace('out.push(`<section>', 'out.push(`<section id="bl-${key}">')
bl_js = bl_js.replace('document.querySelectorAll(".seg button")', 'document.querySelectorAll("#backlog .seg button")')
bl_js = bl_js.replace('try { pf = localStorage', 'try { pf = localStorage').replace('"mailr.pf"', '"book.pf"').replace('"mailr.p1"', '"book.p1"')
bl_sections = re.search(r'const SECTIONS = \[(.*?)\];', bl_js, re.S).group(1)
bl_toc = re.findall(r'\["(\w+)", "([^"]+)"\]', bl_sections)

# ---------- analytics ----------
L = lambda n: json.load(open(A + n + '.json'))
tot = L('totals')['rows'][0]
commit = next(m['value'] for m in L('totals')['meta'] if m['label'] == 'Commit')
mods, rel, cov, covf, fns, sec, rev, cln = (L(n)['rows'] for n in ['modules', 'releases', 'coverage', 'coverage_files', 'functions', 'security', 'review', 'cleanup'])
f = lambda n: f'{n:,}'
crie = json.load(open(os.path.join(HERE, 'data', 'crie.json')))
_kn = {"C": "Conflicting", "R": "Redundant", "I": "Integrate", "E": "Efficiency"}
crie_rows = sorted([dict(r, kindname=_kn[r["kind"]]) for r in crie["items"]], key=lambda r: (int(r["check"].split()[0]), int(r["id"][2:])))
def bars(rows, label, value, text, cls=lambda r: '', mx=None):
    mx = mx or max(value(r) for r in rows)
    out = ['<div class="bars">']
    for r in rows:
        out.append(f'<div class="bar-row {cls(r)}"><span class="bl-l">{esc(label(r))}</span><span class="bl-t"><i style="width:{value(r) / mx * 100:.1f}%"></i></span><span class="bl-v">{text(r)}</span></div>')
    return ''.join(out) + '</div>'
# line chart of releases
W, H, ml, mr, mt, mb = 720, 240, 40, 30, 12, 34
maxv = max(r['code'] for r in rel) * 1.08
step = (W - ml - mr) / (len(rel) - 1)
X = lambda i: ml + i * step
Y = lambda v: mt + (H - mt - mb) * (1 - v / maxv)
svg = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-label="Lines of production code and tests at each of {len(rel)} releases, from {rel[0]["tag"]} ({f(rel[0]["code"])} code lines) to {rel[-1]["tag"]} ({f(rel[-1]["code"])})">']
for v in range(0, int(maxv) + 1, 2000):
    svg.append(f'<line x1="{ml}" x2="{W - mr}" y1="{Y(v):.1f}" y2="{Y(v):.1f}" class="grid"/><text x="{ml - 6}" y="{Y(v):.1f}" dy="0.32em" text-anchor="end" class="tick">{v // 1000}k</text>')
for i, r in enumerate(rel):
    if i % 2 == 0 or i == len(rel) - 1:
        svg.append(f'<text x="{X(i):.1f}" y="{H - 10}" text-anchor="middle" class="tick">{r["tag"]}</text>')
for k, c in (('code', 's1'), ('test', 's2')):
    pts = ' '.join(f'{X(i):.1f},{Y(r[k]):.1f}' for i, r in enumerate(rel))
    svg.append(f'<polyline points="{pts}" class="line {c}"/>')
    for i, r in enumerate(rel):
        svg.append(f'<circle cx="{X(i):.1f}" cy="{Y(r[k]):.1f}" r="3" class="dot {c}"><title>{r["tag"]} · {r["date"]} · {k} {f(r[k])}</title></circle>')
svg.append(f'<text x="{X(len(rel) - 1) - 4:.1f}" y="{Y(rel[-1]["code"]) - 10:.1f}" text-anchor="end" class="end">{f(rel[-1]["code"])}</text>')
svg.append(f'<text x="{X(len(rel) - 1) - 4:.1f}" y="{Y(rel[-1]["test"]) - 10:.1f}" text-anchor="end" class="end">{f(rel[-1]["test"])}</text></svg>')
def table(cols, rows, sev=None):
    h = ['<div class="scroll"><table><thead><tr>'] + [f'<th class="{"num" if n else ""}">{t}</th>' for t, k, n in cols] + ['</tr></thead><tbody>']
    for r in rows:
        h.append('<tr>')
        for t, k, n in cols:
            v = r[k]
            if k == sev:
                h.append(f'<td><span class="sev sev-{esc(str(v))}">{esc(str(v))}</span></td>')
            else:
                h.append(f'<td class="{"num" if n else ""}">{esc(str(v))}</td>')
        h.append('</tr>')
    return ''.join(h) + '</tbody></table></div>'
growth = rel[-1]['code'] / rel[0]['code']
meta = {m['label']: m['value'] for m in L('totals')['meta']}
snap = day(meta['Generated']) if re.match(r'\d{4}-\d\d-\d\d', meta.get('Generated', '')) else BOOK_DATE
rev_meta = json.load(open(os.path.join(HERE, 'data', 'review.json')))
cln_meta = json.load(open(os.path.join(HERE, 'data', 'cleanup.json')))
imp = [r for r in rev if r['severity'] == 'important']
imp_fixed = sum(1 for r in imp if str(r['status']).startswith('fixed'))
minor_open = [r['id'] for r in rev if r['severity'] != 'important' and r['status'] == 'open']
rev_text = (f'All {len(imp)} important ones are fixed' if imp_fixed == len(imp) else f'{imp_fixed} of {len(imp)} important ones are fixed') + ', each with a regression test'
rev_text += (f'; {", ".join(minor_open)} (minor) is still open.' if len(minor_open) == 1 else f'; {len(minor_open)} minor ones are still open.' if minor_open else '.')
cln_done = all(r['action'] == 'done' for r in cln)
cm = re.search(r'([\d,]+) \u2192 ([\d,]+) production', open(os.path.join(ROOT, 'docs', 'CLEANUP.md')).read())
cln_effect = f'production code {cm.group(1)} \u2192 {cm.group(2)} lines at the time' if cm else 'see docs/CLEANUP.md'
cln_when = re.search(r'\d{4}-\d\d-\d\d', cln_meta['checked'])
cln_commits = re.search(r'commits ([0-9a-f]+)\.\.([0-9a-f]+)', cln_meta['checked'])
crie_checks = []
for key in sorted({r['check'] for r in crie_rows}, key=lambda c: int(c.split()[0])):
    rs = [r for r in crie_rows if r['check'] == key]
    pr = {p: sum(1 for r in rs if r['priority'] == p) for p in ('high', 'medium', 'low')}
    crie_checks.append({'check': key, 'found': len(rs), 'high': pr['high'], 'medium': pr['medium'], 'low': pr['low'],
                        'fixed': sum(1 for r in rs if str(r['status']).startswith('fixed')), 'open': sum(1 for r in rs if r['status'] == 'open'),
                        'ids': f'{rs[0]["id"]}\u2013{rs[-1]["id"]}' if len(rs) > 1 else rs[0]['id']})
crie_open = sum(c['open'] for c in crie_checks)
crie_sum = (f'{len(crie_checks)} CRIE checks found {sum(c["found"] for c in crie_checks)} findings'
            + (', all fixed.' if crie_open == 0 else f'; {crie_open} still open.'))
n_secrets = sum(1 for r in sec if r['area'] == 'Secrets')
an = f'''
<section id="analytics" class="part">
  <div class="part-head">
    <span class="eyebrow">Part 4 · Code analytics</span>
    <h2>Code analytics</h2>
    <p class="meta">Snapshot of commit {commit}, {snap}, made by slyy-analytics (Tools/slyy-analytics in the repo). Rerun with <code>python3 -m slyy_analytics</code> (see Tools/slyy-analytics/README.md).</p>
  </div>
  <h3 id="an-summary">Summary</h3>
  <p class="lead">Slyy Mailr has {f(tot["code_lines"])} lines of production code and {f(tot["test_lines"])} lines of tests. The library's tests run {tot["coverage_percent"]}% of its code. The code review found {len(imp)} bugs worth fixing; {"all " if imp_fixed == len(imp) else ""}{imp_fixed} are fixed. The cleanup of {tot["cleanup_items"]} pieces of redundant code is {"done" if cln_done else "under way"} ({cln_effect}). {crie_sum}</p>
  <div class="tiles">
    <div class="tile"><span class="k">Production code</span><span class="v">{f(tot["code_lines"])}</span><span class="n">lines, without comments and blanks</span></div>
    <div class="tile"><span class="k">Tests</span><span class="v">{f(tot["test_lines"])}</span><span class="n">{tot["test_ratio"]} lines per line of code</span></div>
    <div class="tile"><span class="k">Library coverage</span><span class="v">{tot["coverage_percent"]}%</span><span class="n">the app's views aren't measured</span></div>
    <div class="tile"><span class="k">Review findings</span><span class="v">{tot["review_important"]}</span><span class="n">important, {"all" if imp_fixed == len(imp) else imp_fixed} fixed; {len(minor_open)} minor open</span></div>
    <div class="tile"><span class="k">Cleanup</span><span class="v">{tot["cleanup_items"]}</span><span class="n">items, {"all done" if cln_done else "in progress"}</span></div>
    <div class="tile"><span class="k">CRIE findings</span><span class="v">{sum(c["found"] for c in crie_checks)}</span><span class="n">in {len(crie_checks)} checks; {crie_open} open</span></div>
    <div class="tile"><span class="k">Functions</span><span class="v">{tot["functions"]}</span><span class="n">median {tot["median_function_lines"]} lines; {tot["long_functions"]} over 60</span></div>
  </div>
  <h3 id="an-growth">Growth per release</h3>
  <p class="lead">Code grew {growth:.1f}× from {rel[0]["tag"]} to {rel[-1]["tag"]}, across {len(rel)} releases.</p>
  <div class="legend"><span><i class="sw s1"></i>Production code</span><span><i class="sw s2"></i>Tests</span></div>
  <div class="chart scroll">{''.join(svg)}</div>
  <div class="two">
    <div><h3 id="an-modules">Code by module</h3>{bars(mods, lambda r: r["module"], lambda r: r["code"], lambda r: f(r["code"]), lambda r: "k-" + r["kind"])}</div>
    <div><h3 id="an-coverage">Library coverage</h3>{bars(sorted(cov, key=lambda r: -r["percent"]), lambda r: r["module"].replace("Library · ", ""), lambda r: r["percent"], lambda r: f'{r["percent"]}%', lambda r: "low" if r["percent"] < 60 else "", 100)}
      <p class="note">Least covered: {", ".join(f'{r["file"]} {r["percent"]}%' for r in covf[:4])}.</p></div>
  </div>
  <h3 id="an-review">Code review findings</h3>
  <p class="lead">Found by a {esc(rev_meta["method"])} on {day(rev_meta["reviewed"])}. {rev_text}</p>
  {table([("#", "id", 0), ("Severity", "severity", 0), ("Area", "area", 0), ("Problem", "summary", 0), ("When it happened", "scenario", 0), ("File", "file", 0), ("Status", "status", 0)], rev, "severity")}
  <h3 id="an-cleanup">Cleanup backlog</h3>
  <p class="lead">Each item is marked in the code as <code>// CLEANUP(Cn)</code> and listed in <code>docs/CLEANUP.md</code>. {"All done on " + day(cln_when.group(0)) if cln_done and cln_when else "Status per item below"}{f" (commits {cln_commits.group(1)} to {cln_commits.group(2)})" if cln_commits else ""}; {cln_effect}.</p>
  {table([("#", "id", 0), ("Action", "action", 0), ("What", "summary", 0), ("Fix", "fix", 0), ("Files", "files", 0), ("~Lines", "lines", 1)], cln)}
  <h3 id="an-crie">CRIE</h3>
  <p class="lead">A recurring check of the code for <b>C</b>onflicting rules, <b>R</b>edundant code, <b>I</b>ntegration opportunities and <b>E</b>fficiency (see docs/project-book/README.md). {esc(crie["lead"])}</p>
  {table([("Check", "check", 0), ("Ids", "ids", 0), ("Findings", "found", 1), ("High", "high", 1), ("Medium", "medium", 1), ("Low", "low", 1), ("Fixed", "fixed", 1), ("Open", "open", 1)], crie_checks)}
  <div class="tiles">{"".join(f'<div class="tile"><span class="k">{k}</span><span class="v">{sum(1 for r in crie_rows if r["kind"] == c)}</span><span class="n">{n}; {sum(1 for r in crie_rows if r["kind"] == c and r["status"] == "open")} open</span></div>' for c, k, n in [("C", "Conflicting", "found, could disagree"), ("R", "Redundant", "found, unused or duplicated"), ("I", "Integrate", "found, should be one"), ("E", "Efficiency", "found, needless work")])}</div>
  {table([("#", "id", 0), ("Check", "check", 0), ("Kind", "kindname", 0), ("Priority", "priority", 0), ("Area", "area", 0), ("Finding", "summary", 0), ("Where and what", "detail", 0), ("Fix", "fix", 0), ("~Lines saved", "saving_lines", 1), ("Risk", "risk", 0), ("Status", "status", 0)], crie_rows, "priority")}
  <h3 id="an-security">Security and dependencies</h3>
  <p class="lead">No real secrets in the code; the {n_secrets} secret-pattern hit{"s are" if n_secrets != 1 else " is"} test placeholder{"s" if n_secrets != 1 else ""}.</p>
  {table([("Level", "severity", 0), ("Area", "area", 0), ("Item", "item", 0), ("What it means", "detail", 0)], sec, "severity")}
  <h3 id="an-functions">Longest functions</h3>
  {table([("Function", "function", 0), ("File", "file", 0), ("Line", "line", 1), ("Lines", "lines", 1)], fns)}
</section>'''

# ---------- ToC ----------
def li(href, text, sub=None, cls=''):
    s = f'<li class="{cls}"><a href="#{href}">{esc(text)}</a>'
    if sub:
        s += '<ol>' + ''.join(f'<li class="{"sub2" if h.startswith("wf-") and h not in ("wf-desktop", "wf-agent", "wf-mobile") else ""}"><a href="#{h}">{esc(t)}</a></li>' for h, t in sub) + '</ol>'
    return s + '</li>'
toc = '<ol class="toc-list">' + ''.join([
    li('spec', 'Spec', [('spec-overview', 'Overview'), ('spec-architecture', 'Architecture'), ('spec-mail', 'Mail'), ('spec-calendar', 'Calendar and contacts'), ('spec-video', 'Video calls'), ('spec-haven', 'Ask Haven (AI)'), ('spec-data', 'Data, security, privacy'), ('spec-release', 'Platforms and releases'), ('spec-open', 'Limits and open points')]),
    li('wireframes', 'Wireframes', [('wf-desktop', 'Mac app')] + [(i, t) for i, t in wf_toc['desktop']] + [('wf-agent', 'Ask Haven proposal')] + wf_toc['agent'] + [('wf-mobile', 'iPhone')] + wf_toc['mobile']),
    li('backlog', 'Backlog', [('bl-' + k, n) for k, n in bl_toc]),
    li('analytics', 'Code analytics', [('an-summary', 'Summary'), ('an-growth', 'Growth per release'), ('an-modules', 'Code by module'), ('an-coverage', 'Coverage'), ('an-review', 'Review findings'), ('an-cleanup', 'Cleanup backlog'), ('an-crie', 'CRIE'), ('an-security', 'Security and dependencies'), ('an-functions', 'Longest functions')]),
]) + '</ol>'
# mark wireframe sub-sub entries

tpl = open('page.tpl.html').read()
out = (tpl.replace('%%TOC%%', toc).replace('%%SPEC%%', open('spec.html').read()).replace('%%WF%%', '\n'.join(wf_html))
       .replace('%%WFDEFS%%', wf_defs).replace('%%BLJS%%', bl_js).replace('%%AN%%', an)
       .replace('%%VERSION%%', VERSION).replace('%%DATE%%', BOOK_DATE).replace('%%NBOARDS%%', str(len(boards))))
assert not re.findall(r'%%[A-Z]+%%', out), re.findall(r'%%[A-Z]+%%', out)
os.makedirs(os.path.join(ROOT, 'build', 'project-book'), exist_ok=True)
OUT = os.path.join(ROOT, 'build', 'project-book', 'mailr-book.html')
open(OUT, 'w').write(out)
print(OUT)
print(len(out), len(boards), 'boards')
