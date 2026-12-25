# Releasing

This document is for the maintainer. It covers how a version is cut, how the
update channel is kept working, where the signing key lives, and how to recover
from a release that went wrong.

## Version numbers

Releases use calendar versions `YY.M.D.N`, for example `26.11.22.1`: the release
date in `Europe/Moscow` without leading zeros in month and day, then the number
of the release that day, starting at 1. The number says nothing about
compatibility; incompatible changes are described in the changelog.

`CFBundleShortVersionString` and `CFBundleVersion` in
`Sources/Rusifikator/Resources/Rusifikator-Info.plist` hold the same value. It
must strictly increase from release to release: a version that does not increase
is invisible to installed copies. After fetching the public tags,
`scripts/next-version.sh` prints the next one.

Releases through `v1.5.0` used semantic versions. They keep their numbers and do
not take part in the daily sequence.

## Scripts

These scripts build and check local artifacts; none publishes or uploads them.
SwiftPM may need the network to fetch dependencies and binary artifacts,
especially on the first build.

```sh
scripts/release-checks.sh                # the whole mandatory gate
scripts/release-checks.sh --guards-only  # secret scan, script tests and system prompt check
scripts/build-release-artifacts.sh       # dmg, appcast.xml, checksums, notes
scripts/verify-release-artifacts.sh      # verify what was built
scripts/next-version.sh                  # the next calendar version
```

`scripts/release-checks.sh --guards-only` runs the secret scan, the
release-script regression tests and `scripts/test-system-prompt.sh` without
building, running `swift test`, packaging, smoke-testing or building artifacts.
The full `scripts/release-checks.sh` gate scans tracked and untracked
non-ignored text files for key and token patterns, runs the release-script
regression tests, compares the bundled system prompt with its fixture, builds,
runs the test suite, checks that both version fields hold the same calendar
version and that `CHANGELOG.md` has a section for it dated the same day,
packages the application, smoke-tests the bundle including the single-instance
guard, and finally builds and verifies the release artifacts.

`scripts/smoke-test-app.sh` creates and cleans up a temporary
`RUSIFIKATOR_DATA_DIR` by default, so live smoke tests launch the packaged copy
and verify the single-instance guard without quitting an installed
`/Applications/Rusifikator.app` and without touching
`~/Library/Application Support/Rusifikator/`. Set `RUSIFIKATOR_DATA_DIR` to a
validated absolute, non-root, NUL-free path to test a specific directory, or set
`RUSIFIKATOR_SMOKE_STATIC_ONLY=1` to run static bundle checks without launching
the application.

Regression tests for the release guards run without building the application,
accessing the Keychain or publishing anything:

```sh
python3 scripts/test-release-scripts.py
```

### The Keychain timeout

Building the update metadata and verifying signatures reads the private EdDSA
key from the login Keychain through Sparkle's `generate_appcast` and
`sign_update`, and macOS may put an authorization dialog on screen and wait. An
unattended gate would otherwise look like it hangs with no output.

`scripts/release-metadata.sh` wraps those tools in `run_with_timeout`,
controlled by `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS` (a positive integer,
default `20`). When the timeout expires the whole process group is terminated
and the command ends with a non-zero status (`124`) and a message that macOS
Keychain may be waiting for interactive approval; a headless run therefore fails
cleanly instead of hanging. To let a real release pass, answer the Keychain
dialog once with «Всегда разрешать», or raise the timeout for that run:

```sh
RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS=120 scripts/release-checks.sh
```

A timeout exit is a blocker, not a passing check. Never treat it as a success or
silently skip the signing step.

## Cutting a version

1. Record the changes in the `Unreleased` section of `CHANGELOG.md`.
2. Fetch the public tags and take the version from `scripts/next-version.sh`.
3. Set it in both `Info.plist` fields.
4. Move `Unreleased` into a dated section for that version.
5. Run `scripts/release-checks.sh`.
6. Create a draft release tagged `v<version>` at the release commit.
   Attach `Rusifikator-<version>.dmg`, `appcast.xml` and `SHA256SUMS`. Verify
   that all three uploads completed before publishing the draft. A failed
   upload leaves the release in draft state and the previous feed in service.
7. Download those three published attachments into a separate temporary
   directory, then run `scripts/verify-release-artifacts.sh <download-directory>`.
   The default invocation checks local `dist/release`, which cannot prove that
   the published files are correct. A downloaded set does not need
   `RELEASE_NOTES.md`; local preparation still requires it. Missing
   `sign_update` or a Keychain timeout blocks verification instead of skipping
   the signature check.

`appcast.xml` must be attached to **every** release. The feed address resolves
to the newest release, so a release published without it breaks updating for
every installed copy.

The repository-local `release` skill (`.claude/skills/release`, mirrored for
Codex through `.agents/skills`) drives this whole cycle. It is private tooling
and never ships inside the application.

## The update signing key

The private EdDSA key lives in the current user's login Keychain, in an entry
named `ed25519` created by Sparkle's `generate_keys`. It must never appear in
the repository, the artifacts, the logs or the shipped application. Only the
public half ships, as `SUPublicEDKey` in `Info.plist`.

Back it up by copying the `ed25519` Keychain item to a backup Keychain kept
outside the repository; never export it to a file. The public half can be
printed at any time:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p
```

Losing the private key cannot be repaired through an update: it would take a
new version carrying a new `SUPublicEDKey`, installed by hand by everyone.

## When a release fails

A published version is immutable. Tags, releases and artifacts are never reused,
moved or overwritten; a mistake is corrected by the next version.

- **Artifacts broke, nothing is published yet.** Delete `dist/release`, fix the
  cause, run `scripts/release-checks.sh` again.
- **The Keychain prompt timed out or signing is blocked.** This is a blocker for
  the gate. Answer the dialog or increase
  `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS`, then rerun the failed check; do not
  bypass `generate_appcast` or `sign_update`.
- **Published, and the application is unusable.** Ship the next patch version
  the normal way. Its `appcast.xml` becomes current immediately, because the
  feed always points at the newest release.
- **Published without `appcast.xml`.** Updating is broken for every installed
  copy. Ship the next version the normal way with `appcast.xml` attached; never
  amend the already-published release.
- **The signing key is lost.** See above: a new version with a new public key,
  installed manually.

## If a Developer ID appears

Three changes, none of which breaks installed copies:

1. pass a "Developer ID Application: …" certificate via
   `RUSIFIKATOR_SIGN_IDENTITY` (or set it as the default in
   `scripts/package-app.sh`), keeping explicit inner-to-outer signing without
   `--deep` — `scripts/package-app.sh` already enables `--timestamp` and
   `--options runtime` for Developer ID identities and preserves
   `Sparkle.framework`'s helper entitlements;
2. add notarization (`notarytool`) and `stapler` for the finished `.dmg` to the
   release process;
3. leave the EdDSA signature alone — Sparkle checks both, and the key and the
   certificate must not change at the same time.

After that the manual unblocking steps can be dropped from the README.
