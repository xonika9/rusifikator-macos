#!/bin/zsh

# Shared release facts. Sourced by the other release scripts so the canonical
# version, the update channel and the tool paths are defined in one place.

set -euo pipefail

release_repo_root=${0:A:h:h}
plist_buddy=/usr/libexec/PlistBuddy
info_plist_path="$release_repo_root/Sources/Rusifikator/Resources/Rusifikator-Info.plist"

# Version the owner sees. Equal to the canonical version.
display_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist_path")
# Calendar version YY.M.D.N the update channel compares, for example 26.11.22.1.
canonical_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$info_plist_path")
release_tag="v$canonical_version"

feed_url=$("$plist_buddy" -c "Print :SUFeedURL" "$info_plist_path")
public_ed_key=$("$plist_buddy" -c "Print :SUPublicEDKey" "$info_plist_path")

release_repository="xonika9/rusifikator-macos"
release_project_url="https://github.com/$release_repository"
download_url_prefix="$release_project_url/releases/download/$release_tag/"

app_path="$release_repo_root/dist/Rusifikator.app"
release_dir="$release_repo_root/dist/release"
dmg_name="Rusifikator-$canonical_version.dmg"
dmg_path="$release_dir/$dmg_name"
appcast_path="$release_dir/appcast.xml"
checksums_path="$release_dir/SHA256SUMS"
release_notes_path="$release_dir/RELEASE_NOTES.md"
sparkle_notes_path="$release_dir/Rusifikator-$canonical_version.md"

sparkle_tools="$release_repo_root/.build/artifacts/sparkle/Sparkle/bin"

require_sparkle_tools() {
  [[ -x "$sparkle_tools/generate_appcast" ]] || {
    print -u2 "Sparkle tools are missing. Run 'swift build' first."
    exit 1
  }
}

require_calendar_version() {
  [[ "$canonical_version" =~ '^([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)\.([1-9][0-9]*)$' ]] || {
    print -u2 "CFBundleVersion must be a YY.M.D.N version, got: $canonical_version"
    exit 1
  }
  release_date=$(printf '20%s-%02d-%02d' "${(@)match[1,3]}")
  # BSD date normalises an impossible date instead of rejecting it.
  [[ "$(date -j -f '%Y-%m-%d' "$release_date" '+%Y-%m-%d' 2>/dev/null)" == "$release_date" ]] || {
    print -u2 "CFBundleVersion does not carry a valid date: $canonical_version"
    exit 1
  }
}

# Prints the release notes for the current calendar version. The heading is
# matched literally as a whole line, must appear exactly once and must carry
# the date encoded in the version. The section ends at the next level-2 heading.
extract_release_notes() {
  local changelog_path="$release_repo_root/CHANGELOG.md"
  [[ -f "$changelog_path" ]] || {
    print -u2 "CHANGELOG.md is missing"
    return 1
  }
  local heading="## $canonical_version — $release_date"
  local notes
  notes=$(awk -v version="$canonical_version" -v heading="$heading" '
    BEGIN { prefix = "## " version }
    {
      lines[NR] = $0
      if (substr($0, 1, length(prefix)) == prefix &&
          (length($0) == length(prefix) || substr($0, length(prefix) + 1, 1) == " ")) {
        count++
        if (count == 1) start = NR
      }
    }
    END {
      if (count == 0) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      if (count > 1) {
        printf "CHANGELOG.md has duplicate sections for %s\n", version > "/dev/stderr"
        exit 1
      }
      if (lines[start] != heading) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      for (i = start + 1; i <= NR; i++) {
        if (lines[i] ~ /^## /) break
        print lines[i]
      }
    }
  ' "$changelog_path") || return 1
  [[ -n "${notes//[[:space:]]/}" ]] || {
    print -u2 "CHANGELOG.md section for $canonical_version is empty"
    return 1
  }
  print -r -- "$notes"
}
