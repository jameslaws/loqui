# Brief: Reviewer, dictation freeze fix (PR #27)

Loqui on James's MacBook froze at the end of a dictation. The main thread was deadlocked in `-[AVAudioEngine dealloc]`, called from VoiceTranscriber.end(), right after two "audio configuration changed mid-dictation, rebuilding the input tap" events. The fixer found the cause: a Bluetooth headset switching out of mic mode as the dictation ended. PR #27 stops and releases engines off the main thread, and rebuilds the mic only on its own engine's changes. The full brief: `git -C ~/Developer/loqui-lead show main-lead:briefs/dictation-freeze-fix.md`.

Review https://github.com/jameslaws/loqui/pull/27 once, against that and the `code-standards` skill. This is the dictation path every Loqui user has. Look hardest at:
- No path can still block the main thread.
- Releasing the engine off main can't race with a tap callback or a rebuild: no use-after-release, no lost final audio, no double end.
- A real device change mid-dictation (headset connects or disconnects, AirPods) still keeps the dictation going.
- The last words before the stop are kept.
- The test reproduces the original event order.

Post real findings only, with file and line, as one PR review. Record: `board review dictation-freeze-fix --commit <sha> --fix N "…"`. Then `board post --to Freeze-fixer --kind answer "…"` and `board post --kind done`. Don't push code. Check GitHub once per decision, never in a loop.
