# Brief: Planner, overview plan for "Loqui for Windows"

A first Planner wrote "Loqui for Windows" as six idea plans, each on its own branch: plan/windows-groundwork, plan/windows-dictation, plan/windows-settings, plan/windows-stats, plan/windows-release, plan/windows-launch (steps 1 to 6, plan-series "Loqui for Windows"). Read all six (plan.html, checks.md, changes.md, shots/) with `git show origin/plan/<branch>:plans/<folder>/...`. That session has finished.

## James's words (2026-11-10), verbatim

"I need you to have it spin up a plan to create a Windows version of this product."

"How can I review it and refine it if it doesn't show up as a proper plan under my needs you section. The steps and the series don't give me anything to review or comment on."

## The problem

James needs one plan he can open from Needs you, read, comment on and approve. Aiva supports this as a series overview: a plan with `plan-step` "overview" lands in Needs you as "Series overview · one yes builds the series", and its yes builds the steps in order.

Write `plans/windows-version/plan.html` (plus `checks.md` and `changes.md`) on its own branch `plan/windows-version`, pushed. Meta:

```
<meta name="plan-series" content="Loqui for Windows">
<meta name="plan-step" content="overview">
<meta name="plan-series-short" content="Windows">
<meta name="plan-idea-from" content="idea-d714fcb4">
```

and **no** `plan-idea` meta, so it lands in Needs you, not Ideas. Mark `plan-risk` honestly (step 5 spends money and makes a key).

It holds the whole picture in James's terms, built from the six steps (don't invent new scope): what he and Windows users get, the six steps in order with what he can see after each, how it's tested without a Windows PC, how it's signed, shipped and updated, and where Loqui runs. Gather every decision from the six steps in one place, each with its recommendation: signing ($9.99 a month), the Windows update key, Parallels on the MacBook (about $100 a year), the speech model and the roughly 500 MB installer, Tauri, same repo, Windows 11 only, the default shortcut, the clipboard, start at sign-in, the test channel, one download page, the version number, when it goes public. Reuse the step plans' pictures (copy the shots you need into `plans/windows-version/shots/`). The checklist holds the series' main outcomes, one per step, with stable IDs.

Keep the six step plans as they are. If writing the overview shows a step is wrong, note it in the overview's changes.md and tell me; don't edit the steps.

## Plan rules

- Start from `~/Developer/playbook/templates/plan/plan.html` (v5.2.2); keep its sections, their ids and their order. checks.md format from `templates/plan/checks.md`.
- Screens are pictures in `shots/`; no styles, scripts or fonts in the plan. A desktop app has no phone size: say so.
- Before pushing, run `node ~/Developer/playbook/scripts/plan-check.mjs plans/windows-version/plan.html` and fix everything it reports.
- Plain English for James: no jargon, no em dashes.

## Finish line

Pushed, plan-check passing, then confirm it shows: `curl -s http://127.0.0.1:4110/api/plans/loqui/windows-version` answers (Aiva reads GitHub about once a minute). Then `board post --kind done` with https://projects.jameslaws.work/project/loqui/plan/windows-version. Don't ask James anything; if blocked, `board post --kind request --to Lead`.
