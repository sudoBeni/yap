# Yap

macOS notch app (Swift package, `Sources/Yap/`) that reads coding agents' replies aloud and handles what they leave
open. Build and install with `./build.sh --install`. How it fits together: README.md.

- The hook (`Yap hook`, `Hook.swift`) runs inside Claude Code on every event: keep it fast and never block or fail
  loudly. It must not touch AppKit.
- The hook and the app share `items.json`; write it only through `ItemFile.update` (it locks).
- No screen recording here: check UI changes with `.build/debug/Yap snapshot <folder>` and look at the PNGs.
- UI text is German; code and comments English.
