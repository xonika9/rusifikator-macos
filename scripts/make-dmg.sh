#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

[[ -d "$app_path" ]] || {
  print -u2 "Application bundle is missing. Run scripts/package-app.sh first."
  exit 1
}

staging_root=$(mktemp -d "${TMPDIR:-/tmp}/rusifikator-dmg.XXXXXX")
temp_dir=""
cleanup() {
  local exit_status=$?
  trap '' INT TERM HUP
  if [[ -n "$temp_dir" ]]; then
    rm -rf "$temp_dir"
  fi
  if [[ -n "$staging_root" ]]; then
    rm -rf "$staging_root"
  fi
  exit "$exit_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

ditto "$app_path" "$staging_root/Rusifikator.app"
ln -s /Applications "$staging_root/Applications"

install -d "$release_dir"
temp_dir=$(mktemp -d "$release_dir/.rusifikator-dmg.XXXXXX")
temp_dmg="$temp_dir/$dmg_name"
hdiutil create \
  -volname "Русификатор $display_version" \
  -srcfolder "$staging_root" \
  -fs HFS+ \
  -format ULMO \
  -quiet \
  "$temp_dmg"

hdiutil verify -quiet "$temp_dmg"
mv -f "$temp_dmg" "$dmg_path"

print "Built $dmg_path"
