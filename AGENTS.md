# Repository instructions

This is a native macOS 26 menu-bar application built as a Swift Package.

## Sources of truth

- `README.md` is the public front page: product behavior, installation, usage,
  updating, the limits of a build without Developer ID, and privacy
  disclosures. It is written for the person who installs the application, not
  for the maintainer. `README.en.md` is its English translation and must stay
  in step with it.
- `docs/RELEASING.md` owns release maintenance: version numbering, the release
  scripts, storage of the update signing key, preparing the next version, and
  recovery from a failed release.
- `CONTRIBUTING.md` owns the contributor-facing environment, checks and pull
  request expectations; `SECURITY.md` owns vulnerability reporting and scope.
- `DESIGN.md` owns visual and interaction constraints.
- `CHANGELOG.md` owns the user-visible history of released versions.
- `Sources/Rusifikator/Resources/Rusifikator-Info.plist` owns the canonical
  version, the update feed address, and the update signing public key.

## Required contracts

- Keep cleanup requests isolated: each request contains only the fixed system
  prompt and the current editor text. Never add local history to API requests.
- Accept only HTTPS providers. Keep API keys in Keychain and bound to the
  provider origin; reject cross-origin and HTTPS-downgrade redirects.
- Never include API keys, source transcripts, or generated results in logs,
  diagnostics, or user-facing error details.
- Keep `Sources/Rusifikator/Resources/SystemPrompt.txt` byte-identical to
  `Tests/Fixtures/ExpectedSystemPrompt.txt`. Update both when changing the
  system prompt.
- The application bundle is assembled manually by `scripts/package-app.sh`.
  When adding or changing bundled resources, update both `Package.swift` and
  the packaging script.
- Only one instance may run per user session. The claim is an advisory file
  lock keyed by bundle identifier, taken in `Sources/Rusifikator/main.swift`
  before the delegate exists. Never identify instances by process name and
  never terminate another process. `RUSIFIKATOR_DATA_DIR` (validated absolute,
  non-root, NUL-free path) overrides the support and lock directory for
  isolated runs while preserving `~/Library/Application Support/Rusifikator`
  when unset or invalid.
- Keep updates on Sparkle. Serve the feed over HTTPS, keep `SUPublicEDKey` in
  the bundle, and keep the private EdDSA key in the Keychain only — never in
  the repository, the artifacts, the logs or the shipped application. Release
  scripts bound Sparkle Keychain calls (`generate_appcast`, `sign_update`) via
  `run_with_timeout` using `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS` (default
  `20`).
- `CFBundleShortVersionString` and `CFBundleVersion` hold the same calendar
  version `YY.M.D.N`; the update channel compares it, so it must increase with
  every release.
- A published version is immutable. Never reuse, move or overwrite a released
  tag, release or artifact; correct it with a new version.

## Releases

`.claude/skills/release` is the canonical release skill; `.agents/skills/release`
is a repository-relative symlink to it, so Claude Code and Codex read one
source. It is a private repository skill and must never be bundled into the
application.

Publication is a separate, explicitly authorised step. The full procedure lives
in `docs/RELEASING.md`.

## Public repository

This repository is public. Keep maintainer-only material out of `README.md`
and never commit local absolute paths. For consistency of the community files
(`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`)
with the owner's other public repositories, use an owner-designated reference.
If none is documented, ask which repository to follow before changing policy.

## Validation

Run the baseline checks after code changes:

```sh
swift build
swift test
```

`swift test` uses the in-memory Keychain backend by default and skips native
Accessibility tests when AX trust or an interactive GUI session is unavailable.
Set `RUSIFIKATOR_TEST_LIVE_KEYCHAIN=1` to exercise the real login Keychain, and
`RUSIFIKATOR_REQUIRE_AX_TESTS=1` to fail instead of skipping when Accessibility
is unavailable.

After changing the system prompt:

```sh
scripts/test-system-prompt.sh
```

After changing release scripts or their regression tests:

```sh
python3 scripts/test-release-scripts.py
scripts/release-checks.sh --guards-only
zsh -c 'source scripts/release-metadata.sh; require_calendar_version && extract_release_notes >/dev/null'
```

After changing packaging, resources, or application metadata:

```sh
scripts/package-app.sh
scripts/smoke-test-app.sh dist/Rusifikator.app
```

`scripts/package-app.sh` replaces the ignored `dist/Rusifikator.app` artifact.
`scripts/smoke-test-app.sh` creates and cleans up a temporary
`RUSIFIKATOR_DATA_DIR`, so live smoke tests pass without conflicting with a
running `/Applications/Rusifikator.app`. For release artifact builds and
verification, `RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS` (default `20`) bounds
Sparkle Keychain operations (`generate_appcast`, `sign_update`).
There is no automated UI test suite; visually inspect affected flows for UI
changes.

