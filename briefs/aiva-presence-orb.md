# Brief: Builder, Aiva's living light in Loqui (Fireflies)

James approved "Aiva's name, said right, and a living light on your MacBook" (jameslaws/work-system plans/aiva-presence-orb/plan.html at 40eedde, draft 1; recommendations stand: the Fireflies look, AY-vuh). Read the whole plan, its checks.md and its "For the agents" first: `git -C ~/Developer/work-system show 40eedde:plans/aiva-presence-orb/plan.html` (and checks.md beside it). Build only Loqui's part; coordinate shared shapes (the new MacBook-link message for listening/thinking/speaking) on the board with work-system/Lead, who owns the server side.

## Loqui's part

Loqui draws the living light on the MacBook in the Fireflies look, driven by her listening (F1 held/recording), thinking (from release until her first word) and speaking events over the existing MacBook link, in the plan's colours, light and dark. Centred just above the Dock on the active screen by default; Settings → Aiva gets Show Aiva on screen (on), Where (above the Dock / under the menu bar) and Preview. It never steals focus, never takes clicks (click-through), never shows with the Aiva link off or the setting off, dissolves on error (Loqui's existing note says why) and after 90 seconds of nothing. Older servers that don't send the new message: nothing breaks. Respect Reduce Motion. Use the plan's pictures and its live "Aiva on screen" page as the look to match.

## Rules (Loqui is public)

- Off unless the Aiva link is on (the public default stays off). Nothing private committed (addresses, keys, names).
- Branch from `staging`, PR into `staging`, Mac CI green. Check GitHub once per decision, never in a loop; the board tells you when runs finish.
- Ask me on the board for the review (I open one from the other company); fix real findings once. I merge.
- After merge, install on James's MacBook via `ssh macbook "~/.local/bin/gui-run ..."` with the link and F1 on (as F1-toggle did, PR #17), confirm one F1 exchange shows listening → thinking → speaking → gone, and screenshot it in light and dark for the plan's What to try. Post `done` to me and work-system/Lead. No Co-Authored-By lines.
