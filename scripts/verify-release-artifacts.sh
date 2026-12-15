#!/bin/zsh

# Checks that local or downloaded release artifacts describe the intended version, are
# reachable only over HTTPS, carry a verifiable signature and contain no
# signing key material.

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

fail() {
  print -u2 "$1"
  exit 1
}

(( $# <= 1 )) || fail "Usage: scripts/verify-release-artifacts.sh [artifact-directory]"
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
  # The published attachment set has three files; local preparation also needs notes.
  fail "Release notes are missing: $release_notes_path"
fi

appcast=$(<"$appcast_path")

[[ "$feed_url" == https://* ]] || fail "Update feed must be HTTPS: $feed_url"
[[ -n "$public_ed_key" ]] || fail "SUPublicEDKey is not set in the application"

[[ "$appcast" == *"<sparkle:version>$canonical_version</sparkle:version>"* ]] \
  || fail "Update metadata does not describe version $canonical_version"
[[ "$appcast" == *"<sparkle:shortVersionString>$display_version</sparkle:shortVersionString>"* ]] \
  || fail "Update metadata does not show version $display_version"
[[ "$appcast" == *"$download_url_prefix$dmg_name"* ]] \
  || fail "Update metadata does not point at $download_url_prefix$dmg_name"
[[ "$appcast" == *'sparkle:edSignature="'* ]] \
  || fail "Update metadata carries no EdDSA signature"

# Every download the application can be sent to has to be HTTPS.
insecure=$(grep -o 'url="http://[^"]*"' "$appcast_path" || true)
[[ -z "$insecure" ]] || fail "Update metadata contains a plain HTTP address: $insecure"

signature=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$appcast_path" | head -1)
[[ -n "$signature" ]] || fail "Could not read the EdDSA signature"

[[ -x "$sparkle_tools/sign_update" ]] || fail "Signature verifier is missing: sign_update. Run 'swift build' first."
"$sparkle_tools/sign_update" --verify "$dmg_path" "$signature" >/dev/null \
  || fail "The disk image does not match the published signature"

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
    r"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]+={0,2}(?![A-Za-z0-9+/=])", text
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
command -v python3 >/dev/null 2>&1 || fail "Secret scanner is missing: python3"
for artifact in "${text_artifacts[@]}"; do
  if ! scan_text_artifact "$artifact"; then
    fail "Unexpected secret-looking value in $artifact"
  fi
done

print "Release artifacts verified for $canonical_version"
