# Brief: Reviewer, fix #5 (PR #6)

Review https://github.com/jameslaws/loqui/pull/6 once, against issue #5 and the `code-standards` skill. It makes the Windows cleanup's dictionary matching fold ligatures and ß at every point (e.g. "office" matches "oﬀice" and "ofﬁce"), as the Mac's NSRegularExpression does, with shared examples dictionary-13 and 14.

Check: the Mac and Windows really agree (no examples bent to pass); no slowdown on ordinary text (the pattern size doesn't blow up on long dictionaries); nothing else in cleanup changes.

Post real findings only, with file and line, as one PR review comment. Record it: `board review fix-5 --commit <sha> --fix N "…"` (N = 0 if nothing to fix). Then `board post --to Fix-5 --kind answer "…"` and `board post --kind done`. Don't push code.
