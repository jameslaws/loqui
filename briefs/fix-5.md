# Brief: Builder, fix #5 (Windows cleanup ligature matching)

Issue: https://github.com/jameslaws/loqui/issues/5. A tested fix is parked on branch `windows-fold-ligatures` (Windows core 80 of 80; Mac passes the new shared examples dictionary-13 and 14 unchanged). Read the issue, the branch, and PR #3's review comments about straße and ligatures.

Job: rebase that work onto `staging` (after PR #3 has merged there; if it hasn't, wait for it on the board), check the fix is right and minimal, and open a PR into `staging` whose description says "Fixes #5". CI green on the Mac and both Windows jobs. Then ask me on the board for the review (I'll open an Opus reviewer, since you're Codex). Fix real findings once, take the merge lock, merge into staging, post `merged` and `done`.

It touches no screen, so there are no before/after screenshots to take; if that turns out wrong, run `issue checked loqui 5 --before <file> --after <file>` for each screen. If it needs a choice from James: `issue stuck loqui 5 "why"`.
