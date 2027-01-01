#!/bin/zsh

set -euo pipefail

release_repo_root=${0:A:h:h}
plist_buddy=/usr/libexec/PlistBuddy
info_plist_path="$release_repo_root/Sources/Rusifikator/Resources/Rusifikator-Info.plist"

display_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist_path")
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
keychain_timeout_seconds=${RUSIFIKATOR_KEYCHAIN_TIMEOUT_SECONDS:-20}

require_sparkle_tools() {
  [[ -x "$sparkle_tools/generate_appcast" ]] || {
    print -u2 "Sparkle tools are missing. Run 'swift build' first."
    exit 1
  }
}

# Exit 124 (timeout), 125 (wrapper/configuration error), and 127 (could not run)
# are reserved for the wrapper so callers can tell them apart from the wrapped
# command itself failing.
run_with_timeout() {
  local seconds=$1
  local label=$2
  shift 2
  local wrapper_error_status=125
  [[ "$seconds" =~ '^[1-9][0-9]*$' ]] || {
    print -u2 "Timeout for $label must be a positive integer number of seconds, got: $seconds"
    return "$wrapper_error_status"
  }
  (( $# > 0 )) || {
    print -u2 "Timed out operation requires a command for $label"
    return "$wrapper_error_status"
  }
  if ! command -v python3 >/dev/null 2>&1; then
    print -u2 "Required tool is missing: python3"
    return "$wrapper_error_status"
  fi
  python3 - "$seconds" "$label" "$@" <<'PY'
import os
import signal
import subprocess
import sys
import time

seconds = int(sys.argv[1])
label = sys.argv[2]
command = sys.argv[3:]

try:
    process = subprocess.Popen(command, start_new_session=True)
except OSError as error:
    print(f"Could not run {label}: {error}", file=sys.stderr)
    sys.exit(127)

def terminate_group():
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        pass
    deadline = time.monotonic() + 2
    while process.poll() is None and time.monotonic() < deadline:
        time.sleep(0.05)
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass

def handle_signal(signum, _frame):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    terminate_group()
    sys.exit(128 + signum)

signal.signal(signal.SIGTERM, handle_signal)
signal.signal(signal.SIGINT, handle_signal)
signal.signal(signal.SIGHUP, handle_signal)

try:
    status = process.wait(timeout=seconds)
except subprocess.TimeoutExpired:
    terminate_group()
    print(
        f"Timed out waiting for {label} after {seconds}s "
        "(macOS Keychain may be waiting for interactive approval)",
        file=sys.stderr,
    )
    sys.exit(124)
except KeyboardInterrupt:
    terminate_group()
    sys.exit(130)

if status < 0:
    sys.exit(128 + (-status))
if status in (124, 125, 127):
    sys.exit(126)
sys.exit(status)
PY
}

require_calendar_version() {
  [[ "$canonical_version" =~ '^([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)\.([1-9][0-9]*)$' ]] || {
    print -u2 "CFBundleVersion must be a YY.M.D.N version, got: $canonical_version"
    exit 1
  }
  release_date=$(printf '20%s-%02d-%02d' "${(@)match[1,3]}")
  # BSD date normalises an impossible date instead of rejecting it.
  [[ "$(/bin/date -j -f '%Y-%m-%d' "$release_date" '+%Y-%m-%d' 2>/dev/null)" == "$release_date" ]] || {
    print -u2 "CFBundleVersion does not carry a valid date: $canonical_version"
    exit 1
  }
  [[ "$canonical_version" == "$display_version" ]] || {
    print -u2 "CFBundleShortVersionString $display_version and CFBundleVersion $canonical_version disagree"
    exit 1
  }
}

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
      if (count > 1) {
        printf "CHANGELOG.md has duplicate sections for %s\n", version > "/dev/stderr"
        exit 1
      }
      if (count == 0 || lines[start] != heading) {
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
