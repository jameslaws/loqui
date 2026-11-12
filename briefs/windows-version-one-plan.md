# Brief: Planner, merge "Loqui for Windows" into one plan

James (2026-11-12, via Lead Aiva): "no more features split into series of plans built over days. The Windows version should be ONE plan, built in one go: its parts listed inside the plan for builders on one feature branch, one review, one try, one ship."

Today "Loqui for Windows" is a series: an overview (`plans/windows-version/` on origin/plan/windows-version, plan-step "overview") and six step plans on origin/plan/windows-groundwork, -dictation, -settings, -stats, -release, -launch. James approved the series. Step 1 (groundwork) is already live on main and staging; step 2 (dictation) is being built right now by Dictation-builder.

## The job

Rewrite `plans/windows-version/plan.html` on branch plan/windows-version as **one plan built in parts**, per Aiva's rule for an overview rewritten as one plan:
- Remove `plan-series`, `plan-step` and `plan-series-short`. **Keep `plan-draft` at its current number** so James's yes stands. Keep plan-idea-from; no plan-idea.
- Keep the template's sections, ids and order (v5.2.2, `~/Developer/playbook/templates/plan/plan.html`).
- "For the agents" lists the parts in build order, each with its checks, files it owns, and what it depends on: Part A dictation (from step 2), B settings/history/welcome (3), C stats (4), D installer, updates and test channel (5), E launch (6). Say which parts can run side by side (C and D after B). Groundwork is done: say so in one line. All parts build on **one feature branch, `windows-version`** (already created from staging), with one PR into staging, one review, one try.md with built/ screenshots, one ship.
- Bring in the step plans' build notes, decisions and screen pictures (copy shots), so builders need nothing else. Decisions James already settled: no Microsoft signing for now (a switch that stays off; release notes say how to get past SmartScreen); no Parallels (his Windows teammates test the result); step 5's fixes (0.0.x drill versions). The finish line is "James's Windows teammates can install it from a link and it updates itself".
- `checks.md`: every check ID from steps 2 to 6, unchanged IDs, one file.
- `changes.md`: one entry saying the series became one plan and why, with James's words.
- `node ~/Developer/playbook/scripts/plan-check.mjs plans/windows-version/plan.html` passes. Push.

Don't touch the step plans' branches. Then `board post --kind done` with the link https://projects.jameslaws.work/project/loqui/plan/windows-version. Don't ask James anything; if blocked, `board post --kind request --to Lead`.
