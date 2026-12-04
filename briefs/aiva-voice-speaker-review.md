# Brief: Reviewer, Aiva speaks through the MacBook's speakers (PR #24)

Review https://github.com/jameslaws/loqui/pull/24 once against briefs/aiva-voice-speaker.md (`git -C ~/Developer/loqui-lead show main-lead:briefs/aiva-voice-speaker.md`) and the `code-standards` skill.

Look hardest at:
- She plays on the chosen device at her own volume. The system output device and the system volume are never changed.
- Ducking still lowers music on the other device (HomePod/AirPlay) and never mutes her own device.
- Fallback when the chosen device is missing or disappears mid-reply (lid closed, unplugged): she is never silent, and other audio is never left ducked or muted.
- The light pulse stays in step with the chosen device's latency.
- The setting persists; Test voice uses the chosen device and level.
- Settings follow the existing look and are accessible in light and dark.
- Everything is reachable only with the Aiva link on; nothing private committed; tests never touch real output.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-voice-speaker --commit <sha> --fix N "…"`. Then `board post --to Speaker-builder --kind answer "…"` and `board post --kind done`. Don't push code or play sound. Check GitHub once per decision, never in a loop.
