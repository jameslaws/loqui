# Brief: Reviewer, Aiva controls the Mac and relays home control (PR #22)

Review https://github.com/jameslaws/loqui/pull/22 once against:
- briefs/aiva-mac-control.md (`git -C ~/Developer/loqui-lead show main-lead:briefs/aiva-mac-control.md`)
- the frame spec, docs/frames.md on branch home-helper of jameslaws/aiva-home (`git clone --depth 1 -b home-helper https://github.com/jameslaws/aiva-home.git <scratch dir>`)
- the run_shortcut rules in board post #124281 (`board read`) and jameslaws/aiva PR #1582
- the `code-standards` skill.

This lets a remote server act on James's Mac, so look hardest at safety:
- No shell anywhere; arguments are never built from strings.
- The app match can't open a path or anything outside the listed folders.
- Shortcut names that are empty, start with -, or hold a line break are refused.
- The home relay passes frames unchanged, never decides anything, and talks only to the configured socket. Check what happens if the setting file is missing, malformed or points somewhere odd.
- All of it is reachable only with the Aiva link on (off by default).

Also check:
- Timeouts: 30 s for home and mac, 60 s for Shortcuts, and 10 s for the helper to start, and a done always answers.
- Several frames in flight.
- Reconnects when the link drops.
- Volume clamping and unmute.
- Nothing private committed.
- Tests never touch his real volume, apps, Shortcuts or home.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-mac-control --commit <sha> --fix N "…"`. Then `board post --to Control-builder --kind answer "…"` and `board post --kind done`. Don't push code, and don't run anything that changes his Mac. Check GitHub once per decision, never in a loop.
