---
name: yap-tour
description: Build a narrated, visual walkthrough of a codebase - a whole repository, or one module, feature, function or flow ("how does login work end to end", "walk me through the payment module", "explain this repo") - that Yap reads aloud step by step while the page shows folder trees, real code excerpts, architecture diagrams and call traces; built by a subagent so the session keeps its context. Use it on Yap's code words when the subject is code: "Yap" together with "zeig mir" / "show me" / "führ mich durch" / "walk me through" / "tour", in any order ("Yap, führ mich durch den Login", "walk me through this repo yap", "Yap tour durch das Payment-Modul"), and for "Yap" + "erklär mir" / "explain" about a code flow when a picture clearly helps. Not for reports, what was done, numbers or concepts (those go to yap-briefing) and not for a single fact about the code (answer in words).
---

# Narrated code tour

The user listens through Yap. A tour is one HTML page with 6 to 12 steps; each step carries the
sentences the voice says while it is shown. Yap opens the page in its own window; when the user
presses play, Yap reads step after step, the page lights up the step being spoken, code lines and
tree entries light up sentence by sentence, and Yap's floating dot points at what each sentence is
about. Same runtime and Yap integration as yap-briefing (play, pause, steps, "Teilen" with the voice
inside, inline in Orca without a voice).

## 0. When

- **"Yap" + "zeig mir" / "show me" / "führ mich durch" / "walk me through" / "tour"**, any order,
  and the subject is code: a repository, a codebase, a module, a feature, a function or a flow.
  Build a tour.
- **"Yap" + "erklär mir" / "explain"** about how code works: a tour only if the answer is a flow
  through several places in the code; otherwise explain in words.
- A report, what was done, numbers, a concept that isn't this code: use yap-briefing.
- A single fact ("where is the token stored?"): answer in words.

## 1. Hand the building to a subagent

Exploring the code and writing the page fills a context. Let a subagent do it (the Agent tool,
general-purpose) and keep only its result. Brief it so it can work alone:
- the goal: a narrated code tour; the question in the user's words; the user's language;
- the repository's absolute path, and what you already know (entry points, files, decisions from
  this session) so it doesn't start from zero;
- read-only: it may read files and run read-only commands, never change the project;
- follow this skill from step 2 on (`~/.claude/skills/yap-tour/SKILL.md`), build from
  `template.html` next to it, save as in step 5 and check with brief-shot;
- answer with only: the page's absolute path, its title, one or two sentences for `say:`.

Then reply as in step 6. If no subagent tool is available, do the steps yourself.

## 2. Explore the code first

A tour with invented files or functions is worse than none. Before planning:
- Read the README, CLAUDE.md and the manifests (Package.swift, package.json, pyproject.toml,
  Cargo.toml, go.mod …): what it is, how it runs, what it depends on.
- List the tree (`git ls-files | head -200`, `find … -maxdepth 3`), skipping build output and vendored code.
  Count lines where it helps (`wc -l`).
- Find the entry points: main files, app delegates, routes, CLI commands, hooks, handlers.
- For a feature or flow: grep for the words the user uses and for the UI strings, then trace the
  call chain hop by hop (`grep -n "funcName("`), reading each function you will show.
- Note for each hop: file, function, line numbers, what goes in and what comes out.
- Copy excerpts from the files exactly; note their real first line number.

## 3. Plan the tour

6 to 12 steps, one idea and one visual each, 2 to 6 spoken sentences per step.
- **Repo tour:** what it is and who uses it → the big picture (architecture diagram) → folder map
  → the main flow traced end to end (a sequence view, then the code of each hop, 1 or 2 panels per
  step) → key data structures → where to start reading, how to run it, gotchas.
- **Feature tour:** what the user sees → the entry point → the trace through the code, file and
  function at each hop (breadcrumb on every trace step) → what data or state changes → edge cases
  and tests → the one thing to remember.

The first step orients ("Das ist eine Tour durch …"), the last one says where to start or what to
remember. Plan which element each sentence is about.

## 4. Build the page from the template

Copy `template.html` (next to this file), replace the header and the four EXAMPLE steps, keep its
`<style>` and `<script>`. Yap drives the page through `yapSteps()`, `yapGo(step, sentence)` and
`yapState(…)`; don't rename or change them.

**Speech (`data-say`).** Plain speech in the user's language: no code, identifiers, file paths,
Markdown or emojis. Name parts by their role ("der Hook", "die Lese-Logik", "the login handler"),
not by file name ("Hook punkt swift"). Numbers as said ("gut fünftausend Zeilen"). Avoid dots that
aren't sentence ends (no "z. B.", "d. h.", "2.5", "v1.2"): Yap and the page count sentences by `. ! ? …`,
and `data-at` numbers depend on it. Escape quotes as `&quot;`. Always write it as `data-say="…"`
(double quotes): Yap reads it with a pattern.

**Guiding the eye.** `data-at="n"` on an element: the dot points at it and it lights up from the
step's n-th sentence on (1-based; sentence 1 usually needs none, the dot starts at the heading).
`data-on="n"` lights it up without moving the dot. Each marked element gets `.reached` once its
sentence came and `.now` while it is the latest. `data-anim` (+ `data-delay="150"`) fades an
element in with its step. Briefing pieces stay available: `.grid` / `.card` / `.stat`, `.flow`,
`.callout`, `.tag`, `.bars`, `.timeline`.

