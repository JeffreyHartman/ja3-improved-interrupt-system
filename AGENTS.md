## Development

Before you change code, run tests, read the game log, or package a release, read `docs/DEVELOPMENT.md`. The pre-commit hook runs `lua tests/run.lua`.

## Agent skills

### Issue tracker

Issues live in GitHub Issues and the skills use the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The repository uses the five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repository root. See `docs/agents/domain.md`.
