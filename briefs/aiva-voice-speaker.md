# Brief: Builder, Aiva always speaks through the MacBook's speakers (Loqui)

James, via work-system/Lead and aiva-voice/Lead (#127715): "when you talk to me, always talk through the MacBook Pro speakers at a certain volume, even if something's playing on the HomePod mini."

## What to change (AivaSpeaker / AivaVoice.swift and the PR #23 engine)

- Her spoken replies play on a chosen output device. Set it directly on the AVAudioEngine output unit, whatever the Mac's current output is (AirPlay, HomePod, headphones). The default is the built-in speakers. Don't change the system output device, the system volume, or what's playing.
- She plays at her own volume, set in Loqui and applied in her chain, independent of the system volume. Default is a sensible level, about 70%, so she's clearly audible.
- Ducking (PR #23) still lowers the other audio wherever it plays, e.g. music on the HomePod, while she speaks. Make sure the tap and duck still target the device the music is on, and never her own device in a way that mutes her.
- If the chosen device is missing (lid closed in clamshell mode, so no built-in speakers; or unplugged), fall back to the current default output and log it. Never go silent.
- Aiva settings get a visible Speaker picker (MacBook speakers by default, plus "Same as the Mac" and the other output devices), a Volume slider, and a Test voice button that plays a short sample at that level on that device. Follow the existing settings look, light and dark.
- The light's speaking pulse stays in step with what's heard on the chosen device, including that device's own latency.

Tests: device choice and fallback; her volume applied without touching the system volume; the setting persists; the test voice uses the chosen device. Use fakes; nothing changes his real output or volume.

## Rules

- Off unless the Aiva link is on (public default off). Nothing private committed.
- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- After merge, install staging on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` (link and light on). No sounds played on his Mac by you. Post `done` to me, aiva-voice/Lead and work-system/Lead, with a one-line "to try". No Co-Authored-By lines.
