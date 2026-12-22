# AGENTS.md

Instructions for every coding agent and person working in this repo. `CLAUDE.md` only imports this file.

## Project

**lightchat**: Lightweight native macOS Messenger client in SwiftUI on top of the messagix library from mautrix-meta.

- Guiding principle: a small, steady memory footprint wins over feature parity with the web client. Within that, the app looks and behaves like a native Mac app ([ADR 0003](docs/adr/0003-scope-of-the-first-version.md)).
- Start at [docs/roadmap.md](docs/roadmap.md). Decisions: [docs/adr/](docs/adr/). Findings: [docs/findings/](docs/findings/).
- Tracker: GitHub issues of `Hax-0x0F/lightchat` (`gh issue list`).
- herdr prefix: `ligh-`
- Checks: `scripts/check.sh` (`--fast` for the quick steps): gofmt, go vet, go test, Swift tests and an unsigned app build. Swift and Xcode steps run on macOS only. Narrow tests: `go vet ./... && go test ./...` in `core/`, and `scripts/build-core.sh`, then `swift test` in `swift/LightCore/`.
- User-facing strings: EN and PL.
- Platform: macOS 27 and later only.
- Application ID: `LIGHTCHAT_APP_ID` in the project-level build settings of `app/Lightchat/Lightchat.xcodeproj/project.xcproj`. Targets derive their bundle IDs from it.
- Version: `VERSION`. `scripts/release-bump.sh` copies it to `MARKETING_VERSION` in the project-level build settings of `project.xcproj` and raises `CURRENT_PROJECT_VERSION` there.
- Signing identity: `app/Lightchat/Config/Signing.xcconfig`, which includes the ignored `Signing.local.xcconfig` with `DEVELOPMENT_TEAM`. Without that file, builds are ad-hoc and macOS asks for Keychain access after each rebuild.

## Layout

```text
core/       Go module over messagix: session/ runs an account, cmd/lightcore is the C API, cmd/spike the spike
swift/LightCore/ Swift package over the C library; scripts/build-core.sh builds the library first
app/        the Xcode project of the Lightchat app; build after scripts/build-core.sh
spike-login/ Swift helper that logs in through a web view and saves the session cookies
docs/       roadmap, ADRs, findings
scripts/    entry points, run locally and by CI; spike.sh runs the spike, update-messagix.sh updates messagix
.baseline/  managed checks (do not edit)
```

## Project rules

Only what the baseline below does not say and an agent cannot learn from the code.

<!-- baseline:begin (managed: do not edit; see .baseline.json) -->
## Baseline rules

Shared rules from `.baseline.json`, checked by `.baseline/`. A project rule that differs goes in the project section above and links its ADR.

### Reading order

1. `handoff/HANDOFF.md`, if it exists and you are the coordinator. Task agents never read `handoff/`.
2. `docs/roadmap.md`, then the tracker (see Tracker).
3. Only the ADRs, findings and component READMEs the task needs.

Look a term up with `python3 -I .baseline/check_repo.py --term <word>`.

### Where knowledge lives

| Knowledge | Home |
|---|---|
| What comes next, and whether it is done | the tracker |
| Direction, current themes, non-goals | `docs/roadmap.md`, at most 40 lines, no task lists |
| A decision | `docs/adr/NNNN-title.md` with Status and Date; superseded, never deleted |
| What a component does, how to run it, its limits | the component's `README.md` |
| A finding about an area | `docs/findings/<area>.md`: one heading per finding, with evidence and confidence |
| A procedure an agent repeats | a skill in `.claude/skills/` |

- A change updates its docs in the same commit. Delete a doc that stops being true. Git keeps the history.
- An ADR with status `proposed` is not a decision. Only the user accepts it.

### Writing

- Everything in the repo is in English. The project section names the languages of user-facing strings.
- Short sentences and plain words. No filler, hype, emoji or exclamation marks. State what was observed and where.
- An unchecked cause or limit is a hypothesis: say so, or check it first.
- No personal details or secrets in the repo.
- Prose in the repo goes through the `write-docs` skill.

### Glossary and sources

- `docs/glossary.md`, or the pages it links, names each idea once. Use its terms in docs, code and interface text, and add a term there, on the page for its area if there are pages, before you use a new one. A term marked undecided waits for the user, and so does removing an Avoid word.
- Facts about tools come from current vendor docs (Markdown or `llms.txt` first), tested on the version in use. Record page, date and version.

### Git

