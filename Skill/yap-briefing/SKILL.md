---
name: yap-briefing
description: Build a narrated, animated HTML page that Yap reads aloud step by step while the page follows the voice - a briefing, a report or a visual explanation - built by a subagent so the session keeps its context. Use it on Yap's code words, "Yap" together with a verb in any order. "Yap" + "zeig mir" / "show me" ("Yap, zeig mir wie …", "show me … yap"): always build a page. "Yap" + "erklär mir" / "explain" ("Yap, erklär mir …", "explain … yap"): build a page only if a picture clearly helps (a flow, an order of events, how parts relate, before/after, numbers to compare), otherwise explain in words. Yap's hook adds a note for both. A walkthrough of a whole repo, module, feature or code flow goes to the yap-tour skill instead. Without a code word don't build a page, also not for reports: answer in words, and only when a picture would clearly help, offer it in one sentence ("Sag „Yap, zeig mir …“, dann baue ich dir eine Seite").
---

# Narrated briefing and visual explanation

The user listens through Yap. For a briefing you build one HTML page with a few steps; each step
carries the sentences the voice says while it is shown. Yap opens the page in its own window and
waits: when the user presses play, Yap reads step after step, the page lights up and animates the
step being spoken, and Yap's floating dot points at what each sentence is about. The user can
pause, jump between steps and play it again later (Yap's menu keeps the last briefings, and Yap
keeps a copy of each in ~/Documents/Yap Briefings). "Teilen" in Yap's window makes a copy with the
voice inside, which plays in any browser, for people without Yap. In an
Orca chat the same page also appears inline; there it plays without a voice.

## 0. Only on the code words

The user decides when a page is possible, with "Yap" together with a verb, in any order. Yap's hook
adds a note to the prompt when it sees one.

- **"Yap" + "zeig mir" / "zeige mir" / "show me":** build the page, even if words would do.
- **"Yap" + "erklär mir" / "explain":** decide. Build a page only if the user would understand it
  clearly faster with a picture: how data moves through a system, an order of events, how parts
  relate, a before/after, numbers to compare, an algorithm stepping through an example. For a
  definition, a single fact, why a decision was made or a short how-to, explain in words.

Without a code word: no page, also not for "erklär mir …" without "Yap" or "was hast du über Nacht
gemacht". Answer in words. Only when a picture would clearly help, add one sentence:
"Sag „Yap, zeig mir …“, dann baue ich dir eine Seite."

## 1. Hand the building to a subagent

Building the page reads files and writes a lot of HTML; that would fill this session's context.
Let a subagent build it (the Agent tool, general-purpose), and keep only its result.

Write the subagent a brief it can work from alone:
- the goal: report or explanation, the question in the user's words, the user's language;
- what you already know: the facts, numbers and conclusions from this session, with where they
  come from (commits, files, test runs), so it doesn't redo the work;
- where to look for more, if it needs to (files, commands) - it may read and run read-only
  commands but must not change the project;
- to follow this skill from step 2 on (the file is `~/.claude/skills/yap-briefing/SKILL.md`),
  build the page from `template.html` next to it, save it as in step 5 and check it with brief-shot;
- to answer with only: the page's absolute path, its title, and one or two sentences for `say:`
  (no Yap block of its own; that stays yours).

Then reply as in step 6. If no subagent tool is available, do the steps yourself.

## 2. Gather the facts first

Find out what is true before you design anything: git log and diffs, test and eval results, logs,
the code. A briefing with invented or vague numbers is worse than none. If something can't be
checked, say so in the step that needs it.

## 3. Plan the story

3 to 7 steps, in the order the user needs them. Typical shapes:
- **What I did** (overnight, today): headline result → what changed, step by step → what broke or is
  untested → what the user has to decide.
- **How it works**: the flow in one picture → each stage → where it can go wrong.
- **How we perform**: the headline number → comparison → over time or by slice → what it means and
  what to try next.
- **Explain a concept**: the problem it solves → the idea in one picture → walk through one concrete
  example, step by step → the catch or the common mistake. Start from what the user already knows
  (their project, their code), not from a textbook definition.

Each step: one idea, one visual, 2 to 5 spoken sentences. The first step orients ("Du wolltest
wissen …"), the last one says what is open (for an explanation: the one thing to remember).

## 4. Build the page from the template

Copy `template.html` (next to this file) and fill it in. Keep its `<style>` and `<script>`: Yap
drives the page through `yapSteps()`, `yapGo(step, sentence)` and `yapState(…)`.

- One `<section class="step" data-say="…">` per step. `data-say` is plain speech in the user's
  language: no Markdown, code, file paths, long identifiers or emojis; numbers as they are said.
  Escape quotes in the attribute (`&quot;`).
- Give the things that should appear `data-anim` (and `data-delay="150"`, `"300"` … to stagger).
- Guide the eye: `data-at="2"` on an element makes Yap's dot point at it (and outline it) from the
  step's 2nd sentence on. Write the sentences so each one is about one thing on the page, and mark
  that thing; sentence 1 usually needs no mark (the dot starts at the heading).
- Ready-made pieces in the template's CSS: `.grid` of `.card.stat` tiles with `data-count`
  (count up; `data-decimals`, `data-suffix`, `data-prefix`), `.bars` rows with `.bar data-value`
  (percent of the track; `.bar.alt` for a second series), `.flow` with `.node` and
  `<span class="arrow">→</span>`, `.timeline` with `<time>`, `.callout` (`.good` for good news),
  `.tag`, and inline `<svg>` paths with class `draw` (drawn in). Add your own CSS for anything else,
  using the template's `--b-…` colors.
- Inline everything. Libraries only from cdn.jsdelivr.net, unpkg.com, cdnjs.cloudflare.com, esm.sh.
  No `100vh`, no outer padding or max-width on `body` (Yap adds its own when it opens the page).
- Images: copy them into the same folder under new names and reference them by file name; pages
  with local images can't load CDN libraries.

## 5. Save it

- In Orca: in the folder named by `ORCA_CHAT_SCRATCH_DIR`, under a new name each time
  (`briefing-nacht-3f9a.html`, letters, digits, `.`, `_`, `-`).
- Elsewhere: in `~/Library/Application Support/Yap/briefings/`.

Then look at it once as Yap shows it, at a step and sentence, and fix what's off:

```
/Applications/Yap.app/Contents/MacOS/Yap brief-shot <page.html> <out.png> 2 1
```

## 6. Reply

Keep the chat text short: one or two sentences on what the briefing covers. Then, in Orca, show the
page inline on its own line:

```
::orca-visual{file="briefing-nacht-3f9a.html" title="Was über Nacht passiert ist"}
```

End with the Yap block as usual, adding a `brief:` line with the page's absolute path. Yap opens the
page, ready to play, and reads `say:` as usual, so keep `say:` short: what the briefing covers and
that it is ready. Open decisions and todos still go in the block.

```
<yap>
say: Ich habe dir ein Briefing zu den Modellen zusammengestellt.
brief: /Users/…/chat-scratch/…/briefing-modelle-8c2d.html
decide: Mit welchem Modell weiter? :: …
</yap>
```
