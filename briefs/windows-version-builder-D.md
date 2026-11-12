# Brief: Builder, Loqui for Windows, Part D (installer, updates and test channel)

Build Part D from the one plan `plans/windows-version/` (plan.html draft 1, checks.md, changes.md on origin/plan/windows-version). Read it whole. Parts A (dictation) and B (settings, history, welcome) are done and green on the feature branch **`windows-version`** at 0b65de9. Another builder is doing Part C beside you on the same branch: claim your files on the board, keep to your part's files, and talk to it on the board where you meet (the tray menu and Settings are shared).

Pull with `git pull --rebase origin windows-version`, push with `git push origin HEAD:windows-version`; never check the shared branch out as your own.

## James's words (2026-11-12), verbatim

"Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

"Do the whole thing and don't stop until my windows team members can use it."

Settled: no Microsoft signing for now (a switch that stays off); no Parallels; his Windows teammates test the result.

## Finish line

Every Part D check green on both Windows runners and the Mac, on windows-version. Add your try steps and runner screenshots to `plans/windows-version/try.md` and `built/`. No separate PR or review: one PR and one review for the whole plan come after Part E. Post `done` for Part D.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. Stop and post "stuck" after the same failure twice.