- Conventional Commits, imperative, at most 72 characters. The commit-msg hook checks them.
- No AI attribution in commits, pull requests or files: no co-author trailers, footers or session links. The hooks check it.
- Trunk-based: `main` is always green. Short branches `feat/…`, `fix/…`, `docs/…`. Squash or rebase, no merge commits.
- Commit only on your task's branch. Push, merge, tag or release only when the user asks.

### Checks

- `scripts/check.sh` runs every check, locally and in CI. Run narrow tests while you work, `--fast` before each commit and the full check before your last commit.
- Fix what a check finds. Do not turn a rule off. An exception carries its reason next to it.
- After three failed attempts to fix the same check, stop and report what you tried: the approach is probably wrong.
- Build warnings are bugs: fix them in the change that adds them. Never skip a flaky test, slow it with sleeps or retry it until it passes. Find the cause, or delete the test and say why in the commit body.

### Sessions and handoff

- Work whose output you need only as a summary goes to a subagent: `Explore` (haiku) for searches, logs and test output.

`handoff/` in the main checkout holds private notes between sessions. Git ignores it. `HANDOFF.md` holds state, agreements and next steps, `lab.md` local test data and hosts. Older entries move to `log-YYYY-MM-DD.md`. Check live state before acting on a note. No secrets, even here.

### Parallel work

Each task runs in its own Git worktree, with its own agent and branch. Load the `repo-herdr` skill before you drive herdr, wait for an agent or merge its branch.

- **Coordinator:** the session in the main checkout. It plans with the user, writes briefs, starts agents after the user agrees, reviews their branches, merges when the user agrees and keeps the tracker and handoff current. It writes no code: it edits only docs, handoff and ADR status, and makes release commits, rebases and merges.
- **Task agent:** a session in a linked worktree, where `git rev-parse --git-dir` differs from `--git-common-dir`. It follows its brief, changes only the files the brief allows and commits on its branch. Its report ends with the HEAD hash on which `scripts/check.sh` passed. It never pushes, merges, starts agents or edits the tracker.
- Worktree labels and agent names are `<prefix>-<task>`. Touch only this project's workspaces and agents.
- New work gets a new agent and brief, not a prompt to a finished session.
- Without herdr the roles stay the same: the user starts a separate session in a new `git worktree`.
- Real secrets (user vaults, keychain items, passwords, sudo) never enter panes. Test vaults and lab credentials may.

### Application

- The application ID, the signing identity and each version number are defined in one place, named in the project section. Never hard-code them elsewhere.
- Signing, notarization and distribution wait until the user plans a release. Then their scripts stop at the step that needs a certificate or a store account, with exit code 3.
- Every entitlement, permission or security exception carries its reason in a comment or doc.
- Only `scripts/release.sh` on `main` writes versions (SemVer, annotated tags `vX.Y.Z`, `0.y.z` until 1.0) and `CHANGELOG.md`. Task branches never touch them.
- The application never downloads its own code at run time. Every download in a build or setup script is pinned by SHA-256 and verified before use. A pin changes only on purpose.
- Bundled third-party code and its licence are listed in one place, and a test keeps that list in step with what ships.
- A change to behaviour is done when the `verify` skill has run it in the app and reported what it saw. Passing tests alone do not show that a feature works.

### Apple platforms

- User interface work follows Apple's Human Interface Guidelines through the `apple-hig` skill. Name the guideline you applied.
- Drive simulators with the `xcode` plugin. When Xcode asks for permission, ask the user to allow it. Never work around it.
- GUI checks never take the user's screen, mouse or keyboard: simulators through `.baseline/sim.py` or the `sim-driver` agent, Mac apps through `.baseline/mac.py`. In Claude Code a hook refuses the rest.
- Debug builds carry the `app-feedback` reporter. Read the user's bug reports with `.baseline/feedback.py`, not from memory of the chat.
- An interface milestone is done only after the `apple-ui-check` skill, journeys from zero and design review included, ran on it. A brief for interface work names the journeys it touches. A check not run is reported as skipped, never as passed.
- The team ID stays in an ignored local xcconfig. `-allowProvisioningUpdates` and device registration wait for the user's OK.

### Hosting: GitHub repository

- Git, CI and releases are on GitHub (`gh`). CI runs `scripts/check.sh` from `.github/workflows/`.
- The repo may become public: no private hosts, addresses, paths, names or emails. `.baseline/check_repo.py` checks this.

### Tracker: issues

- The tracker is this repo's issues: `tea issues ls` on Gitea, `gh issue list` on GitHub. One issue per deliverable, with a "done when", and sub-issues or dependencies for its parts and order. A milestone per phase and labels `status/*`, `prio/*`, `type/*`.
- Only the coordinator edits issues. A task agent gets the issue number and what it needs from the issue in its brief.
<!-- baseline:end -->
