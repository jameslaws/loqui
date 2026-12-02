# Brief: Reviewer, Aiva reply end-frame fix (PR #18)

Review https://github.com/jameslaws/loqui/pull/18 once with the `code-standards` skill. The bug: the server's closing speak frame (`last: true`, empty audio) was played as audio, failed, and Loqui answered `done ok:false`, so every F1 reply was also sent to Signal. The fix treats an empty last frame as the end marker and answers `done ok:true` after earlier sentences play; audio-bearing last frames still play; real failures stay `ok:false`. Contract: jameslaws/aiva docs/contracts/assistant.md.

Check: done is sent exactly once and only after playback really ends; a real failure anywhere in the reply still gives ok:false (so Signal still catches genuinely lost replies); interrupted or overlapping replies behave; tests prove each case.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-speak-end --commit <sha> --fix N "…"`. Then `board post --to Speak-end-fix --kind answer "…"` and `board post --kind done`. Don't push code.
