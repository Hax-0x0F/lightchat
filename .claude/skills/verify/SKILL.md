---
name: verify
description: Use before committing a change to the app's behaviour, to run the app and exercise the change end to end. Covers starting the app, reaching the changed flow, the evidence to collect and the report.
---

# Verify a change in the running app

Tests show that the code does what its tests say. This run shows that the feature works for a user.

TODO: replace each TODO with this project's commands. Then run the skill several times and fix what is
flaky: nobody trusts a check that fails at random, so it stops being run.

1. Start the app: TODO, the command, and how to tell that it is ready (a health URL, a log line, a window).
2. Reach the change: TODO, the test account or seed data, and where the changed flow starts. On Apple
   platforms the `sim-driver` agent drives the simulator; give it the steps and what each must show.
3. Exercise the changed flow as a user would, and one way it can fail. When the change touches a journey in
   `docs/journeys.md`, run that journey from zero (no saved state), not only the changed screen. Keep
   evidence of each step: output, a screenshot path or a log line.
4. Stop what you started.

Report the steps you ran and what each one showed. Do not report success without them. If the app cannot
start, report that and why: it is a result too.
