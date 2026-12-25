# Release checks

Run from the repository root:

```bash
scripts/release-checks.sh
git diff --check
```

`scripts/release-checks.sh` is the whole mandatory gate (use `scripts/release-checks.sh --guards-only` only for quick secret-scan, release-script regression test and system-prompt checks, never as a substitute for the full release gate). The full gate scans tracked and untracked non-ignored text files for key and token patterns, runs the release-script regression tests, compares the bundled system prompt with its fixture, builds, runs the test suite, verifies that both version fields hold the same calendar version and that `CHANGELOG.md` has a section for it dated the same day, packages the application, smoke-tests the packaged bundle including the single-instance guard, and finally builds and verifies the release artifacts.

The gate builds and checks local artifacts; it never publishes or uploads them. SwiftPM may need the network to fetch dependencies and binary artifacts, especially on the first build. Installing missing scanner dependencies may also require the network.

Building the update metadata and verifying signatures read the private EdDSA key from the Keychain, and macOS may put an authorisation dialog on screen and wait. `scripts/release-metadata.sh` bounds `generate_appcast` and `sign_update` via `run_with_timeout` with `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS` (positive integer, default `20`), so the gate terminates the timed-out process group and exits `124` with a timeout message instead of hanging. Answer the dialog with «Всегда разрешать» once, or raise `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS` for that run; an exit `124` timeout is a `BLOCKED` result, never a pass.

## Reading the result

The smoke test launches the packaged application in a fresh temporary `RUSIFIKATOR_DATA_DIR` (cleaned up on exit, so it runs without quitting an installed `/Applications/Rusifikator.app` or touching `~/Library/Application Support/Rusifikator/`) and starts a second copy. It fails when a second instance stays alive, which is what protects the guarantee that only one menu bar icon can exist. Pass `RUSIFIKATOR_DATA_DIR=<abs-path>` to test a specific directory, or `RUSIFIKATOR_SMOKE_STATIC_ONLY=1` to run only static bundle checks without launching (for example against an installed copy); `scripts/release-checks.sh` forces `RUSIFIKATOR_SMOKE_STATIC_ONLY=0` so the release gate always exercises live single-instance behavior.

Artifact verification fails when the update feed is not HTTPS, when `appcast.xml` does not describe the released version, when the download address does not match the release tag, when the EdDSA signature is missing or does not match the disk image, when `sign_update` is unavailable or times out, or when the checksums disagree.

By default, `scripts/verify-release-artifacts.sh` checks local `dist/release`, including the release notes. For publication verification, download the published disk image, `appcast.xml` and `SHA256SUMS` into a separate temporary directory, then run `scripts/verify-release-artifacts.sh <download-directory>`. This mode checks that three-file attachment set; it does not require a separate release-notes file. It never substitutes the local build for downloaded files.

## Documentation prose

Resolve the installed `humanizer-ru` skill and its bundled scanner from the live runtime, apply the skill to the final Russian documentation at documentation-level intensity, and run the scanner against the Russian documentation changed for this release, then confirm that `README.en.md` still states the same facts. Treat findings as evidence to review, never as permission to damage a fact, command, identifier, link or supported-behaviour claim. If scanner dependencies are missing, install them only in an ephemeral environment.

## When something is unavailable

Record the exact commands and their outcomes. If an executable, dependency, credential, network route or GitHub permission is missing, mark the gate `BLOCKED` and name the missing prerequisite. Never silently skip a check.