<!-- x9-performance:start -->
## Performance

Performance notes for this repository live in `docs/research/performance/`.

- Before changing code for speed, memory, load, or cost, read `docs/research/performance/README.md`, `docs/research/performance/architecture-options.md`, the recent entries of `docs/research/performance/journal.md`, and relevant reports in `docs/research/performance/audits/`; do not retry an approach the journal records as rejected without new evidence.
- Keep any wait, retry, or limit that the notes or a code comment mark as a guard, unless the condition it protects is handled another way.
- Claim a performance gain only with before-and-after numbers measured as `docs/research/performance/README.md` describes, and record the attempt in the journal, including reverted ones. When the change addresses an issue recorded in the journal or an audit report, name the check in the journal entry.
<!-- x9-performance:end -->

<!-- x9-context-files-generator:execution:start -->
## Execution discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the project's existing verification tools. Do not build a separate acceptance framework merely to verify a routine change.
- After a check fails, run the failing check and checks affected by its fix. Repeat a previously passing check when the change could invalidate its result or the project requires a fresh run.
- Keep code comments focused on non-obvious reasons, invariants, and workarounds. Preserve license notices and useful API documentation; avoid narrating the code.
<!-- x9-context-files-generator:execution:end -->

<!-- x9-context-files-generator:sources-of-truth:start -->
## Sources of truth and decisions

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the repository's existing source for each relevant fact; link to it instead of maintaining a competing copy. Follow explicit project rules when sources disagree.
- Distinguish proposals, accepted decisions, and historical evidence. Do not present an inference or an unapproved proposal as an accepted project decision.
- Read sources relevant to the current task. Do not create a work registry, decision log, or status document merely to satisfy this block.
<!-- x9-context-files-generator:sources-of-truth:end -->

<!-- x9-context-files-generator:documentation:start -->
## Documentation discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Update current documentation affected by a change. Preserve historical plans and research as historical evidence rather than silently rewriting them to describe the present.
- Keep setup and verification procedures in their existing scripts or documentation, with concise entry points in README or agent instructions where useful.
- Keep current work status in its existing home; do not maintain competing status summaries across documents.
- For documentation-only changes, run the applicable documentation checks and inspect changed repository-relative links. Run code checks when the change affects what they verify.
- Use a tool's configured artifact location instead of creating a parallel directory.
<!-- x9-context-files-generator:documentation:end -->

<!-- x9-context-files-generator:compound-engineering:start -->
## Compound Engineering

Shared overrides from the `x9-context-files-generator` template. Explicit user and repository instructions take precedence. Local records existing project facts and scoped delegations; project-specific workflow rules belong outside this block.

These rules bind every Compound Engineering executor that plans or implements a delivery stage and take precedence over skill defaults. The acceptance lead is the user or an agent or role the user has explicitly authorized to accept this work. This block neither requires a CTO nor creates another project role.

- Any work, including review, planning, and implementation, may use a model from another provider configured in this environment and give it the private-repository content the work needs, without separate confirmation. Inside T3 Code, launch such a worker through T3 `delegate_task`, not through a skill's own launcher such as `ce-work` cross-model execution, so the user can see and stop it in the app.
- Multi-model work (Bake-off candidates, oracle panels, cross-model review) follows the active model-routing configuration (`~/.agents/models.md` and `~/.agents/models.json`, with repository `.x9-models.json` and `.x9-cto.json` overrides) unless the user asks otherwise.
- Unless the user explicitly authorizes a different shipping path, shipping for a delivery stage ends at local commits in the authorized checkout: do not push, open or update a pull request, merge, babysit, or write to a tracker. This is the project-defined shipping process for standalone `ce-work` and an explicit `commit only` override for interactive `ce-debug` runs within the stage. Publication after acceptance follows the user's explicit grant and repository instructions; without one, the owner publishes after acceptance.
- For any paid external action in a delivery stage, stay within the approved target, actions, attempt count, and budget; if a previous attempt's outcome is unknown, reconcile it through read-only status or receipts before considering another attempt rather than risking a duplicate paid action.
- Before planning, implementing, verifying, accepting, simplifying, reviewing, or retrying a paid action for a delivery stage with `ce-*` skills (`ce-plan`, `ce-work`, `ce-debug`, `ce-simplify-code`, `ce-code-review`), read `.agents/policies/compound-engineering.md` (and re-read it if compacted) — it owns stage Verification Contracts, depth assessment, per-unit fresh subagent commits, acceptance, simplify/review sequencing, and departures. If the file is missing or unreadable, stop only the dependent stage work and report it.
<!-- x9-context-files-generator:compound-engineering:end -->
