# Brief: Builder, Windows groundwork (Loqui for Windows, step 1 of 6)

James approved the series "Loqui for Windows" and started step 1. Build `plans/windows-groundwork/` as approved: plan.html at draft 1 (commit ee07b37840326f242ece7048000384ae00b6e374), its checks.md and changes.md. The series overview is `plans/windows-version/` (on origin/plan/windows-version); later steps are on plan/windows-dictation, -settings, -stats, -release, -launch. Read the overview so your groundwork fits what comes next, but build only step 1.

## James's words (2026-11-12), verbatim

"Okay, I've given the go ahead to build this thing. Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

## The job

Turn every check in the plan's checks.md green (WINBASE-01 to 03, CLEAN-01 to 05, PLACE-01, LOOK-01), following the plan's "For the agents" section: the shared cleanup examples both apps pass, `windows/` (Tauri 2, Rust core crate, React/Vite UI, design tokens), `swift test` for the Mac, `windows.yml` on GitHub's windows-latest and windows-11-arm runners with screenshots uploaded, PROJECT.md filled in, and the PLACEMENT.md change committed in `~/Developer/platform` (its own repo: commit there on a branch and push it, then post me the PR). The Mac app's behaviour must not change.

No Windows machine exists here: the GitHub runners are your Windows. The repo is public, so those runners are free; keep full runs in CI, not on the Mini. Rust core tests may run on the Mini.

## Finish line

Feature branch `windows-groundwork`, PR into `main`, all checks green (Mac and both Windows jobs), with the runner screenshots linked in the PR. Then the review: ask me on the board and I'll open a Codex reviewer. Fix real findings, push once. Then take the merge lock, merge, and post `merged` and `done` with the PR link and the screenshot links (the "what to try" for James is the PR's checks page). Merging to main ships nothing to Mac users (release.sh is manual), so it's safe.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. Stop and post "stuck" after the same failure twice.
