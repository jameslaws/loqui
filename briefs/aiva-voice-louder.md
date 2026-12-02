# Brief: Builder, Aiva's voice louder on the MacBook (Loqui)

James, this morning via work-system/Lead (#124511): Aiva's voice on the MacBook with F1 is "still too quiet... it's pretty soft... it still needs to be louder", even after the server reached its clean ceiling (-12.6 LUFS, -2 dBTP). The rest of the gain has to come from Loqui's player.

## What to change (Sources/loqui/AivaVoice.swift and around it)

- Play her speech through AVAudioEngine with a dynamics stage: a compressor or limiter (AUDynamicsProcessor / AVAudioUnitEffect, or the peak limiter) and about +8 to +10 dB of makeup gain. At 50% system volume she should sit clearly above other Mac audio, with no crackle or clipping (true peak under 0 dBFS at the output).
- Keep everything the current player does:
  - sentence queue and order
  - the hold before a sentence (play at time)
  - stop, finish and failure paths answering done
  - the output-delay alignment
  - the light's speaking pulse, now measured on the processed signal, in step with what's heard
  - the "only measure while the light is shown" rule from PR #20.
- The engine runs only while she speaks; nothing stays alive while she's silent. Handle the output device changing (headphones, AirPods) mid-reply.
- Only her voice gets louder; Loqui's other sounds are unchanged.

## Measure it

Render a real reply clip (today's server level) offline through the same chain, and report its integrated LUFS and true peak before and after in the PR. Tests: the chain keeps true peak below 0 dBFS on a hot clip; makeup gain is applied; level metering reads the processed signal; stop and finish still answer done.

## Rules

- Off unless the Aiva link is on (public default off). Nothing private committed.
- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- After merge, install staging on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` (link and light on), no hands-on check. Post `done` to me and work-system/Lead. No Co-Authored-By lines.
