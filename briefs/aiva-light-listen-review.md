# Brief: Reviewer, Aiva's light listens harder (PR #21)

Review https://github.com/jameslaws/loqui/pull/21 once against briefs/aiva-light-listen.md (`git -C ~/Developer/loqui-lead show main-lead:briefs/aiva-light-listen.md`; it quotes James's ask) and the `code-standards` skill.

Look hardest at:
- Auto-gain tracks a real floor and ceiling over the last few seconds. Quiet and loud mics give a similar swell. Room noise alone stays low, with no pumping up of silence at the start or during pauses.
- The attack is fast and the release smooth, with no jitter.
- Speaking and thinking are truly unchanged.
- Mic metering adds nothing to the recording path that could affect dictation.
- CPU: nothing runs while the light is hidden or turned off.
- Reduce Motion is kept; nothing private is committed.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-light-listen --commit <sha> --fix N "…"`. Then `board post --to Listen-builder --kind answer "…"` and `board post --kind done`. Don't push code. Check GitHub once per decision, never in a loop.
