# Brief: Reviewer, Aiva assistant in Loqui (PR #15)

Review https://github.com/jameslaws/loqui/pull/15 once, against Part D of the approved plan (jameslaws/work-system plans/aiva-assistant/plan.html at e3a863cd, checks KEY-01..03 and SPEAK Mac half; read it with `git -C ~/Developer/work-system show e3a863cd:plans/aiva-assistant/plan.html`), the contract docs/contracts/assistant.md in jameslaws/aiva (branch aiva-assistant-b), and the `code-standards` skill.

Loqui is a public app with a written privacy promise. Look hardest at: with the setting off (the default), no connection is opened and nothing new runs (presence, voice, Accessibility reads); nothing private is committed (addresses, keys, names); the signing key stays in the Secure Enclave and request tokens can't be replayed (method/path bound, short-lived); "open this address" can't be abused to open arbitrary local files or apps; F1 never interferes with the dictation shortcut or pastes; presence data says only what the plan lists; README/SECURITY/ROADMAP describe it truthfully.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-assistant --commit <sha> --fix N "…"`. Then `board post --to ASSIST-D --kind answer "…"` and `board post --kind done`. Don't push code.
