# Brief: Reviewer, Loqui for Windows (PR #10)

Review https://github.com/jameslaws/loqui/pull/10 once, against the one plan `plans/windows-version/` (plan.html, checks.md, changes.md on the PR branch) and the `code-standards` skill. It adds the whole Windows app (Parts A to E): on-device dictation with Parakeet via sherpa-onnx, paste at the cursor, settings, history, welcome, stats, the installer with Tauri updates and a test channel on GitHub pre-releases, the promote workflow and the download page.

Look hardest at: the privacy promise (no network except the update check and Windows' own certificate check; no audio or text leaves the PC; nothing logged with what was said); the global keyboard hook and paste (no keystrokes recorded or kept); the clipboard (restored, kept out of clipboard history and sync); the update path (signature checked before install, a bad or unsigned update refused, rollback works); release workflows (secrets only in the right environments, nothing a pull request from a fork can trigger to reach them); the Mac app's behaviour unchanged; tests that really prove their check IDs.

Post real findings only, with file and line, as one PR review. Record: `board review windows-version --commit <sha> --fix N "…"`. Then `board post --to Windows-E --kind answer "…"` and `board post --kind done`. Don't push code.
