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
scripts/release-checks.sh            # the whole mandatory gate
scripts/build-release-artifacts.sh   # dmg, appcast.xml, checksums, notes
scripts/verify-release-artifacts.sh  # verify what was built
scripts/next-version.sh              # the next calendar version
```

`scripts/release-checks.sh` scans tracked and untracked non-ignored text files
for key and token patterns, runs the release-script regression tests, builds,
runs the test suite, compares the bundled system prompt with its fixture, checks
that both version fields hold the same calendar version and that `CHANGELOG.md`
has a section for it dated the same day, packages the application, smoke-tests
the bundle including the single-instance guard, and finally builds and verifies
the release artifacts.

Regression tests for the release guards run without building the application,
accessing the Keychain or publishing anything:

```sh
python3 scripts/test-release-scripts.py
```

Two things routinely surprise a first run:

- The smoke test launches the packaged copy, and only one instance may own a
  user session. Quit the installed Rusifikator first; the script reports the
  bundle identity and the session lock file that is in the way.
- Building the update metadata reads the private EdDSA key from the Keychain,
  and macOS may put an authorization dialog on screen and wait. The gate then
  looks like it hangs with no output. Answer it once with «Всегда разрешать».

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
   `sign_update` blocks verification instead of skipping the signature check.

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

Back it up by hand and store it outside the repository:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x ~/Desktop/rusifikator-eddsa.key
```

Delete that file once it is somewhere safe. The public half can be printed at
any time:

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
- **Published, and the application is unusable.** Ship the next patch version
  the normal way. Its `appcast.xml` becomes current immediately, because the
  feed always points at the newest release.
- **Published without `appcast.xml`.** Updating is broken for every installed
  copy. Attach the missing file to that same release — the one case where an
  existing release is amended, and it does not change the published image.
- **The signing key is lost.** See above: a new version with a new public key,
  installed manually.

## If a Developer ID appears

Three changes, none of which breaks installed copies:

1. in `scripts/package-app.sh`, replace `--sign -` with a "Developer ID
   Application" certificate and `--options runtime`;
2. add notarization (`notarytool`) and `stapler` for the finished `.dmg` to the
   release process;
3. leave the EdDSA signature alone — Sparkle checks both, and the key and the
   certificate must not change at the same time.

After that the manual unblocking steps can be dropped from the README.
