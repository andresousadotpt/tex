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
3. **sign** (environment `release`): signs both with the Developer ID certificate and hardened
   runtime, has Apple notarize them and staples the ticket to the app. While the repository
   variable `APPLE_SIGNING_ENABLED` isn't `true`, **self-sign** runs instead and uses the
   self-signed identity **Tex Release Signing**, which Gatekeeper doesn't trust.
4. **smoke** (macos-26, no secrets): runs the signed daemon end to end and launches the signed
   app. Nothing is published if this fails.
5. **publish** (environment `release`): EdDSA-signed Sparkle `appcast.xml`
   (`scripts/ci/appcast.sh`), `SHA256SUMS`, SLSA provenance attestations, then creates the
   tag and a published, *latest* GitHub Release.
6. **homebrew** (environment `release`): writes `Casks/tex.rb` from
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
| `SIGNING_CERT_P12`, `SIGNING_CERT_PASSWORD` | Developer ID Application certificate with its private key (`.p12`, base64) and the export password. | [Rotating credentials](#rotating-credentials) |
| `NOTARY_KEY_P8`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | App Store Connect API key for notarization: the `.p8` text (or its base64), Key ID and Issuer ID. | [Rotating credentials](#rotating-credentials) |
| `TEX_SIGNING_P12_BASE64`, `TEX_SIGNING_P12_PASSWORD` | Only used by **self-sign**. Self-signed "Tex Release Signing" identity (10 years). | Regenerate (`openssl req -x509 … extendedKeyUsage=codeSigning`); with the EdDSA key unchanged, Sparkle accepts the identity change. Users may need to re-grant privacy permissions once. |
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

## Developer ID signing and notarization

How the credentials were made, for when they have to be replaced. You need the **Account
Holder** role to create a Developer ID certificate.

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

### 3. Store them in the `release` environment

The secret names are the same as in the `macmouse` and `tako` repositories. Piping from files
keeps the values off the clipboard and out of your shell history:

```sh
R=andresousadotpt/tex E=release
base64 -i DeveloperIDApplication.p12 | gh secret set SIGNING_CERT_P12 -R $R --env $E
gh secret set SIGNING_CERT_PASSWORD -R $R --env $E      # prompts, no echo
gh secret set NOTARY_KEY_P8 -R $R --env $E < AuthKey_XXXXXXXXXX.p8
gh secret set NOTARY_KEY_ID -R $R --env $E              # e.g. XXXXXXXXXX
gh secret set NOTARY_ISSUER_ID -R $R --env $E           # UUID
gh variable set APPLE_TEAM_ID -R $R --body 5XDP484G86   # not secret, repository variable
```

Then delete the local `.p12` export and the `.p8`, or move them into your password
manager as attachments. The certificate and key stay in your login keychain for local
signing.

### 4. What the sign job does

It runs while the repository variable `APPLE_SIGNING_ENABLED` is `true`:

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

Under hardened runtime, commands in Tex's shells can control other apps (`osascript`) only
because of the Apple Events entitlement in `packaging/tex.entitlements`. Add others only if
something breaks. To try a build locally, sign it with
`app/scripts/codesign.sh build/Tex.app <identity> --runtime`.

Releases up to 0.13.6 were self-signed. Those copies update to the Developer ID build through
Sparkle because the EdDSA key stays the same, so never change `SUPublicEDKey` in the same
release as the signing identity. macOS may ask for privacy permissions (such as Full Disk
Access) once more after that update.

To switch signing off again, set `APPLE_SIGNING_ENABLED` to `false` or delete it.

## Rotating credentials

| What | When | How |
|---|---|---|
| API key (`.p8`) | Yearly, when someone leaves, or if you suspect a leak | Generate a new key (step 2), update the three `NOTARY_*` secrets, then **revoke** the old key in App Store Connect. Revoking has no effect on builds that were already notarized. |
| Developer ID cert | Before it expires (5 years) or if you suspect a leak | Create a new cert (step 1), update both `SIGNING_CERT_*` secrets. On expiry, signed builds keep working because they carry a timestamp. **Revoke the old cert only if it was compromised**: revocation can stop previously signed builds from launching. Contact Apple Developer Support to choose the effective revocation date. |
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
  secrets sit in an environment that only `main` can use. Fork PR workflows need approval, and the default `GITHUB_TOKEN` is read-only.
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
