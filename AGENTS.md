## Development

Before you change code, run tests, read the game log, or package a release, read `docs/DEVELOPMENT.md`. The pre-commit hook runs `lua tests/run.lua`.

Before you check the Steam Workshop page, read `release/workshop-activity.md`. It holds the stats and comments from the last check.

## Autonomy

When you find a clear bug, fix it without asking: file it, add a test that fails first, fix it, and check it in the game when the tests cannot cover it. Ask only when a fix changes what the mod promises to the player, or when the right behavior is unclear.

## Agent skills

### Issue tracker

Issues live in GitHub Issues and the skills use the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The repository uses the five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repository root. See `docs/agents/domain.md`.
