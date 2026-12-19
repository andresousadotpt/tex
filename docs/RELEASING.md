# Releasing tex

Releases are built by `.github/workflows/release.yml` when a `v*` tag is pushed. The
workflow:

1. **build** (macos-26, Xcode 26.6): fresh checkout, **no caches restored**, Zig installed
   from a pinned SHA-256 (`scripts/ci/install-zig.sh`), Go from `daemon/go.mod`. It checks
   that the tag is `vX.Y.Z[-pre]` and that the commit is on `main`, then runs
   `make app VERSION=X.Y.Z` and `make test` and packages:
   - `Tex-X.Y.Z-macos-arm64.zip`: the app bundle (ad-hoc signed by `app/scripts/bundle.sh`)
   - `tex-X.Y.Z-macos-arm64.tar.gz`: the standalone CLI
2. **sign** (switched **off** for now): Developer ID signing, notarization and stapling.
   It runs only when the repository variable `APPLE_SIGNING_ENABLED` is `true`.
3. **publish** (ubuntu): writes `SHA256SUMS`, creates SLSA build-provenance attestations
   (`actions/attest`), and creates a **draft** GitHub Release with all files.

## Cutting a release

```sh
git switch main && git pull
git tag -s v0.1.0 -m "tex 0.1.0"    # or -a if you don't sign tags
git push origin v0.1.0
```

Wait for the *Release* workflow, open the draft under *Releases*, edit the notes, and
publish it. To retry a failed run, delete the draft and the tag, fix the problem on
`main`, and tag again. Don't reuse a version that was already published.

Anyone can verify a download:

```sh
gh attestation verify Tex-0.1.0-macos-arm64.zip -R andresousadotpt/tex
shasum -a 256 -c SHA256SUMS
```

Until signing is on, the release notes tell users that the build is not notarized and
how to open it anyway.

---

## Turning on Developer ID signing and notarization

Do this once you have a paid Apple Developer Program membership. You need the
**Account Holder** role to create a Developer ID certificate.

### 1. Developer ID Application certificate (.p12)

1. On your Mac, open **Keychain Access → Certificate Assistant → Request a Certificate
   From a Certificate Authority…**. Enter your email, leave the CA email empty, and
   choose **Saved to disk**. This creates a CSR. The private key stays in your login
   keychain.
2. Go to <https://developer.apple.com/account/resources/certificates/add>, choose
   **Developer ID Application** (G2 Sub-CA), upload the CSR, and download the `.cer`.
3. Double-click the `.cer` to import it. In Keychain Access → *My Certificates*, find
   *Developer ID Application: <Name> (<TEAMID>)*, expand it so the private key shows,
   select **both** the certificate and the key, and choose **Export 2 items…** as a `.p12`.
   Use a long random password (for example `openssl rand -base64 32`) and store it in
   your password manager.
