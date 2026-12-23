## What changes

<!-- One or two sentences on the behavior that changes, from the user's side. -->

## Why

<!-- The problem this solves. Link an issue if there is one. -->

## How it was verified

<!-- Name what you actually ran and what it said. An honest gap is fine. -->

- [ ] `swift build`
- [ ] `swift test`
- [ ] `scripts/test-system-prompt.sh` (if the system prompt changed)
- [ ] `python3 scripts/test-release-scripts.py` (if release scripts or guards changed)
- [ ] `scripts/package-app.sh` and `scripts/smoke-test-app.sh` (if packaging, resources or metadata changed)
- [ ] Affected editor, history and Settings flows inspected visually (if the interface changed)

## Data safety

- [ ] No API keys, real transcripts or generated results are included in this pull request, commits, logs or attachments.
- [ ] Any test or reproduction data is synthetic.

## Contracts

- [ ] Requests still carry only the fixed system prompt and the current editor text.
- [ ] HTTPS-only providers, Keychain storage and origin binding are unchanged.
- [ ] No API key, transcript or generated result reaches logs, diagnostics or error text.
- [ ] Visuals and wording follow `DESIGN.md`; shared family files stay identical across the sibling repositories (if the interface changed).
- [ ] User-visible changes are recorded in the `Unreleased` section of `CHANGELOG.md`.
