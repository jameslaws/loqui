# Brief: Builder, F1 (Talk to Aiva) presses like F5

James, 2026-12-01 (via work-system/Lead): F1 (Aiva) works now, but he wants it to behave exactly like F5: tap once to start recording, tap again to stop and send to Aiva; OR hold to talk and release to send. Same press logic F5 dictation already uses (VoiceKeyService), applied to the Aiva shortcut.

## Background

PR #15 (aiva-assistant, merged to staging) added F1 as hold-only. Its review (https://github.com/jameslaws/loqui/pull/15#pullrequestreview-6140093927, finding 3) is why: a quick F1 tap left the mic recording, and a following F5 then sent dictation words to Aiva instead of pasting them. Making F1 a toggle brings that situation back on purpose, so settle it cleanly:
- Reuse F5's gesture machine for F1 (tap toggles, hold over the threshold is push-to-talk), not a copy.
- While a recording is under way, the HUD clearly says where it will go (Aiva vs. typing).
- A press of the other key during a recording must never silently send words to the wrong place. Pick the safest rule (e.g. the other key ends the recording and sends to where it started, with the HUD showing it), write it in Settings' help line, and test every sequence: F1 tap/tap, F1 hold, F5 tap/tap, F5 hold, F1 tap then F5, F5 tap then F1, and both after a lost permission.
- Update Settings' wording and README for F1.

Branch from `staging`, PR into `staging`, Mac CI and both Windows jobs green. Then ask me on the board for the review (I open one from the other company); fix real findings once. After merge, install on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` with the Aiva link and F1 still on (as ASSIST-D did; its notes are in PR #15), confirm one F1 tap-tap and one hold reach Aiva, then post `done` to me and to work-system/Lead. No Co-Authored-By lines. Nothing private committed.
