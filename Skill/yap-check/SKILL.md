---
name: yap-check
description: Check which of Yap's open items (the decide/todo points sessions left in Yap) are already done, and tick them off, by asking a read-only fork of each session that wrote them, in the folder (worktree) it ran in. The sessions themselves stay as they are and their context isn't filled. Also list, close, add and merge items by hand (`Yap list/done/add/merge`). Use it when the user asks to check, clean up or review Yap's open points or todos ("check die offenen Punkte", "was ist schon erledigt", "räum die Yap-Todos auf"), or when a bot runs it on a schedule.
---

# Check Yap's open items

Yap keeps the points sessions leave open (`decide:` and `todo:` in their Yap block) in one list. Many
get done without anyone reporting them. This skill finds out which, without touching the sessions.

## How it works

`Yap check` goes through the open items, grouped by the session that wrote them. For each session it
resumes that session as a fork, headless, in the folder the session ran in (so a worktree is checked
as a worktree):

    claude -p --resume <session> --fork-session --no-session-persistence (read-only tools)

The fork knows the whole conversation, so it knows what each point meant, and it looks at the code
and git. It answers only which points are done, with a sentence of evidence. Yap ticks those off
("Geprüft: …"). The fork gets a new id and isn't saved; the original session is not changed and
gets nothing added to its context. Yap's hook ignores the fork, so nothing is read aloud.

## Run it

```
/Applications/Yap.app/Contents/MacOS/Yap check --dry-run   # look first: what would be ticked off
/Applications/Yap.app/Contents/MacOS/Yap check             # tick off what is done
```

Options: `--root <repo>` only this project (any folder inside it), `--session <id>` only one
session, `--model <model>` the model for the forks (e.g. `sonnet`, cheaper; default: the session's).

It runs one fork after the other and can take a few minutes; run it in the background when there are
many sessions. Each fork re-reads its session, which costs tokens for long sessions (mostly cached).

Steps:
1. Unless the user asked to tick off right away, run with `--dry-run` first and show the result.
2. Then run without it (or let the user decide which to keep open).
3. Report in a few lines: how many were ticked off, which stay open, which sessions were skipped
   (session not found, folder gone) and why.

## By hand: list, close, add, merge

For tidying up beyond what the forks find (duplicates, outdated points, a clearer wording):

```
Y=/Applications/Yap.app/Contents/MacOS/Yap
$Y list [--root <repo>] [--all] [--json]          # open items (with --all also closed ones of the last week)
$Y done <#ref>... [--note '…'] [--root <repo>]    # close, with a note shown in Yap
$Y add --root <repo> --kind todo|decide --title '…' [--detail '…']
$Y merge <#ref>... --title '…' [--detail '…'] [--kind todo|decide] [--root <repo>]
```

- `merge` closes the given items ("Zusammengelegt in #xy12: …") and creates one new item in their
  project. It keeps their session if they all came from the same one; the kind is `decide` if any of
  them was a decision, unless `--kind` says otherwise. All items must be from one project.
- Refs can be given one per argument or together in one ("#ab12 #cd34" or "#ab12,#cd34").
- A ref that is unknown or no longer open stops the command before anything changes; one that is
  ambiguous across projects needs `--root`.
- `add` doesn't duplicate: an open item with the same title in that project is reported instead.
- Write `--title` like the agents do in a Yap block: what to do or decide, under ten words, in the
  user's language; the details (where, how, why) go in `--detail`.

These commands write through the same lock as the app and its hook, and the running app shows the
change at once (answers being typed in Yap are kept). Never edit Yap's `items.json` directly.

## As a bot

A bot (e.g. an Orca bot on a schedule) can run `Yap check` daily and report the result: its reply is
read aloud by Yap. Use `--model sonnet` there to keep it cheap.
