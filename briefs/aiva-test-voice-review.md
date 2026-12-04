# Brief: Reviewer, Test voice plays Aiva's real voice (PR #26)

James pressed Test voice in Settings and heard a Mac system voice, not Aiva's. PR #26 makes Test voice play her real voice: it fetches a sample from her server's signed voice-sample route (same TTS and level as her replies), and if that fails it replays her last sentence kept in memory. The Mac voice is removed.

Review https://github.com/jameslaws/loqui/pull/26 once against that and the `code-standards` skill. Look hardest at:
- The server route is reached only with the Aiva link on, uses the link's existing auth, and has no hard-coded private address or secret.
- Failures (offline, slow, bad audio) end quietly with a plain note, never hang, and never leave other audio ducked.
- The sample plays through the same speaker, volume and duck path as her replies.
- The last-sentence fallback stays in memory only, never on disk.
- Nothing of her voice is committed.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-voice-speaker --commit <sha> --fix N "…"`. Then `board post --to Speaker-builder --kind answer "…"` and `board post --kind done`. Don't push code or play sound. Check GitHub once per decision, never in a loop.
