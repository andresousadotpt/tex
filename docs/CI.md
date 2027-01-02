# CI overview

| Workflow | Trigger | What |
|---|---|---|
| `ci.yml` | push to `main`, every PR | Detects changes. Lints workflows (actionlint, zizmor). On macos-26 with Xcode 26.6 (Swift 6.3.3): builds the daemon and runs `go vet`, `go test -race` and `govulncheck`. Builds `Tex.app` and uploads it as a 3-day artifact. |
| `codeql.yml` | push to `main`, PRs, weekly | CodeQL for Go (manual build, cgo), Swift (manual `swift build`, macOS) and the workflows themselves (`actions`). |
| `release.yml` | push to `main` | Releases when the commits call for one: clean build without caches, Developer ID signing and notarization, a run of the signed build, checksums, attestations, GitHub Release, Homebrew cask. See `RELEASING.md`. |

**Required check:** `CI OK` (the `ci-ok` job). It always reports, even when a docs-only
change skips the macOS build, so the branch ruleset can require it.

## Pins and versions

- **Actions** are pinned to full commit SHAs with a `# vX.Y.Z` comment. Dependabot
  (`.github/dependabot.yml`) updates them weekly in one grouped PR. It waits 7 days
  before proposing a new version.
- **Zig 0.17.1**: the version and SHA-256 are in `scripts/ci/install-zig.sh`. Dependabot
  doesn't track them. To bump, take the new values from
  <https://ziglang.org/download/index.json>.
- **Go** comes from `daemon/go.mod`. **Xcode** comes from `DEVELOPER_DIR` in each workflow.
  `scripts/ci/check-toolchain.sh` fails the job if Swift isn't 6.3.x. When moving to a
  new Xcode or image, update `DEVELOPER_DIR`, `SWIFT_MAJOR_MINOR` and the cache key in
  `ci.yml`.
- Tool versions: actionlint `v1.7.12`, zizmor `1.33.1`, govulncheck `v1.11.0`.

## Caching

Only `ci.yml` caches: setup-go's module and build cache, plus `daemon/.build` (the
libghostty-vt build and the Zig caches). PR caches are scoped to the PR ref and can't
overwrite `main`'s. `release.yml` and `codeql.yml` restore nothing.

## harden-runner

`step-security/harden-runner` runs in **audit** mode on every job except the two
release jobs that hold credentials: `sign` (Apple secrets) and `publish` (a
`contents: write` token, which harden-runner's `token` input would receive by
default). On GitHub-hosted macOS and Windows runners it supports audit mode only, so
it can't block egress there. It still records the network calls of the build, which is
useful when reviewing a release build.

## Running the linters locally

```sh
go run github.com/rhysd/actionlint/cmd/actionlint@v1.7.12
uvx zizmor@1.33.1 .
shellcheck scripts/ci/*.sh
```
