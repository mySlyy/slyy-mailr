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
groups = [('desktop', 'wf-desktop', 'Mac app', 'Mail with an invitation and the account switcher, the Agenda overlay (⇧⌘A), what the organizer receives when an invitation is answered, the writer (Send Later, Preview, From across accounts), the date & time picker shared by Send Later, Snooze and Follow up, setup, settings, calendar with year view and tasks, new meeting, contacts, video call. Buttons work; dashed TRY notes switch states clicks cannot show.'),
          ('agent', 'wf-agent', 'Ask Haven', 'The assistant in the writer, the reader and in search across all mail. Worked on the device from 0.6.0; since 0.12.7 the loop runs on Pi-Host and Ask Haven says "not available yet" until Haven and Pi-Host support it. TRY shows the target state. Writes always ask first.'),
          ('mobile', 'wf-mobile', 'iPhone', 'Inbox with folders and accounts, an invitation, the calendar list and day view, a reminder with Join, and Ask Haven (Mac only today).')]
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
# All items, statuses and notes live in the ITEMS list of backlog-source.html; only page wiring is patched here.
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
_readme = open(os.path.join(HERE, 'README.md')).read()
_perf = _readme.split('## Performance checklist (memory & CPU)', 1)[1].split('\n## ', 1)[0].strip()
_md = lambda t: re.sub(r'`([^`]+)`', r'<code>\1</code>', re.sub(r'\*\*([^*]+)\*\*', r'<strong>\1</strong>', esc(t)))
perf_html = '<h4>Performance checklist (memory &amp; CPU)</h4>' + ''.join(f'<p>{_md(l)}</p>' for l in _perf.split('\n') if l and not l.startswith('- ')) + '<ul>' + ''.join(f'<li>{_md(l[2:])}</li>' for l in _perf.split('\n') if l.startswith('- ')) + '</ul>'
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
  <div class="note" id="an-perf">{perf_html}</div>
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
