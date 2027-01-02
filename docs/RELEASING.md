# Releasing tex

Releases are automatic. Every push to `main` runs `.github/workflows/release.yml`, which
reads the [Conventional Commits](../CONTRIBUTING.md#commit-messages) since the last
`vX.Y.Z` tag (`scripts/ci/next-version.sh`):

| Commits since the last tag | Release |
|---|---|
| any `feat` | minor (`0.1.0` → `0.2.0`) |
| `fix` / `perf` only | patch (`0.1.0` → `0.1.1`) |
| breaking (`!` or `BREAKING CHANGE:`) | major; minor while still `0.x` |
| only `docs`, `ci`, `chore`, `refactor`, `test`, `build`, `style` | none |

No tag yet → the first release is `0.1.0`. Runs are serialised (`concurrency: release`).

## What a release does

1. **plan** (ubuntu): next version + release notes grouped by type.
2. **build** (macos-26, Xcode 26.6): fresh checkout, **no caches restored**, Zig from a
   pinned SHA-256, Go from `daemon/go.mod`; `make app-bundle VERSION=X.Y.Z`, `make test`,
   `swift test`, then `scripts/ci/package.sh`:
   - `Tex-X.Y.Z-macos-arm64.zip`: the app bundle (Sparkle embedded)
   - `tex-X.Y.Z-macos-arm64.tar.gz`: the standalone CLI
3. **self-sign** (environment `release`): signs both with the stable self-signed identity
   **Tex Release Signing** via `app/scripts/codesign.sh`. Gatekeeper doesn't trust it,
   but it stays the same across releases, so macOS privacy grants and Sparkle's
   code-signature check carry over between updates.
   Replaced by **sign** (Developer ID + notarization, environment `release-signing`)
   once `APPLE_SIGNING_ENABLED` is `true`; see below.
4. **publish** (environment `release`): EdDSA-signed Sparkle `appcast.xml`
   (`scripts/ci/appcast.sh`), `SHA256SUMS`, SLSA provenance attestations, then creates the
   tag and a published, *latest* GitHub Release.
5. **homebrew** (environment `release`): writes `Casks/tex.rb` from
   `packaging/tex.rb.template` and pushes it to
   [andresousadotpt/homebrew-tap](https://github.com/andresousadotpt/homebrew-tap)
   (`scripts/ci/update-tap.sh`).

## How users install and update

```sh
brew install --cask andresousadotpt/tap/tex
```

The cask has `auto_updates true`: Tex updates itself with Sparkle (menu bar → Check for
Updates…, plus a daily check). The feed is
`https://github.com/andresousadotpt/tex/releases/latest/download/appcast.xml`. Sparkle
only installs an update whose zip matches the EdDSA signature in the appcast, checked
against `SUPublicEDKey` in the installed app's Info.plist. After an update the old texd
keeps running so shells survive; the menu bar offers *Restart texd…* to switch to the new
daemon.

Until the app is notarized, macOS blocks the **first** launch (System Settings → Privacy
& Security → *Open Anyway*). Sparkle-installed updates don't ask again; `brew upgrade
--greedy` re-downloads with quarantine and may.

## Secrets (environment `release`, deployable from `main` only)

| Secret | What | If lost or leaked |
|---|---|---|
| `SPARKLE_ED_PRIVATE_KEY` | Ed25519 key (PEM) that signs the appcast. Public half: `SUPublicEDKey` in `app/scripts/bundle.sh`. Backup in the owner's login keychain ("tex release: Sparkle EdDSA private key (PEM)"). | **Critical.** Anyone holding it can push updates to every install (if they can also host them). Lost: installed apps can't verify new updates until users reinstall. Rotate: ship a release signed with the *same* code-signing identity and a new `SUPublicEDKey` (Sparkle allows changing one of key/identity at a time). |
| `TEX_SIGNING_P12_BASE64`, `TEX_SIGNING_P12_PASSWORD` | Self-signed "Tex Release Signing" identity (10 years). | Regenerate (`openssl req -x509 … extendedKeyUsage=codeSigning`); with the EdDSA key unchanged, Sparkle accepts the identity change. Users may need to re-grant privacy permissions once. |
| `HOMEBREW_TAP_DEPLOY_KEY` | Private half of an SSH deploy key with write access on `andresousadotpt/homebrew-tap` only ("tex release workflow (release environment)" in the tap's *Settings → Deploy keys*). It doesn't expire. | Replace it, see [Rotating credentials](#rotating-credentials). Without it only the *homebrew* job fails; re-run that job after updating the secret. |

The `release tags` ruleset blocks deleting and force-moving `v*` tags (admins can bypass).
It has no *creation* or *update* rule: on a personal repo GitHub Actions can't be given a
bypass, and either rule stops the workflow from tagging releases (HTTP 403).

## Manual steps

- **Retry a failed release:** fix the cause on `main` with a `fix:` or `ci:` commit. A
  release that failed before *publish* created no tag, so the next push computes the same
  version again. If *homebrew* alone failed, re-run that job from the Actions page.
- **Never reuse a version** that was published; Sparkle and Homebrew cache by version.

Anyone can verify a download:

```sh
gh attestation verify Tex-0.1.0-macos-arm64.zip -R andresousadotpt/tex
shasum -a 256 -c SHA256SUMS
```

---

## Turning on Developer ID signing and notarization

Everything is in place except the values. Once the Apple Developer Program membership is
active, get the certificate (step 1) and the API key (step 2), replace the placeholders
(step 3) and switch it on (step 4). You need the **Account Holder** role to create a
Developer ID certificate.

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

### 3. Fill in the `release-signing` environment

The environment exists, accepts deployments from `main`, and waits for your approval on
every signing run. These values are already there, each set to `PLACEHOLDER`. Replace them
in GitHub → **Settings → Environments → release-signing**, or from a terminal. Piping from
files keeps them off the clipboard and out of your shell history:

| Name | Kind | Value |
|---|---|---|
| `APPLE_DEVELOPER_ID_P12_BASE64` | secret | the `.p12` from step 1, base64 |
| `APPLE_DEVELOPER_ID_P12_PASSWORD` | secret | its export password |
| `APPLE_NOTARY_API_KEY_P8_BASE64` | secret | the `.p8` from step 2, base64 |
| `APPLE_NOTARY_API_KEY_ID` | secret | Key ID |
| `APPLE_NOTARY_API_ISSUER_ID` | secret | Issuer ID (UUID) |
| `APPLE_TEAM_ID` | variable | Team ID, 10 characters |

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

It's a repository variable (*Settings → Secrets and variables → Actions → Variables*), now
`false`. The next release runs **sign** instead of **self-sign**. It waits for your
approval, fails at once if a value is still a placeholder, then:

1. imports the `.p12` into a temporary keychain with a random, masked password
   (`scripts/ci/macos-keychain-setup.sh`);
2. signs `Tex.app` inside-out (`app/scripts/codesign.sh --runtime`: the Sparkle.framework
   pieces, `Contents/Helpers/tex`, then the app), with hardened runtime and a secure
   timestamp. Tex.app and both copies of `tex` get `packaging/tex.entitlements`. The
   standalone `tex` is signed the same way;
3. submits both to `notarytool` with the API key and waits for *Accepted*. On rejection
   it prints the notary log;
4. staples the ticket to `Tex.app` and checks it with `spctl`. A bare CLI binary can't
   hold a stapled ticket, so Gatekeeper checks it online;
5. in an `always()` step, deletes the keychain and every temp file, even after a failure
   (`scripts/ci/macos-keychain-cleanup.sh`).

Before the first signed release, check locally that the app still works under hardened
runtime. Sign it yourself with `app/scripts/codesign.sh build/Tex.app <identity> --runtime` and run it.
Check that `osascript -e 'tell application "Finder" to get name of startup disk'` in a Tex
shell asks for permission and then works: under hardened runtime that needs the Apple
Events entitlement, the only one in `packaging/tex.entitlements`. Add others only if
something breaks.

The release notes and the cask drop their "not notarized" text by themselves. Update by
hand: the *Install* section of `README.md`, *How users install and update* above, and the
tap's `README.md`.

Installed copies update to the Developer ID build through Sparkle, because the EdDSA key
stays the same. Don't change `SUPublicEDKey` in that release. macOS may ask users for their
privacy permissions (such as Full Disk Access) once more, because the identity changed.

To switch signing off again, set `APPLE_SIGNING_ENABLED` to `false` or delete it.

## Rotating credentials

| What | When | How |
|---|---|---|
| API key (`.p8`) | Yearly, when someone leaves, or if you suspect a leak | Generate a new key (step 2), update the three `APPLE_NOTARY_*` secrets, then **revoke** the old key in App Store Connect. Revoking has no effect on builds that were already notarized. |
| Developer ID cert | Before it expires (5 years) or if you suspect a leak | Create a new cert (step 1), update both `APPLE_DEVELOPER_ID_P12_*` secrets. On expiry, signed builds keep working because they carry a timestamp. **Revoke the old cert only if it was compromised**: revocation can stop previously signed builds from launching. Contact Apple Developer Support to choose the effective revocation date. |
| `.p12` password | With the cert | It's part of the same export. |
| Homebrew tap deploy key | If you suspect a leak | Run the commands below, then delete the old key in the tap's *Settings → Deploy keys*. |

```sh
d="$(mktemp -d)"
ssh-keygen -q -t ed25519 -N '' -C 'tex release workflow' -f "$d/key"
gh repo deploy-key add "$d/key.pub" -R andresousadotpt/homebrew-tap --allow-write \
  --title 'tex release workflow (release environment)'
gh secret set HOMEBREW_TAP_DEPLOY_KEY -R andresousadotpt/tex --env release < "$d/key"
rm -rf "$d"
```

The next release uses the new values. If its *sign* job fails, nothing is published: fix
the value and re-run the failed job.

## Threat model (short)

- **Malicious PRs or forks** must not reach signing material. Release runs only on
  pushes to `main`, never on `pull_request`, `pull_request_target` or `workflow_run`. The
  Apple secrets sit in an environment that PR branches can't use and that needs your
  approval. Fork PR workflows need approval, and the default `GITHUB_TOKEN` is read-only.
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
