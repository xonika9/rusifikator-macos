<p align="center">
  <img src="assets/rusifikator-hero.jpg" alt="Rusifikator: from a raw transcript to clean Russian prose" width="100%">
</p>

<p align="center">
  Language: <a href="README.md">Русский</a> · <strong>English</strong>
</p>

# Rusifikator

[![Latest release](https://img.shields.io/github/v/release/xonika9/rusifikator-macos?label=release)](https://github.com/xonika9/rusifikator-macos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/xonika9/rusifikator-macos/total?label=downloads)](https://github.com/xonika9/rusifikator-macos/releases)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple&logoColor=white)](#installation)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A menu bar utility that turns a raw voice transcript into clean Russian prose. Dictate, paste the transcript, get readable text without the false starts, repetitions and misheard words.

- Lives in the menu bar, opens with a single click, and stays out of the Dock.
- Every run is isolated: a request carries only the fixed system prompt and the text currently in the field.
- The last five results are stored locally and never travel with a new request.
- Works with any OpenAI-compatible provider over HTTPS; the key lives in the Keychain.
- The interface follows the system light or dark theme and is in Russian only.
- Updates arrive through [Sparkle](https://sparkle-project.org) over HTTPS with EdDSA signature verification.

> I publish field notes on AI models and developer tooling in [Контролируемые галлюцинации](https://t.me/+DOZWlhI4r4EyYjgy), a Russian-language Telegram channel.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/rusifikator-result-dark.png">
    <img src="assets/rusifikator-result-light.png" alt="A processed entry: the transcript on top, the finished text below" width="420">
  </picture>
</p>

<p align="center">
  <sub>On top, what the dictation produced. Below, what you can actually send.</sub>
</p>

## Installation

Requires macOS 26 or newer on Apple Silicon.

1. Download `Rusifikator-<version>.dmg` from the [latest release](https://github.com/xonika9/rusifikator-macos/releases/latest).
2. Open the disk image and drag Rusifikator into Applications.
3. Launch Rusifikator from Applications. macOS will refuse the first launch — that is expected, see below.

The application carries a local ad-hoc signature and no Apple Developer ID certificate, so the first launch is unblocked by hand, once:

1. try to open Rusifikator from Applications;
2. open System Settings → Privacy & Security;
3. under Security, click "Open Anyway" and confirm with your password.

After that it opens on a double click like anything else. The limits of this arrangement are described under [Signing and Gatekeeper](#signing-and-gatekeeper).

Keep Rusifikator in Applications: updates cannot be installed from a mounted disk image or a quarantined copy, and “Запускать при входе” (launch at login) only works for a copy in Applications.

## Usage

The Rusifikator icon appears in the menu bar. Left-clicking opens the popover with the editor right under the icon; right-clicking (or Control-clicking) opens a short context menu with the version, “Настройки…” (settings, `⌘,`) and “Выход” (quit, `⌘Q`).

Before the first run, open the settings, fill in the “Адрес API” and “API-ключ” fields and press “Сохранить” (save). The defaults are the endpoint `https://liteapi.gotacat.dev/` and the model `proxy/gpt-5.6-terra`; both can be changed to any other OpenAI-compatible provider.

From there the loop is simple: paste the transcript, run the cleanup, copy the result. Unclear and garbled passages are corrected when the text makes the intended wording unambiguous; otherwise the words stay as transcribed. Items numbered aloud become a numbered list.

If a VPN drops the secure connection before the text is sent, the application retries once. If the connection still fails, the error message points to the VPN or server as the likely cause.

### Settings

Settings open from the gear in the header, with `⌘,` or from the icon menu. Changes to the address, key, model and streaming apply when you press “Сохранить”:

- **“Адрес API”** (API address) — accepts only HTTPS addresses with no username or password in the URL. Four path forms are supported: no path (`https://example.com`), `/v1`, `/chat/completions` and `/v1/chat/completions`; a trailing `/` makes no difference. The application normalizes any of them to the fixed `POST /v1/chat/completions` endpoint on the same host (for example, `https://example.com/v1` → `https://example.com/v1/chat/completions`). Other paths, `http://`, query parameters (`?…`) and fragments (`#…`) are rejected.
- **“API-ключ”** (API key) — stored only in the Keychain and bound to the provider address.
- **“Модель”** (model) — the exact model or alias name at the provider.
- **“Стриминг ответа”** (streaming) — an optional mode for reading the text while processing continues. It is off by default. Preview text cannot be selected or copied; only the confirmed final answer enters history. Cancellation, an error or an incomplete response clears the preview. A regular complete response from the server is accepted without resending the request. For an incompatible response, turn the mode off manually before trying again: the application never resends the text automatically to switch modes.
- **Connection check** — the “Проверить” button sends a normal short test request to `POST /v1/chat/completions` with the fixed system prompt and a service string, using the draft address, model and key from the window, and reports whether the provider answers. It does not save the draft values and does not test streaming: the check is always sent without streaming, even if “Стриминг ответа” is enabled.
- **“Система”** (system) — the launch at login switch and the update check. If macOS needs your approval for launch at login, a link to System Settings appears right underneath.

Two habits worth knowing in advance:

- **One instance per session.** A second launch brings the running copy forward and exits immediately — no second menu bar icon appears.
- **The editor tidies up after itself.** If the window stayed closed for two minutes or longer, the next opening starts with an empty field. History is left alone, and a request that is still running is never interrupted: it finishes and lands in history.

## Updates

The “Проверить обновления” button lives in Settings, in the “Система” section; next to it you can see whether a check is running, the latest version is installed, a new version is available or the check failed. Just after launch, update preparation may appear briefly; checking is unavailable until it finishes. Once a day the application quietly checks the channel on its own and never interrupts your work; the update window only opens on an explicit click.

Updates run on [Sparkle](https://sparkle-project.org), the standard update mechanism for macOS applications distributed outside the App Store:

- metadata and the disk image are fetched over HTTPS only;
- the image is verified by an EdDSA signature before it is unpacked, and a modified file is not installed;
- the owner confirms the installation, after which the application relaunches;
- quarantine is cleared from a verified update, so the unblocking step from Installation is not repeated.

Updating is refused while the application runs from a mounted disk image or a quarantined copy: move it to Applications first. The application says so explicitly in that case.

## Privacy

- The provider endpoint, model and the “Стриминг ответа” setting live in `UserDefaults`; the API key lives only in the Keychain, bound to the provider's HTTPS origin. Changing providers requires entering the key again.
- A request carries the system prompt and the current field text. Local history is never appended to a request.
- The last five source/result pairs are kept in a JSON file inside Application Support. History can be erased from the application; it never reaches analytics or logs.
- The update check talks only to the update channel and sends no text, no settings and no API key.
- Copying happens only on an explicit click. After that the text sits in the system pasteboard, reachable by clipboard managers, Universal Clipboard and other applications.
- The provider receives the current transcript. Its retention and processing rules are outside this application's control and have to be judged separately.

## Signing and Gatekeeper

The project has no Apple Developer ID certificate and no notarization. What follows from that:

| | Current state |
| --- | --- |
| First launch | Gatekeeper blocks the ad-hoc signature; unblocked by hand, once |
| Updates | Verified by EdDSA; quarantine is cleared, so no repeat unblocking |
| What replaces Developer ID | The application trusts only images signed with the owner's private key |
| macOS protections | Nothing is disabled: Gatekeeper, quarantine and signature checks work normally |
| Architecture | Built for Apple Silicon and marked `arm64`; Intel Macs will not receive updates |
| Signing key | Without Developer ID, `SUPublicEDKey` cannot be rotated through an update |

Obtaining a certificate later breaks nothing for installed copies; what changes then is described in [docs/RELEASING.md](docs/RELEASING.md).

## Building from source

The project deliberately stays a compact Swift Package.

```sh
swift build
swift test
scripts/package-app.sh
scripts/smoke-test-app.sh dist/Rusifikator.app
```

The bundle lands in `dist/Rusifikator.app`. The smoke test launches the packaged copy in an isolated temporary data directory, so you do not need to quit the installed Rusifikator. Environment details, working in Xcode and the rules for changes are in [CONTRIBUTING.md](CONTRIBUTING.md); the release process is in [docs/RELEASING.md](docs/RELEASING.md).

## Contributing and security

Bug reports, reproducible compatibility findings and focused improvements are welcome — start with [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities through [SECURITY.md](SECURITY.md) rather than a public issue. Conduct is covered by the [Code of Conduct](CODE_OF_CONDUCT.md).

Version history lives in [CHANGELOG.md](CHANGELOG.md).

## Related apps

This app has siblings with the same look and habits:

- [Bufer](https://github.com/xonika9/bufer-macos): clipboard history with search, previews and actions.
- [Kontext](https://github.com/xonika9/kontext-macos): paths, VS Code and new files right in the Finder menu.

## License

[MIT](LICENSE).
