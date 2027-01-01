#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"
require_sparkle_tools
require_calendar_version

notes=$(extract_release_notes) || exit 1

rm -rf "$release_dir"
install -d "$release_dir"

cleanup_temp_artifacts() {
  rm -f "$sparkle_notes_path"
  rm -rf "$release_dir/old_updates"
}
cleanup() {
  local exit_status=$?
  trap '' INT TERM HUP
  cleanup_temp_artifacts
  exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

"$release_repo_root/scripts/make-dmg.sh"

print -r -- "$notes" > "$release_notes_path"
# Sparkle picks up release notes from a file named after the archive.
{
  print -r -- "## Русификатор $display_version"
  print -r -- "$notes"
} > "$sparkle_notes_path"

# Explicit `|| exit $?` works around a zsh quirk where a shell function
# returning non-zero under `set -e` skips the EXIT trap.
run_with_timeout "$keychain_timeout_seconds" "generate_appcast" \
  "$sparkle_tools/generate_appcast" \
  --download-url-prefix "$download_url_prefix" \
  --link "$release_project_url" \
  --full-release-notes-url "$release_project_url/blob/main/CHANGELOG.md" \
  --embed-release-notes \
  "$release_dir" || exit $?

[[ -f "$appcast_path" ]] || {
  print -u2 "generate_appcast produced no appcast.xml"
  exit 1
}

cleanup_temp_artifacts

(
  cd "$release_dir"
  shasum -a 256 "$dmg_name" appcast.xml > "SHA256SUMS"
)

"$release_repo_root/scripts/verify-release-artifacts.sh"

print "Release artifacts for $canonical_version are in $release_dir"
