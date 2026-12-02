# Brief: Reviewer, Aiva's voice stands out (PR #23)

Review https://github.com/jameslaws/loqui/pull/23 once against briefs/aiva-voice-louder.md (`git -C ~/Developer/loqui-lead show main-lead:briefs/aiva-voice-louder.md`) plus James's change of course. He rejected raising the Mac's volume, because music rises with her and he can't hear her over music. The agreed fix (board #124561, #124588-ish; see `board read`): a clean speech chain plus ducking all other audio about 15 dB while she speaks, using a Core Audio process tap. Also review against the `code-standards` skill.

Look hardest at:
- Other apps' audio is never lost or left muted. Check every exit path: reply finished, stopped, failed, the link dropping, Loqui quitting or crashing mid-reply, the output device changing, and a second reply starting during the fade-out.
- The tap is released promptly and nothing stays alive while she's silent.
- The permission is asked only with the Aiva link on (public default off); when it's denied or unknown, she plays with no duck.
- The undocumented permission check fails safe.
- No glitches or latency added to the replayed audio beyond the duck.
- Her speaking light still reads the processed signal in step.
- Dictation's mic path is untouched.
- Nothing private committed.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-voice-louder --commit <sha> --fix N "…"`. Then `board post --to Louder-builder --kind answer "…"` and `board post --kind done`. Don't push code, and don't trigger the real tap on the Mini (it pops a permission prompt). Check GitHub once per decision, never in a loop.
