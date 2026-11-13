# Brief: Builder, Loqui for Windows, Part E (launch) and the one PR

Build Part E from the one plan `plans/windows-version/` (plan.html draft 1, checks.md, changes.md on origin/plan/windows-version). Parts A to D are done and green on the feature branch **`windows-version`** (Part D: run 43342648640). Pull with `git pull --rebase origin windows-version`, push with `git push origin HEAD:windows-version`.

## James's words (2026-11-12), verbatim

"Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

"Do the whole thing and don't stop until my windows team members can use it."

Settled: no Microsoft signing yet (release notes and the download page say how to get past SmartScreen: More info, Run anyway; and that Smart App Control blocks unsigned apps); no Parallels; his Windows teammates test it. James's Ship in Aiva is the production gate; the Lead runs the promote afterwards. Don't make him wait a week: "when it goes public" now means when he presses Ship.

## The job

1. Part E: the download page, README, SECURITY, ROADMAP and CONTRIBUTING words, and the promote workflow, as the plan says. All Part E checks green (both Windows runners and the Mac). Try steps and shots in `plans/windows-version/try.md` / `built/`.
2. Then the whole plan's one PR: `windows-version` into `staging`. Its description lists what each part adds and links try.md. Every check in checks.md green, or listed with why not. `try.md` must cover every part and finish with the step a teammate takes: the link they open, what they click, what they see.
3. `board ready windows-version --commit <sha> --pr <url>` and ask me on the board for the one review (I open one from the other company). Fix real findings once, push once.
4. Merge lock, merge into staging, then prove the test channel on staging works end to end: the teammate link installs on a fresh Windows runner and updates itself. Post `merged` and `done` with the teammate link.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. Stop and post "stuck" after the same failure twice.
