# Brief: Reviewer, Windows dictation tail fix (PR #14)

Review https://github.com/jameslaws/loqui/pull/14 once, against `plans/windows-version/` (checks.md DICT-04, changes.md's new entry) and the `code-standards` skill. It (1) keeps a short last word said within about 0.3 s of releasing the shortcut, which Windows used to drop, with a regression test; (2) changes DICT-04's clip to end "Have a good weekend." because the model hears "talk" as "tal" 3 times in 10 with all audio present; (3) adds a log-based check that no audio is lost at the end.

Check: the fix really keeps the tail without adding delay or double text; the regression fails without the fix; DICT-04 still proves the tail is kept (not loosened); nothing logged contains what was said beyond what the plan allows.

Post real findings only, with file and line, as one PR review. Record: `board review windows-tail-fix --commit <sha> --fix N "…"`. Then `board post --to Fix-tail --kind answer "…"` and `board post --kind done`. Don't push code.
