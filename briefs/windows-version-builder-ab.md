# Brief: Builder, Loqui for Windows, Parts A (finish) and B

Build from the one plan `plans/windows-version/` (plan.html draft 1, checks.md, changes.md on origin/plan/windows-version). Read it whole: "For the agents" lists Parts A to E. Everything builds on the one feature branch **`windows-version`** (pull with `git pull --rebase origin windows-version`, push with `git push origin HEAD:windows-version`; never check the shared branch out locally as your own branch).

## James's words (2026-11-12), verbatim

"Okay, I've given the go ahead to build this thing. Go ahead and build it entirely until there's something for one of my, team members who use Windows can install it and test it. You can ship it all the way to production at that point because I need to actually give somebody that they can install it and test it completely and then give me feedback of what needs to be changed."

"Why did the get something to ship if this wasn't done. Do the whole thing and don't stop until my windows team members can use it."

## Where it stands

- Groundwork is live. **Part A (dictation)** was built by Dictation-builder (session now ended) and pushed to windows-version at 26eabe0; its Windows check run was in progress (https://github.com/jameslaws/loqui/actions?query=branch%3Awindows-version). Finish A: make every Part A check green on both Windows runners and the Mac, and add its try steps and runner screenshots under `plans/windows-version/try.md` and `plans/windows-version/built/` (format as `plans/windows-groundwork/try.md` on staging).
- Then build **Part B** (settings, history, welcome) on the same branch, checks green the same way, try steps and shots added.

No separate PRs, reviews or merges per part: one PR from windows-version into staging comes at the end, with one review. Post `done` for A+B when both are green on the branch, so I can start C and D beside each other.

You may decide alone: anything inside the plan. Needs me: anything that changes what the plan promised, new accounts or keys, money. Claim your files on the board. Stop and post "stuck" after the same failure twice.
