# Brief: Builder, Aiva's light listens harder (Loqui)

James tried PR #20 (staging 7e6bf51, on his MacBook). His verdict via work-system/Lead (#124153): speaking is perfect, keep it. Listening is too weak: "I don't think it pulses very sensitive to my sound, but it does a little bit... when I'm talking, how the orb listens or responds to the volume of my voice is less good."

## What to change: listening only

- Auto-gain the mic level to his actual speaking range. Track an adaptive floor (room noise) and ceiling (his loud syllables) over the last few seconds instead of using fixed thresholds, and map his voice across the whole range between them.
- Use a bigger swell range and a faster attack, so syllables visibly push it. Keep the release smooth so it breathes rather than jitters. Silence must still look clearly quieter than speech; don't let auto-gain blow up room noise when he's quiet.
- Don't touch speaking or thinking.
- Keep it CPU light, measured only while shown, and gentle under Reduce Motion.

Tests: the same speech at a quiet mic and a loud mic gives a similar swell; room noise alone stays low; the attack is faster than before.

## Rules (Loqui is public)

- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- After merge, install staging on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` (as for PR #20, link and light on). No hands-on check. Post `done` to me and work-system/Lead. No Co-Authored-By lines. Nothing private committed.
