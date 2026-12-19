# Contributing

Thanks for helping with tex. Start with `README.md` and `PROTOCOL.md`; `AGENTS.md` has
the full list of build, test and safety rules (it is written for coding agents, but it
applies to humans too).

## Setup

```sh
make setup      # enables the repo git hooks (commit message check)
make daemon     # needs Go 1.26, Zig 0.17.1, CMake
make test
make app        # needs Xcode 26 / Swift 6.3
```

## Commit messages

tex follows [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/).
Releases and the changelog are generated from commit messages, so this is enforced by a
`commit-msg` hook (`make setup`) and by CI.

```
<type>(<scope>): <description>

[optional body]

[optional footer, e.g. BREAKING CHANGE: …  /  Fixes #12]
```

| Type | Use for | Release |
|---|---|---|
| `feat` | A new user-facing feature | minor |
| `fix` | A bug fix | patch |
| `perf` | A performance improvement | patch |
| `refactor`, `style`, `test`, `docs`, `build`, `ci`, `chore` | Everything else | none |
| `revert` | Reverting an earlier commit | depends |

- Scopes: `daemon`, `cli`, `app`, `protocol`, `ci`, `docs`, `design`, `deps`, `release`.
- Breaking change: add `!` (`feat(protocol)!: rename attach to open`) and a
  `BREAKING CHANGE:` footer explaining the migration.
- Header: at most 100 characters, starts lowercase, no trailing period, imperative mood.

Examples:

```
feat(app): add menu bar status item
fix(daemon): keep exited panes attachable
feat(protocol)!: send cell size on attach
docs(readme): refresh screenshots
build(deps): bump the go group
```

## Pull requests

PRs are squash-merged, so **the PR title becomes the commit message** and must follow the
format above (checked by the `PR title` workflow). Keep a PR to one logical change.
Protocol changes update `PROTOCOL.md`, the fixtures in `protocol/fixtures/` and both the
daemon and the app in the same PR.

## Security

Please report vulnerabilities privately; see `SECURITY.md`.
