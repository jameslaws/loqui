# Brief: Builder, Aiva controls the Mac and relays home control (Loqui)

James wants Aiva to control his HomeKit home and his Mac. His words: "basically anything in my HomeKit if it's in there. If I tell Aiva to do it, I want Aiva to be able to do it... controlling my computer and my volume and loading things up and opening an application." No plan, by his choice. The server side and the HomeKit helper (a separate private app) are built by aiva-voice/HOME-CONTROL. Loqui's part is below.

The exact spec is docs/frames.md on branch home-helper of the private repo jameslaws/aiva-home. Read it with `git clone --depth 1 -b home-helper https://github.com/jameslaws/aiva-home.git <scratch dir>`. Follow it exactly, apart from the public-repo rule below. Ask aiva-voice/HOME-CONTROL on the board about anything unclear.

## Loqui's part

1. `hello` adds `mac` and `open_app` to `can`, and adds `home` only when a home helper is set up on this Mac (see below). `run_shortcut` (SHORTCUTS) isn't in Loqui yet: check with HOME-CONTROL whether it's yours; don't invent it.
2. `mac` frames: volume `level` / `change` (clamped 0–1; setting a level above 0 unmutes) and `mute`. Answer `done` with `{volume, muted}`. Use CoreAudio on the default output device.
3. `open` with `app`: match installed apps' names exactly as the spec says, ignoring case and a trailing .app, in the listed folders. Open the app, or bring it to the front if it's running. On no match, answer not_found with up to 5 close names. Never a shell, a script or a path from the frame. `open` with url/path stays as it is.
4. `home` frames: relay each one unchanged, one line of JSON, over the helper's Unix socket. Keep one connection open while the link is up, match `done` by id, and pass each `done` back unchanged. If the socket is missing or refuses, start the helper hidden (NSWorkspace with hidden and no-activate, not a shell), wait up to 10 s, otherwise answer `not_running`. Always answer within 30 s.

## Public-repo rule (Loqui is GPL and public)

Don't hard-code the private helper's name, bundle id or socket path in Loqui's code, tests or docs. Loqui supports a generic "home helper": its bundle id and socket path come from a local setting on this Mac (for example a small JSON file in Loqui's Application Support folder, or a defaults key). The helper's installer writes that setting. With nothing set there's no `home` in `can`, which is the public default. Tell HOME-CONTROL the exact setting name and format so their installer writes it. All of this works only with the Aiva link on, which is off by default.

## Tests

Volume clamping and unmute; app-name matching (case, .app, close names, no paths); relay passes frames and `done` unchanged and matches ids with several in flight; not_running after 10 s; `home` absent from `can` when no helper is set. Use fakes; nothing may change his real volume or home in tests.

## Rules

- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop.
- Ask me on the board for the review (other company); fix real findings once. I merge.
- After merge, install staging on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."`, keeping the Aiva link and light on. Overnight: no test actions that change his volume, apps or home. Post `done` to me, work-system/Lead and aiva-voice/HOME-CONTROL. No Co-Authored-By lines.
