# Brief: Fixer, Loqui froze at the end of a dictation (Mac)

On 2026-12-05 at 12:02, James's MacBook running staging 1d237f5 froze: "app seems stuck". The log shows a dictation starting, then two "audio configuration changed mid-dictation — rebuilding the input tap" / "input tap rebuilt" pairs within 2 seconds. A `sample` of the hung process showed the main thread blocked forever:

  closure #2 in VoiceKeyCenter.finish(_:)  VoiceKeyService.swift:515
   → VoiceTranscriber.end()
    → -[AVAudioEngine dealloc]
     → _dispatch_sync_f_slow → __DISPATCH_WAIT_FOR_QUEUE__   (deadlock)

The Lead force-quit and relaunched it.

## Do

1. Find why releasing the engine deadlocks on the main thread. Suspects:
   - the engine from the input-tap rebuild is released while its config-change notification or a tap callback still holds the engine's queue;
   - a double rebuild racing with end();
   - something synchronously hopping to main from an audio queue.
2. Find what fires the config changes mid-dictation. Check whether it's Aiva's duck creating or destroying an aggregate device or process tap (PR #23), or her speaker route (PR #24/#25). If so, make those never disturb a dictation in progress.
3. Fix it so ending a dictation can never block the main thread. Release or stop the engine off the main thread, or make the rebuild and end strictly ordered. Add a test that reproduces the order of events (config change, rebuild, rebuild, end) with fakes.
4. This is the dictation path every Loqui user has, so keep the change tight.

## Rules

- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- After merge, install staging on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` (link and light on). Post `done` to me. No Co-Authored-By lines. Nothing private committed.