4. Note your **Team ID** (10 characters, shown in the certificate name and at
   <https://developer.apple.com/account> → Membership details).

### 2. App Store Connect API key for notarytool

The workflow uses an API key, not an Apple ID or app-specific password.

1. Go to <https://appstoreconnect.apple.com/access/integrations/api> → **Team Keys** →
   **Generate API Key** (request access first if asked).
2. Name it `tex-notary-ci`. Choose the **Developer** role, the lowest role that can
   notarize.
3. Download the `.p8`. **It can be downloaded only once.** Note the **Key ID** and the
   **Issuer ID** shown above the list.

### 3. The `release-signing` environment

In GitHub → repository **Settings → Environments → New environment** → `release-signing`:

- **Required reviewers**: add yourself. Every signing run then waits for a click. As the
  only maintainer, leave *Prevent self-review* off, or you can never approve.
- **Deployment branches and tags** → *Selected branches and tags* → **Add rule** →
  type *Tag*, pattern `v*`. Add no branch rules.
- Turn off **Allow administrators to bypass configured protection rules**.

Add these **environment secrets**. Pipe them from files so they never touch the clipboard
or your shell history:

```sh
R=andresousadotpt/tex E=release-signing
base64 -i DeveloperIDApplication.p12   | gh secret set APPLE_DEVELOPER_ID_P12_BASE64   -R $R --env $E
gh secret set APPLE_DEVELOPER_ID_P12_PASSWORD -R $R --env $E          # prompts, no echo
base64 -i AuthKey_XXXXXXXXXX.p8         | gh secret set APPLE_NOTARY_API_KEY_P8_BASE64 -R $R --env $E
gh secret set APPLE_NOTARY_API_KEY_ID    -R $R --env $E                # e.g. XXXXXXXXXX
gh secret set APPLE_NOTARY_API_ISSUER_ID -R $R --env $E                # UUID
gh variable set APPLE_TEAM_ID -R $R --env $E --body "ABCDE12345"       # not secret
```

Then delete the local `.p12` export and the `.p8`, or move them into your password
manager as attachments. The certificate and key stay in your login keychain for local
signing.

### 4. Switch it on

```sh
gh variable set APPLE_SIGNING_ENABLED -R andresousadotpt/tex --body true
```

The next `v*` tag runs **sign**. It waits for your approval, then:

1. imports the `.p12` into a temporary keychain with a random, masked password
   (`scripts/ci/macos-keychain-setup.sh`);
2. signs `Contents/Helpers/tex`, then `Tex.app`, with hardened runtime and a secure
   timestamp. The standalone `tex` is signed the same way;
3. submits both to `notarytool` with the API key and waits for *Accepted*. On rejection
   it prints the notary log;
4. staples the ticket to `Tex.app` and checks it with `spctl`. A bare CLI binary can't
   hold a stapled ticket, so Gatekeeper checks it online;
5. in an `always()` step, deletes the keychain and every temp file, even after a failure
   (`scripts/ci/macos-keychain-cleanup.sh`).

Before the first signed release, check locally that the app still works under hardened
runtime. Sign it yourself with `codesign --options runtime` and run it. Add an
entitlements file only if something breaks.

To switch signing off again, set `APPLE_SIGNING_ENABLED` to `false` or delete it.

## Rotating credentials

| What | When | How |
|---|---|---|
| API key (`.p8`) | Yearly, when someone leaves, or if you suspect a leak | Generate a new key (step 2), update the three `APPLE_NOTARY_*` secrets, then **revoke** the old key in App Store Connect. Revoking has no effect on builds that were already notarized. |
| Developer ID cert | Before it expires (5 years) or if you suspect a leak | Create a new cert (step 1), update both `APPLE_DEVELOPER_ID_P12_*` secrets. On expiry, signed builds keep working because they carry a timestamp. **Revoke the old cert only if it was compromised**: revocation can stop previously signed builds from launching. Contact Apple Developer Support to choose the effective revocation date. |
| `.p12` password | With the cert | It's part of the same export. |

After any rotation, push a `-rc` tag (for example `v0.2.0-rc.1`) to test the pipeline.
It becomes a draft prerelease that you can delete.

## Threat model (short)

- **Malicious PRs or forks** must not reach signing material. Release runs only on tag
  pushes, never on `pull_request`, `pull_request_target` or `workflow_run`. The secrets
  sit in an environment that only `v*` tags can use and that needs your approval. Fork PR
  workflows need approval, and the default `GITHUB_TOKEN` is read-only.
- **Cache poisoning**: a PR can write caches that a later run restores. The release jobs
  restore no caches. Toolchains are pinned: Zig by SHA-256, Go by `go.mod` and the checksum
  database, actions by commit SHA.
- **Compromised third-party action**: every action is pinned to a full SHA. The `sign`
  and `publish` jobs run only first-party `actions/*` code next to the credentials.
- **Leaked secrets**: values reach scripts only through step `env:`. Derived values (the
  keychain password, the identity hash) are masked. The keychain and key files are
  deleted in an `always()` step. A leaked API key lets someone notarize, not sign: Apple
  notarizes only code signed with your certificate. A leaked `.p12` is the serious case;
  revoke it.
- **Tampered downloads**: `SHA256SUMS` plus Sigstore-backed build-provenance attestations
  tie each file to this repository, workflow and commit.
