# Brief: Planner, Loqui for Windows (idea plan series)

You are the Planner for a Windows version of Loqui. Read `AGENTS.md`, `PROJECT.md` (still the blank starter), `.agents/skills/INDEX.md`, then the core, crew, planning, stack-guide, access and design-slot skills. Then the product itself: `README.md`, `ROADMAP.md`, `BRAND.md`, `SECURITY.md`, `Sources/loqui/*.swift`, `release.sh`, `install.sh`, `.github/workflows/build.yml`, `docs/` (the download page and Sparkle appcast on GitHub Pages).

## James's words (2026-11-10), verbatim

"I need you to have it spin up a plan to create a Windows version of this product."

From Aiva's request: the Windows version should be the same product for Windows users. The plan works out how it's built, how it's signed, shipped and kept up to date, and how it's tested without a Windows machine on hand.

## What the Lead found

- Loqui is a Swift menu-bar app (about 3,700 lines): global shortcut (tap to toggle or hold to talk) through a system-wide key tap, on-device speech (SpeechAnalyzer on macOS 26, SFSpeechRecognizer below), paste at the cursor with a clipboard fallback, on-device cleanup (fillers, capitals, punctuation, a spelling dictionary, sentence healing), history with retention, a Recent menu, a stats window with a calendar period picker, onboarding, Sparkle updates.
- The repo is **public**, GPL v3. One release so far (v0.1, 2026-07-31). CI builds on GitHub's macos-26 runners. The README promises: no account, no server, no telemetry, and the only network request is the update check. ROADMAP: on-device is the product; cloud transcription is "not planned".
- No Windows machine is on hand. The Mini's own CI runner is Linux-only and refuses public repos; GitHub's hosted Windows runners are free for public repos. James's MacBook is reachable with `ssh macbook` when awake.
- `~/Developer/platform/PLACEMENT.md` lists Loqui as new: "where it runs is decided in its first plan". This series is Loqui's first plan, so step 1 decides it (for the Mac app as it ships today and for Windows) and records it there and in `PROJECT.md`.

## The problem

A Windows version that does what the Mac app does, for Windows users, with the same privacy promise. Work out and recommend:

- **How it's built:** language and UI framework, the on-device speech engine (Windows has no SpeechAnalyzer; check what's genuinely offline and good enough, its size and where the model comes from without breaking "the only network request is the update check"), the shortcut and paste-at-cursor equivalents, and how the cleanup rules stay identical between the two apps. Same repo or a new one.
- **How it's signed, shipped and updated:** code signing that avoids SmartScreen warnings (cost and what James must set up himself), the installer, auto-updates, where downloads live, how the download page and README change.
- **How it's tested with no Windows machine:** what CI proves on its own (including an end-to-end run: shortcut, audio, text appears in a real app), and how James tries it by hand at the checkpoint. Prove the uncertain parts with a short, time-boxed experiment before the plan promises them (planning rule 3), for example a throwaway GitHub Actions run on a Windows runner, and record what it showed.
- **Staging and production** for a desktop app: what "staging" means here (a pre-release channel?) and how to go back to the last working release.

Settle internal technical choices yourself against the stack guide (it has no Windows default: say so, and justify the choice). Anything with money, keys or accounts, or a real product choice, goes in the plan as a decision with your recommendation.

## Shape

This is bigger than a day, so write it as a **series**: several plans in the order they must ship, each sized for one builder in about a day, each in its own folder `plans/windows-<slug>/` on its own branch `plan/windows-<slug>`, pushed. Each plan.html carries:

```
<meta name="plan-idea" content="yes">
<meta name="plan-idea-from" content="idea-d714fcb4">
<meta name="plan-series" content="Loqui for Windows">
<meta name="plan-step" content="1">   (2, 3…)
```

plus `plan-series-short` (e.g. "Windows"). Each step leaves something James can see working. These are ideas: they land in James's Ideas, not Needs you, and nothing is built until he approves one. **Don't ask James questions while writing;** put open choices in the plans as decisions with recommendations. If something truly blocks you, post `--kind request --to Lead`.

## Plan rules (pass on to anyone you hand a plan to)

- Every plan starts from `~/Developer/playbook/templates/plan/plan.html` (v5.2.2). Copy it to `plans/<feature>/plan.html` and keep its sections, their ids and their order. Also `checks.md` (format from `templates/plan/checks.md`) and `changes.md`.
- Screens are pictures, never drawn in the plan; no styles, scripts or fonts. "Before" is the real Mac app (screenshots in `docs/assets/`, or from the MacBook); "after" is the Windows look drawn in a separate page and photographed into `plans/<feature>/shots/` (`~/Developer/playbook/templates/plan/shoot.mjs`). A desktop app has no phone size: say so instead.
- Before pushing a plan, run `node ~/Developer/playbook/scripts/plan-check.mjs plans/<feature>/plan.html` and fix everything it reports.

## Finish line

All steps of the series pushed on their branches, plan-check passing on each, then `board post --kind done` with the branch names and anything still open. Don't touch `main`. Clean up any build output you made.

You may decide alone: plan wording, how many steps and their order, internal technical choices you can justify. Needs James (as plan decisions): money, keys and accounts (code signing especially), anything that changes the privacy promise, where it runs.
