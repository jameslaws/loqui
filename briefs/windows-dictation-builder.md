# Brief: Builder, Dictation on Windows (Loqui for Windows, step 2 of 6)

James started step 2. Build `plans/windows-dictation/` as approved: plan.html at draft 1 (commit 872adbc3bf6de97f874d93ba0b965e4818b94b72), checks.md and changes.md. Step 1 (windows-groundwork) is live: `windows/`, `shared/cleanup-cases.json`, `windows.yml`, PROJECT.md. The series overview is on origin/plan/windows-version; read it so this fits the steps after, but build only step 2.

## James's words (2026-11-12), verbatim

"Okay, I've given the go ahead to build this thing. Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

On signing he chose to go without Microsoft's signing for now ("only do that when we're ready"). On hands-on testing: a Windows teammate will test the finished series, so don't depend on Parallels; prove each check on GitHub's Windows runners (the experiment in this plan's folder shows how).

## Finish line

- Feature branch `windows-dictation`, PR into **staging** (not main). All checks green on the Mac and both Windows jobs.
- In the same PR: `plans/windows-dictation/try.md` (one `## What to do` per step with `Where:`, `See:`, `Shots: built/…png`, optional `Checks:`) and its screenshots in `plans/windows-dictation/built/`, taken on the runners. Aiva won't bring it to James without them. Copy the format from `plans/windows-groundwork/try.md` on staging.
- Then `board ready windows-dictation --commit <sha> --pr <url>` and ask me on the board for the review; I open a reviewer from the other company. Fix real findings once, push once.
- Take the merge lock, merge into staging, post `merged` and `done` with the PR link.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. The speech model is large: keep it out of git history (download it in CI from its pinned source with a checksum, as the plan says). Stop and post "stuck" after the same failure twice.
