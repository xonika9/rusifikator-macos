#!/bin/zsh

set -euo pipefail

guards_only=0
while (( $# > 0 )); do
  case "$1" in
    --guards-only)
      guards_only=1
      shift
      ;;
    *)
      print -u2 "Unknown option: $1"
      print -u2 "Usage: scripts/release-checks.sh [--guards-only]"
      exit 2
      ;;
  esac
done

source "${0:A:h}/release-metadata.sh"

step() {
  print "\n=== $1 ==="
}

step "no secrets in the working tree"
set +e
# Only file names (-l) may leave the scanner so matched secrets never reach terminal logs.
secret_hits=$(git -C "$release_repo_root" grep -lIE --untracked \
  -e '-----BEGIN [A-Z ]*PRIVATE KEY' \
  -e '(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}' \
  -e 'ghp_[A-Za-z0-9_-]{20,}' \
  -e 'github_pat_[A-Za-z0-9_-]{20,}' \
  -- . \
  ':(exclude)docs/research/2026-07-30-transcript-cleaner/interface-prototype.html' 2>/dev/null)
secret_status=$?
set -e
(( secret_status <= 1 )) || {
  print -u2 "The secret scan could not run (exit $secret_status)."
  exit 1
}
[[ -z "$secret_hits" ]] || {
  print -u2 "The working tree contains something that looks like a secret:"
  print -u2 "$secret_hits"
  exit 1
}
print "no key or token patterns found"

step "release script tests"
(cd "$release_repo_root" && python3 scripts/test-release-scripts.py)

step "system prompt"
"$release_repo_root/scripts/test-system-prompt.sh"

if (( guards_only )); then
  print "\nRelease guard checks passed"
  exit 0
fi

step "swift build"
(cd "$release_repo_root" && swift build)

step "swift test"
(cd "$release_repo_root" && swift test)

step "version consistency"
require_calendar_version
[[ "$canonical_version" == "$display_version" ]] || {
  print -u2 "CFBundleShortVersionString $display_version and CFBundleVersion $canonical_version disagree"
  exit 1
}
extract_release_notes >/dev/null || exit 1
print "$canonical_version is consistent"

step "package"
"$release_repo_root/scripts/package-app.sh"

step "smoke test"
RUSIFIKATOR_SMOKE_STATIC_ONLY=0 "$release_repo_root/scripts/smoke-test-app.sh" "$app_path"

step "release artifacts"
"$release_repo_root/scripts/build-release-artifacts.sh"

print "\nAll release checks passed for $canonical_version"
