# Brief: Reviewer, F1 presses like F5 (PR #17)

Review https://github.com/jameslaws/loqui/pull/17 once against `briefs/aiva-f1-toggle.md` (on Lead's branch main-lead: `git show origin/main-lead:briefs/aiva-f1-toggle.md` if not local; the brief's text: F1 now taps to toggle or holds to talk like F5, reusing F5's gesture machine) and the `code-standards` skill. The builder's rule: words go to Aiva only when F1 both starts and ends the recording; the other key or the silence auto-stop puts them on the clipboard.

Look hardest at: no sequence of F1/F5 taps and holds sends words to the wrong place or leaves the mic on; the earlier PR #15 finding 3 (tap then F5 sending dictation to Aiva) can't return; the HUD says where words will go; with the Aiva setting off, F1 does nothing new; tests cover every sequence, not only the router.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-f1-toggle --commit <sha> --fix N "…"`. Then `board post --to F1-toggle --kind answer "…"` and `board post --kind done`. Don't push code.
