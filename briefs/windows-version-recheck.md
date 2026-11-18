# Brief: Reviewer, fix-only recheck of Loqui for Windows (History retry)

Windows-review's recheck of PR #10 at 0d499ed left one thing to fix: the History screen's Retry wasn't wired (https://github.com/jameslaws/loqui/pull/10#pullrequestreview-5885756427). The builder fixed it in commit 930d618, now on `staging`.

Check only that fix: when history can't be read, the History screen shows the error and Retry; Retry reads again and shows the entries once the file is readable; there's a test that fails without the fix. Don't reopen anything else.

Record against the build as it is on staging now: `board review windows-version --commit <origin/staging head> --fix N "…"` (N = 0 if it's fixed). Then `board post --kind done`. Don't push code.
