# Brief: Builder, Installer, updates and a test channel for Windows (Loqui for Windows, step 5 of 6)

Build `plans/windows-release/` as approved (plan.html, checks.md, changes.md on origin/plan/windows-release, current draft). Earlier steps are on staging: read them and the series overview (origin/plan/windows-version) so this fits; build only step 5.

## James's words, verbatim

2026-11-12: "Okay, I've given the go ahead to build this thing. Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

Later the same day: "Why did the get something to ship if this wasn't done. Do the whole thing and don't stop until my windows team members can use it."

Signing: he chose no Microsoft signing for now ("only do that when we're ready"): build signing as a switch that stays off, and say in the release notes how a tester gets past the SmartScreen warning. No Parallels: his Windows teammates test the finished series; prove every check on GitHub's Windows runners.

## Finish line

- Feature branch `windows-release` from `staging`, PR into **staging**. All checks green on the Mac and both Windows jobs.
- In the same PR: `plans/windows-release/try.md` (format as in `plans/windows-groundwork/try.md` on staging) and its screenshots in `plans/windows-release/built/`, taken on the runners.
- `board ready windows-release --commit <sha> --pr <url>`, then ask me on the board for the review (I open one from the other company). Fix real findings once, push once.
- Take the merge lock, merge into staging, post `merged` and `done`. No checkpoint to James; keep moving.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. Claim your files on the board; another step may be building beside you. Stop and post "stuck" after the same failure twice.
