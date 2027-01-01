#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

fail() {
  print -u2 "$1"
  exit 1
}

(( $# <= 1 )) || fail "Usage: scripts/verify-release-artifacts.sh [artifact-directory]"
require_calendar_version
if (( $# == 1 )); then
  release_dir=${1:A}
  dmg_path="$release_dir/$dmg_name"
  appcast_path="$release_dir/appcast.xml"
  checksums_path="$release_dir/SHA256SUMS"
  release_notes_path="$release_dir/RELEASE_NOTES.md"
fi

[[ -f "$dmg_path" ]] || fail "Disk image is missing: $dmg_path"
[[ -f "$appcast_path" ]] || fail "Update metadata is missing: $appcast_path"
[[ -f "$checksums_path" ]] || fail "Checksums are missing: $checksums_path"
text_artifacts=("$appcast_path" "$checksums_path")
if [[ -f "$release_notes_path" ]]; then
  text_artifacts+=("$release_notes_path")
elif (( $# == 0 )); then
  fail "Release notes are missing: $release_notes_path"
fi

[[ "$feed_url" == https://* ]] || fail "Update feed must be HTTPS: $feed_url"
[[ -n "$public_ed_key" ]] || fail "SUPublicEDKey is not set in the application"

signature=$(python3 - \
  "$appcast_path" "$checksums_path" "$dmg_path" "$dmg_name" \
  "$canonical_version" "$display_version" "$download_url_prefix$dmg_name" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

(
    appcast_path, checksums_path, dmg_path, dmg_name,
    canonical_version, display_version, expected_url,
) = sys.argv[1:]
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def reject(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


try:
    root = ET.parse(appcast_path).getroot()
except ET.ParseError as error:
    reject(f"Update metadata is not valid XML: {error}")
if root.tag != "rss":
    reject("Update metadata root element must be <rss>")
channels = root.findall("channel")
if len(channels) != 1:
    reject(f"Update metadata must contain exactly one <channel>; found {len(channels)}")
items = channels[0].findall("item")
if len(items) != 1:
    reject(f"Update metadata must contain exactly one update <item>; found {len(items)}")
item = items[0]


def single_child_text(tag, description):
    matches = item.findall(tag)
    if len(matches) != 1:
        reject(f"Update metadata must contain exactly one {description}; found {len(matches)}")
    return (matches[0].text or "").strip()


if single_child_text(SPARKLE + "version", "sparkle:version element") != canonical_version:
    reject(f"Update metadata does not describe version {canonical_version}")
if single_child_text(SPARKLE + "shortVersionString", "sparkle:shortVersionString element") != display_version:
    reject(f"Update metadata does not show version {display_version}")


def check_https(link):
    if link.startswith("http://"):
        reject(f"Update metadata contains a plain HTTP address: {link}")
    if link and not link.startswith("https://"):
        reject(f"Update metadata link is not HTTPS: {link}")


for element in root.iter():
    for name, value in element.attrib.items():
        local_name = name.rsplit("}", 1)[-1]
        if local_name in {"url", "href"} or local_name.lower().endswith("link"):
            check_https(value.strip())
    local_element = element.tag.rsplit("}", 1)[-1]
    if local_element == "link" or local_element.lower().endswith("link"):
        check_https((element.text or "").strip())

enclosures = item.findall("enclosure")
if len(enclosures) != 1:
    reject(f"Update metadata must contain exactly one enclosure; found {len(enclosures)}")
enclosure = enclosures[0]
enclosure_url = enclosure.get("url", "").strip()
if enclosure_url != expected_url:
    reject(f"Update metadata does not point at {expected_url}")
expected_length = str(Path(dmg_path).stat().st_size)
declared_length = enclosure.get("length", "").strip()
if declared_length != expected_length:
    reject(
        f"Update metadata enclosure length {declared_length!r} "
        f"does not match disk image size {expected_length}"
    )
signature = enclosure.get(SPARKLE + "edSignature", "").strip()
if not signature:
    reject("Update metadata carries no EdDSA signature")

try:
    checksums = Path(checksums_path).read_text(encoding="utf-8")
except (OSError, UnicodeDecodeError) as error:
    reject(f"Checksums could not be read: {error}")
if not checksums:
    reject("Checksums file is empty")
expected_files = {dmg_name, "appcast.xml"}
seen = {}
for number, line in enumerate(checksums.splitlines(), start=1):
    match = re.fullmatch(r"([0-9A-Fa-f]{64}) [ *](.+)", line)
    if match is None:
        reject(f"Checksums contain a malformed entry on line {number}")
    name = match.group(2)
    if name not in expected_files:
        reject(f"Checksums contain an unexpected extra entry: {name}")
    if name in seen:
        reject(f"Checksums contain a duplicate entry for: {name}")
    seen[name] = match.group(1)
for name in sorted(expected_files - set(seen)):
    reject(f"Checksums are missing an entry for: {name}")
print(signature)
PY
) || exit 1
[[ -n "$signature" ]] || fail "Could not read the EdDSA signature"

[[ -x "$sparkle_tools/sign_update" ]] || fail "Signature verifier is missing: sign_update. Run 'swift build' first."
sign_update_status=0
run_with_timeout "$keychain_timeout_seconds" "sign_update" \
  "$sparkle_tools/sign_update" --verify "$dmg_path" "$signature" >/dev/null \
  || sign_update_status=$?
if (( sign_update_status != 0 )); then
  (( sign_update_status == 124 )) && exit 124
  if (( sign_update_status == 125 || sign_update_status == 127 )); then
    fail "Could not run the signature verifier sign_update"
  fi
  if (( sign_update_status >= 128 )); then
    fail "The signature verifier sign_update was interrupted (status $sign_update_status)"
  fi
  fail "The disk image does not match the published signature"
fi

# Sparkle's sign_update --verify checks against the Keychain key pair, so also
# check the published signature directly against the trusted source public key.
command -v swift >/dev/null 2>&1 || fail "Signature verifier is missing: swift"
if ! swift - "$dmg_path" "$public_ed_key" "$signature" >/dev/null 2>&1 <<'SWIFT'
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let publicKeyData = Data(base64Encoded: arguments[2]), publicKeyData.count == 32,
      let signatureData = Data(base64Encoded: arguments[3]), signatureData.count == 64,
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData),
      let message = try? Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
else {
  exit(1)
}
exit(publicKey.isValidSignature(signatureData, for: message) ? 0 : 1)
SWIFT
then
  fail "The disk image does not match the trusted signature in SUPublicEDKey"
fi

(
  cd "$release_dir"
  shasum -a 256 --check --status SHA256SUMS
) || fail "Checksums do not match the artifacts"

scan_text_artifact() {
  python3 - "$1" "$signature" "$public_ed_key" >/dev/null 2>&1 <<'PY'
import base64
import binascii
import re
import sys

path, signature, public_key = sys.argv[1:4]


def decode(token):
    if len(token) % 4 == 1:
        return None
    padded = token + "=" * (-len(token) % 4)
    try:
        return base64.b64decode(padded, validate=True)
    except (binascii.Error, ValueError):
        return None


with open(path, "r", encoding="utf-8", errors="replace") as artifact:
    text = artifact.read()

allowed_keys = {public_key, signature}
public_key_bytes = decode(public_key)
signature_bytes = decode(signature)
for token in re.findall(
    r"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]+={0,2}(?![A-Za-z0-9+/=])", text
):
    if token in allowed_keys:
        continue
    decoded = decode(token)
    if decoded is not None and (
        decoded == public_key_bytes
        or (len(decoded) == 64 and decoded == signature_bytes)
    ):
        continue
    if len(token) >= 100 or (
        decoded is not None and len(decoded) in (32, 96)
    ):
        sys.exit(1)
PY
}

# A private EdDSA key is 32 bytes (new format) or 96 bytes (old format) when
# base64-decoded and must never leave the Keychain. The public key, signature
# and hexadecimal checksums are expected and allowed.
for artifact in "${text_artifacts[@]}"; do
  if ! scan_text_artifact "$artifact"; then
    fail "Unexpected secret-looking value in $artifact"
  fi
done

print "Release artifacts verified for $canonical_version"
