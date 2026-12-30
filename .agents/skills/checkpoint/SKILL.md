---
name: checkpoint
description: How a finished feature is shown to James on staging for Ready to ship, and how his approval is recorded. Use when a feature is merged and working on staging.
metadata:
  applies_to: all
  version: "4"
---

# Ready to ship

James sees each feature once, when approving it means shipping it. No mid-build checkpoints.

1. After merge, the builder checks the feature on staging itself: the main journey on phone and desktop, using staging's data.
2. It writes James's short list in the PR and `plans/<feature>/changes.md`: what changed, three to seven things to try (where to click, what he should see), and one screenshot per item that shows something. Anything that differs from the plan is listed with why.
3. The thread that built it brings James Ready to ship in its own T3 session, with the list, the screenshots, the link, `Should I ship <name>?` and the three `Ready to ship` lines.
4. James tries it on staging if he wants to and answers in that session, or his assistant carries his words. His global rules say what counts as his yes, and when his assistant may pass it on. A question, notes or another agent's word isn't approval.
5. Approval is recorded by `ship-guard` against the exact staging commit and build: one use, refused if staging moved. Never infer approval from silence or green tests.
