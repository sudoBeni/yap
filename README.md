# Yap

Yap lives in the MacBook's notch and reads your coding agent's replies aloud. While it reads, the text sits under the
notch with the spoken sentence bright and the word underlaid. What the agent leaves open (decisions, todos) shows up
right there, ready to answer, and one button sends your answers back to the session.

It's the grown-up successor of Yappy: one window (the island), no menu bar icon, no mascot, a quarter of the code.

## How it works

```
Claude Code ──hook──▶ Yap hook ──events.jsonl──▶ Yap.app ──▶ reads aloud, shows items
     ▲                   │                                         │
     │                   └─ instructions + open items              │
     │                      at session start                       │
     └──────────── orca agent send (Orca chats) ◀── your answers ──┘
                   or with your next prompt (anywhere else)
```

- **Hooks, not polling.** `Yap hook` runs at SessionStart, UserPromptSubmit, Notification (permission prompts), Stop
  and SessionEnd. It appends the event to `~/Library/Application Support/Yap/events.jsonl` and exits in ~10 ms; the
  app follows that file. The Stop hook carries the final reply.
- **No CLAUDE.md edits.** At each session start (and after compaction) the hook hands Claude Yap's instructions and
  the project's open items as context. Remove the hooks and Yap is gone.
- **The reply format.** Claude ends each reply with one block, which Yap takes out:

  ```
  <yap>
  title: a few words, for the list
  say: spoken report
  show: /path/to/screenshot.png :: what it shows   (or: table 2)
  say: the part spoken while it is shown
  decide: question :: options and recommendation
  todo: what to do :: why, where, how
  done: #ab12 :: what was done
  </yap>
  ```

  Replies in Yappy's format (`Yappy: … Yappy out`, `Yappy todo:` lines) are understood too.
- **Answers go back by themselves.** In an Orca chat, `orca agent send` delivers them at once (queued behind the turn
  if the chat is busy). Yap only does that after confirming the chat is really this session: a `claude` started from
  inside a chat inherits the chat's id. Anywhere else the answers come with your next prompt in that session (the
  UserPromptSubmit hook adds them, with what you wrote beside them), and they're on the clipboard.
- **Lists and tables keep their shape.** Bots and reading along bring Markdown. Yap reads it by its blocks: list items
  each with a pause, a table row by row with each value under its column's name (more than eight rows: how many and on
  what, the first three, the rest is in the preview), code not at all. Under the notch the text shows as it's meant,
  tables as a grid (wider than four columns: a card per row), with the row or item being read lit up.
- **Reading along.** Off, steps (what the agent writes between tool calls), or steps and thinking. Yap follows the
  transcript of the session you last prompted; a text counts as a step once something follows it, so the final reply
  is left to the summary. In an Orca chat you can step in from the island (`--now` steers the running turn).
