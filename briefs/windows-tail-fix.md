# Brief: Fixer, Windows dictation clips the end of a word (DICT-04)

After Loqui for Windows merged into staging, the staging Windows check failed once on Intel/AMD (run https://github.com/jameslaws/loqui/actions/runs/43380643863): DICT-04 "A 60-second dictation keeps its last words" got "...what we built tal soon" instead of "talk soon". It passed on earlier runs. DICT-04 exists to catch exactly this: the end of a dictation being cut. Treat it as a possible real bug (the last segment's audio trimmed or decoded before the tail drained), not as test noise.

Read `plans/windows-version/` (plan, checks.md: DICT-04, and the audio notes: segments cut at pauses, only the last decoded after release), the Windows dictation code under `windows/`, and the Mac's tail handling in `Sources/loqui/VoiceTranscriber.swift` (it waits for the audio to drain; look for "tail may be truncated").

Find the cause with evidence (repeat DICT-04 on the runner several times, log samples kept vs. dropped at release). Fix it so the tail is always kept, add a regression that fails without the fix, keep every other check green. Don't loosen DICT-04. If it truly is the speech model's own variation with all audio delivered, prove that with the log and post `stuck` with the evidence instead of changing the check.

Branch from `staging`, PR into `staging` ("Fixes DICT-04 tail clipping"), CI green on the Mac and both Windows jobs, then ask me for the review. Merge after it, under the merge lock; post `merged` and `done`. Installed test copies pick the fix up through the test channel.
