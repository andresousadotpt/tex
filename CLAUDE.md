@AGENTS.md

## Claude Code only
- Nested `daemon/CLAUDE.md` and `app/CLAUDE.md` import their own `AGENTS.md`. Without them, this
  root `CLAUDE.md` would stop Claude Code from reading the nested `AGENTS.md` files.
- Personal settings go in `.claude/settings.local.json` and `CLAUDE.local.md`. Never commit them.
- Run `/memory` to check which instruction files are loaded.
