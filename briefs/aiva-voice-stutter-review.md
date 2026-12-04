# Brief: Reviewer, Aiva voice stutter fix (PR #25)

James heard Aiva's voice stutter ("chunking... a weird buffering problem") after PR #24 put her on the MacBook speakers while the Mac plays to AirPlay. Speaker-builder found the cause: her engine reports an "output changed" note just after starting. #24 restarted on every such note, and each restart set off another, about 5 times a second. The fix: only a stopped engine starts over.

Review https://github.com/jameslaws/loqui/pull/25 once, against that and the `code-standards` skill. Look hardest at:
- A real device change (headphones plugged in, speaker gone, lid closed) still recovers. She is never left silent, and other audio is never left ducked.
- No restart loop is left on any path.
- The test proves the loop is gone.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-voice-speaker --commit <sha> --fix N "…"`. Then `board post --to Speaker-builder --kind answer "…"` and `board post --kind done`. Don't push code or play sound. Check GitHub once per decision, never in a loop.