**Folder tree** - the dot sits right of an entry:
```html
<ul class="tree" data-anim>
  <li><span class="entry dir">src</span>
    <ul class="cols">                                   <!-- cols: two columns for a long folder -->
      <li><span class="entry" data-at="2">auth.ts<em>die Anmeldung</em></span></li>
      <li><span class="entry dim">util.ts</span></li>  <!-- dim: not part of the story; hot: accent -->
    </ul></li>
</ul>
```

**Code panel** - real lines, HTML-escaped (`&lt;` `&gt;` `&amp;`), at most 15 lines, ideally under
95 characters (or add `wrap`). `data-start` is the file's line number of the first line; common
indentation is removed; line numbers and colors are added; the dot sits left of the lit lines.
```html
<figure class="code" data-anim data-start="64" data-lines="65-69:2 71:3">
  <figcaption><b>Hook.swift</b><span>append(_:)</span></figcaption>
<pre>
    private static func append(_ event: [String: Any]) {
    …
</pre>
</figure>
```
`data-lines="from-to:n …"` lights those lines from sentence n on; a range without `:n` is a quiet
static highlight. `data-lang="sh|py|rb|yaml"` colors `#` comments. Put two panels in `.stack`.

**Architecture** - boxes on a grid, arrows drawn from `data-wires`:
```html
<div class="arch" data-anim style="--cols:4" data-wires="cli>hook:startet@2, hook>app@3, app>>cli:Antworten@4">
  <div class="box ext" data-id="cli" style="grid-area:1/1">Claude Code<small>die Session</small></div>
  <div class="box" data-id="hook" style="grid-area:1/2" data-at="2">Hook</div>
  <div class="box main" data-id="app" style="grid-area:1/3" data-at="3">App</div>
</div>
```
Wires: `a>b` solid, `a>>b` dashed (a way back), `~a>b` curved, `:label`, `@n` drawn from sentence
n on; comma-separated, no commas in labels. `.main` = the part the tour is about, `.ext` = outside
the repo. Place boxes so arrows don't cross other boxes (route ways back through an empty row).

**Trace (sequence)** - actors as columns, one call per row:
```html
<div class="seq" data-anim data-actors="Hook|Agents/Sitzungen|Reader">
  <div class="msg" data-from="1" data-to="2" data-at="2">neue Zeile</div>
  <div class="msg" data-from="2" data-to="2" data-on="2"><code>Reply.parse</code></div>  <!-- to itself -->
  <div class="msg back" data-from="3" data-to="2" data-at="3">fertig</div>               <!-- return -->
</div>
```
`data-from` / `data-to` by number (1-based) or actor name; `Name/note` adds a small line. A `.msg`
with `data-at` or `data-on` appears with its sentence, so calls come one by one.

**Breadcrumb ("you are here")** on every trace step, `data-on` so the dot stays on the content;
`class="here"` marks the hop on a step without sentence sync:
```html
<ol class="crumbs"><li data-on="2">Hook</li><li data-on="3">Agents</li><li>Reader</li></ol>
```

Also: `.cols2` (two columns, stacks when narrow), `.cmd` (a shell command with a `$`), `.note`.
Add your own CSS with the `--b-…` colors for anything else. Inline everything; libraries only from
cdn.jsdelivr.net, unpkg.com, cdnjs.cloudflare.com or esm.sh (prefer none). No `100vh`, no outer
padding or max-width on `body`. Keep each step within about 650 px of height (Yap's window is
1040 × 780): split a long trace over several steps.

## 5. Save and check

- In Orca: in the folder named by `ORCA_CHAT_SCRATCH_DIR`, under a new name each time
  (`tour-login-3f9a.html`; letters, digits, `.`, `_`, `-`).
- Elsewhere: in `~/Library/Application Support/Yap/briefings/`.

Look at it as Yap shows it, at a step and sentence (both 0-based), for several steps - at least
the diagram, the tree, a trace and a code step, each at a sentence with a `data-at`:

```
/Applications/Yap.app/Contents/MacOS/Yap brief-shot <page.html> <out.png> 3 2
```

Read the PNGs and fix what's off: the dot covering text, lines scrolling sideways (shorten the
excerpt or add `wrap`), arrows crossing boxes, a step taller than the window, the wrong element lit.

## 6. Reply

Keep the chat text short: one or two sentences on what the tour covers. In Orca, show the page
inline on its own line:

```
::orca-visual{file="tour-login-3f9a.html" title="Wie der Login funktioniert"}
```

End with the Yap block as usual, adding a `brief:` line with the page's absolute path. Yap opens the
page, ready to play, and reads `say:` as usual, so keep `say:` short: what the tour covers and that
it is ready. Open decisions and todos still go in the block.

```
<yap>
say: Ich habe dir eine Tour durch den Login gebaut, vom Formular bis zur Sitzung.
brief: /Users/…/chat-scratch/…/tour-login-3f9a.html
</yap>
```