- **Open items** live in `~/Library/Application Support/Yap/items.json`, by repository (worktrees share their main
  repo's list). Closed ones are dropped after a week.

## Use

| Keys | |
|---|---|
| point at the notch / ⌥Space | the small menu: everything new in one click, the projects (▶ new, ? asks) |
| click a project in the menu | its last five reports fold out, each with its short title (the reply's `title:` line), heard or not; a click hears one |
| ? beside a project | the big notch on Offen, only that project: questions first, by session, filters for questions, todos and project; items over a week old fold away |
| "Alles öffnen" | the big notch over most of the screen: Neu, Offen, Briefings, Verlauf, projects, player; esc closes it, playing goes on |
| a show: line / a bot's picture | shown big above the text while its line is spoken (a table of the reply, a picture or PDF); a bot's picture is announced ("Dazu ein Bild: …") |
| a show: diagram | `flow A -> B -> C`, `seq Browser > Server: Passwort; …` or `vs Vorher: … \| Nachher: …`, drawn by Yap; `show: step 2` lights up the next part with the line spoken |
| under the text | what the reply holds: files it names (click opens), quoted drafts and code (fold out, copy), tables, and "Ganze Antwort", the reply as written |
| while reading | the controls sit beside the notch (back, play, forward · focus, speed), a thin progress line under it |
| the handle under the text | a click folds it into the notch (also under the big notch); dragging it moves the reading to a card of its own, kept there for the next time; let go at the notch, or ⤒, and it docks again. The big notch opens there too, centered on the same spot. A click on the notch folds the card in and out, a shape flying between the two |
| ⌥⇧R | read the marked text |
| ⌥⇧Space | pause / resume, hear a finished summary again |
| ⌥⇧← / ⌥⇧→ | previous / next sentence |
| ⌥⇧↑ / ⌥⇧↓ | faster / slower |
| ⌥⇧F | focus mode: the spoken word at a fixed spot |
| esc | stop |

Voices: Apple (offline, free; get a Premium voice under System Settings → Accessibility → Spoken Content) or an AI voice
through OpenRouter. With the Apple voice, English text can go to Kokoro instead, a natural offline voice on the Neural
Engine (Kokoro-82M through FluidAudio; downloads about 770 MB once, into `~/.cache/fluidaudio`). Marked text can be put into spoken form by a small model first ("Natürlich lesen": formulas,
abbreviations, citations). On first launch Yap takes over Yappy's voice settings and key.

## Build

```sh
./build.sh            # build/Yap.app
./build.sh --install  # to /Applications, and start it
```

Then point at the notch and press **Verbinden**: Yap adds its hooks (marked `# yap`) to `~/.claude/settings.json`,
keeping a copy of the file as `settings.json.before-yap`.

Developer checks:

```sh
.build/debug/Yap parse < reply.txt          # what Yap reads from a reply
.build/debug/Yap along <transcript.jsonl>   # what reading along would read
.build/debug/Yap snapshot <folder>          # the island's views as PNGs, with sample data
```

## Files

| | |
|---|---|
| `Hook.swift` | the hook: events to the inbox, instructions and pending answers to Claude |
| `Agents.swift` | follows the inbox: session states, replies, reading along (`TranscriptTail`) |
| `Reply.swift` | the reply format (and Yappy's) |
| `Items.swift`, `ItemFile.swift` | open items: take, answer, send |
| `History.swift` | every summary, heard or not yet |
| `Diagram.swift` | the small diagrams a show: line describes |
| `FloatCard.swift` | the reading dragged away from the notch, and the flight between them |
| `Orca.swift`, `Projects.swift`, `Bots.swift` | `orca agent send / show`, Orca's project looks, Orca bots |
| `Reader.swift` | reading aloud, queue, word timing |
| `Island.swift`, `IslandViews.swift`, `BigView.swift`, `Focus.swift`, `Design.swift` | the notch window, its small and big views, focus mode |
| `Check.swift`, `ItemsCommand.swift` | `Yap check` (forks find done items) and `Yap list / done / add / merge` (the yap-check skill) |
| `Speech.swift`, `Kokoro.swift`, `Chunker.swift`, `ScriptWriter.swift`, `ClipPlayer.swift` | voices, sentences, spoken form, playback |
| `Markup.swift`, `Spoken.swift`, `MarkupView.swift` | Markdown in blocks, what the voice says for each, how the notch shows them |
| `Briefing.swift`, `BriefingExport.swift`, `BriefingVideo.swift` | briefing pages: open, play, keep, share with the voice inside or as a video |
| `Selection.swift` | marked text and its on-screen highlight |
| `Setup.swift`, `Settings.swift`, `SettingsWindow.swift` | hooks in Claude's settings, preferences |
| `Developer.swift`, `Snapshot.swift` | the developer checks above, and a few more |

## Briefings

On "Yap, zeig mir …" the session builds a narrated page (the yap-briefing skill); Yap opens it in the big notch and
reads it when you press play, the page following the voice. Every briefing is kept as one self-contained file in
`~/Documents/Yap Briefings`. "Teilen …" above the page (or right-click in the list) renders the sentences in Yap's voice
and writes "<name> (mit Ton).html" beside it: one file with the audio inside that plays, voice and all, in any browser,
to send to people without Yap. "Video" (or "Als Video fürs Handy …") makes "<name> (Video).mp4" instead: the page in
portrait, moving from sentence to sentence with the voice at Yap's tempo. AirDrop puts it straight into the phone's
Photos; it plays anywhere, where a page with a player in it doesn't (the Files app runs no scripts).

## License

Yap is released under the [MIT License](LICENSE).

## Third-party software

Yap builds on FluidAudio (Apache 2.0) and downloads the Kokoro-82M voice model (Apache 2.0) on first use. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for all of them and their licenses.
