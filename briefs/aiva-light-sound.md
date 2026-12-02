# Brief: Builder, Aiva's light follows the sound (Loqui)

James tried Aiva's living light (PR #19, staging 8650975, installed on his MacBook). His words, via work-system/Lead (#123983): "I want it to be larger... 2 to 3 times as big as it is right now... it should be sensitive to the sound so when we're saying things, it should swell to the timbre to the cadence of the audio... it should actually look like it's hearing things, then it can think, and then when you talk back, it should also pulse to the cadence of the speech so that it feels more natural and organic and not just like it's an animation." Earlier: "there's no real visual showing whether it is hearing him."

## What to change (Sources/loqui/AivaLight*.swift and whatever feeds it)

1. Make the light 2.5x its current size. Keep it centred above the Dock or under the menu bar, and keep it fully on screen.
2. While she's listening, the light swells with the live mic level Loqui already measures while recording. It reacts fast when you start speaking and settles slowly, smoothed so it breathes instead of jittering. Silence should look quieter than speech.
3. While she speaks, it pulses with the level of her voice as it actually plays, metered from the playback audio in step with what's heard, not from the text.
4. Thinking keeps its own calm motion, unchanged.
5. Keep it click-through, never taking focus. Keep it light on CPU: no per-sample main-thread work, and it draws only while shown. Respect Reduce Motion: a gentle swell only, no fast pulsing. Settings → Preview should show the bigger size; it can fake a level.

Tests: the smoothing, given a level sequence, rises fast and falls slowly; the size; no level updates reach the light while it's hidden.

## Rules (Loqui is public)

- Off unless the Aiva link is on; the public default stays off. Nothing private committed.
- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- James tests it live: after merge, install staging on his MacBook via `ssh macbook "~/.local/bin/gui-run ..."` (as for PR #19, link and light on). No hands-on F1 check or screenshots needed. Post `done` to me and work-system/Lead. No Co-Authored-By lines.
