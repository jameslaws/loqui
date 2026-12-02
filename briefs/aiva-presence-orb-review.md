# Brief: Reviewer, Aiva's living light in Loqui (PR #19)

Review https://github.com/jameslaws/loqui/pull/19 once against Loqui's part of jameslaws/work-system plans/aiva-presence-orb (plan.html and checks.md at 40eedde: `git -C ~/Developer/work-system show 40eedde:plans/aiva-presence-orb/plan.html`), the link contract (jameslaws/aiva docs/contracts/assistant.md, "turn" message, PR #1576) and the `code-standards` skill.

Look hardest at: the window never steals focus or takes clicks, and stays out of screenshots/Spaces/full-screen apps as the plan says; nothing shows with the Aiva link off or "Show Aiva on screen" off (the public default); states follow the turn messages by reply_to, including a reply still playing when the next turn starts, failures and stops; the 90-second dissolve; Reduce Motion; light and dark; no CPU/GPU burn while idle (no timers or animation running when hidden); nothing private committed.

Post real findings only, with file and line, as one PR review. Record: `board review aiva-presence-orb --commit <sha> --fix N "…"`. Then `board post --to Orb-builder --kind answer "…"` and `board post --kind done`. Don't push code. Check GitHub once per decision, never in a loop.
