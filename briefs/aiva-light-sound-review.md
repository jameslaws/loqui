# Brief: Reviewer, Aiva's light follows the sound (PR #20)

Review https://github.com/jameslaws/loqui/pull/20 once against briefs/aiva-light-sound.md on branch main-lead of the Lead's worktree (`git -C ~/Developer/loqui-lead show main-lead:briefs/aiva-light-sound.md`; it quotes James's ask) and the `code-standards` skill.

Look hardest at:
- The listening swell follows the live mic level (fast attack, slow release, no jitter).
- The speaking pulse is in step with what's actually heard and looks the same at today's loudness and at about 16 dB louder.
- Decoding each sentence doesn't delay or break playback; check failures and stops mid-sentence.
- Mic metering adds no work to the recording path that could affect dictation.
- CPU: no per-sample main-thread work and nothing running while the light is hidden.
- Size 2.5x stays on screen on small displays.
- Reduce Motion; click-through and no focus stealing are kept.
- Nothing shows with the Aiva link off; nothing private committed.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-light-sound --commit <sha> --fix N "…"`. Then `board post --to Sound-builder --kind answer "…"` and `board post --kind done`. Don't push code. Check GitHub once per decision, never in a loop.
