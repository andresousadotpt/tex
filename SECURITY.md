# Security policy

## Reporting a vulnerability

Please **do not** open a public issue, discussion or pull request for a security problem.

Report it privately through GitHub:
**[Report a vulnerability](https://github.com/andresousadotpt/tex/security/advisories/new)**
(Security tab → Advisories → *Report a vulnerability*).

Include what you can: affected version or commit, macOS version, steps to reproduce or a
proof of concept, and the impact you see. tex is maintained by one person on a best-effort
basis. Expect an acknowledgement within a week. Fixes are coordinated in the private
advisory, and you are credited in it unless you ask otherwise.

## Supported versions

Only the latest release gets security fixes.

## Scope

In scope:

- `texd` / the `tex` binary: the Unix socket, peer-uid checks, the wire protocol
  (`PROTOCOL.md`), pty and process handling.
- `Tex.app`.
- The build and release pipeline in `.github/` and `scripts/ci/`, including the integrity
  of published artifacts.

Out of scope: bugs in a shell or program that runs *inside* a tex pane, and attacks that
need an attacker already running code as your macOS user (they can read the socket
anyway, by design).

## Verifying a release

Every release asset has a GitHub artifact attestation and a `SHA256SUMS` entry:

```sh
gh attestation verify Tex-<version>-macos-arm64.zip -R andresousadotpt/tex
shasum -a 256 -c SHA256SUMS
```
