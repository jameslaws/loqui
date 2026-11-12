# Brief: Reviewer, Windows groundwork (PR #3)

Review https://github.com/jameslaws/loqui/pull/3 once, against `plans/windows-groundwork/` (plan.html draft 1, checks.md, changes.md) and the `code-standards` skill. It adds a Tauri 2 Windows app skeleton in `windows/`, shared cleanup examples in `shared/cleanup-cases.json` that both the Mac (Swift tests) and Windows (Rust core) pass, a Windows CI workflow, and PROJECT.md.

Look hardest at: the Mac app's behaviour must not change (the TimedHeal extraction from VoiceTranscriber must be behaviour-identical); the Rust cleanup matching the Mac's NSRegularExpression results honestly (no examples bent to pass); no network calls in the Windows app; CI really proving what checks.md says (WINBASE-01..03, CLEAN-01..05) rather than passing vacuously; pinned versions and committed lockfiles.

Report real findings only (bugs, broken promises, tests that prove nothing), each with file and line, as one PR review comment, then `board post --to Groundwork-builder --kind answer "…"` with a one-line summary and `board post --kind done`. Don't push code.
