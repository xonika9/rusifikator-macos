#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
# Sourced before the argument is read: the shared facts also define app_path,
# and here the path under test comes first.
source "${0:A:h}/release-metadata.sh"
app_path=${1:-"$repo_root/dist/Rusifikator.app"}
app_path=${app_path:A}
info_plist="$app_path/Contents/Info.plist"
executable="$app_path/Contents/MacOS/Rusifikator"
prompt="$app_path/Contents/Resources/SystemPrompt.txt"
icon="$app_path/Contents/Resources/Rusifikator.icns"
plist_buddy=/usr/libexec/PlistBuddy
smoke_pids=()

fail() {
  print -u2 "$1"
  exit 1
}

read_plist_value() {
  plutil -extract "$2" raw -expect "$3" -o - "$1"
}

bundle_processes() {
  ps -axww -o pid=,command= | awk -v executable="$executable" '$2 == executable { print $1 }'
}

# Any copy of the application, wherever it was installed from. Only one may own
# a user session, so a copy that is already running would make the copy under
# test exit on purpose and look like a crash.
foreign_instances() {
  ps -axww -o pid=,command= \
    | awk -v executable="$executable" \
      '$2 ~ /Rusifikator\.app\/Contents\/MacOS\/Rusifikator$/ && $2 != executable { print $1 " " $2 }'
}

contains_pid() {
  local target=$1
  shift
  local pid
  for pid in "$@"; do
    [[ "$pid" == "$target" ]] && return 0
  done
  return 1
}

is_smoke_process() {
  local target=$1
  local pid
  for pid in "${(@f)$(bundle_processes)}"; do
    [[ "$pid" == "$target" ]] && return 0
  done
  return 1
}

has_running_smoke_process() {
  local pid
  for pid in "${smoke_pids[@]}"; do
    is_smoke_process "$pid" && return 0
  done
  return 1
}

cleanup_smoke_processes() {
  local pid deadline
  for pid in "${smoke_pids[@]}"; do
    is_smoke_process "$pid" || continue
    kill -TERM "$pid" 2>/dev/null || true
  done

  deadline=$((SECONDS + 5))
  while (( SECONDS < deadline )); do
    has_running_smoke_process || return
    sleep 0.1
  done

  for pid in "${smoke_pids[@]}"; do
    is_smoke_process "$pid" && kill -KILL "$pid" 2>/dev/null || true
  done
}

trap cleanup_smoke_processes EXIT INT TERM

[[ -d "$app_path" ]] || {
  print -u2 "Application bundle is missing: $app_path"
  exit 1
}
[[ -x "$executable" ]] || {
  print -u2 "Application executable is not executable: $executable"
  exit 1
}

plutil -lint "$info_plist"
[[ "$("$plist_buddy" -c "Print :CFBundleIdentifier" "$info_plist")" == "dev.gotacat.Rusifikator" ]]
[[ "$("$plist_buddy" -c "Print :CFBundleDisplayName" "$info_plist")" == "Русификатор" ]]
[[ "$("$plist_buddy" -c "Print :LSUIElement" "$info_plist")" == "true" ]]
[[ "$("$plist_buddy" -c "Print :LSMinimumSystemVersion" "$info_plist")" == "26.0" ]]
[[ "$("$plist_buddy" -c "Print :CFBundleIconFile" "$info_plist")" == "Rusifikator.icns" ]]

packaged_feed_url=$(read_plist_value "$info_plist" SUFeedURL string) \
  || fail "Packaged Info.plist is missing string SUFeedURL"
[[ "$packaged_feed_url" == https://* ]] \
  || fail "SUFeedURL must be served over HTTPS: $packaged_feed_url"
[[ "$packaged_feed_url" == "$feed_url" ]] \
  || fail "SUFeedURL does not match Rusifikator-Info.plist: $packaged_feed_url"

packaged_public_key=$(read_plist_value "$info_plist" SUPublicEDKey string) \
  || fail "Packaged Info.plist is missing string SUPublicEDKey"
[[ "$packaged_public_key" =~ '^[A-Za-z0-9+/]{43}=$' ]] \
  || fail "SUPublicEDKey must be a 32-byte base64 Ed25519 public key"
key_byte_count=$(print -rn -- "$packaged_public_key" | base64 -D 2>/dev/null | wc -c) \
  || fail "SUPublicEDKey is not valid base64"
key_byte_count=${key_byte_count//[[:space:]]/}
[[ "$key_byte_count" == "32" ]] \
  || fail "SUPublicEDKey must decode to exactly 32 bytes, got $key_byte_count"
[[ "$packaged_public_key" == "$public_ed_key" ]] \
  || fail "SUPublicEDKey does not match Rusifikator-Info.plist"

source_auto_checks=$(read_plist_value "$info_plist_path" SUEnableAutomaticChecks bool) \
  || fail "Source Info.plist is missing boolean SUEnableAutomaticChecks"
[[ "$source_auto_checks" == "true" ]] \
  || fail "Source Info.plist must enable SUEnableAutomaticChecks"
packaged_auto_checks=$(read_plist_value "$info_plist" SUEnableAutomaticChecks bool) \
  || fail "Packaged Info.plist is missing boolean SUEnableAutomaticChecks"
[[ "$packaged_auto_checks" == "true" ]] \
  || fail "SUEnableAutomaticChecks must be true so automatic update checks stay enabled"
[[ "$packaged_auto_checks" == "$source_auto_checks" ]] \
  || fail "SUEnableAutomaticChecks does not match Rusifikator-Info.plist"

source_auto_update=$(read_plist_value "$info_plist_path" SUAutomaticallyUpdate bool) \
  || fail "Source Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$source_auto_update" == "false" ]] \
  || fail "Source Info.plist must disable SUAutomaticallyUpdate so the user confirms installation"
packaged_auto_update=$(read_plist_value "$info_plist" SUAutomaticallyUpdate bool) \
  || fail "Packaged Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$packaged_auto_update" == "false" ]] \
  || fail "SUAutomaticallyUpdate must be false so the user confirms installation"
[[ "$packaged_auto_update" == "$source_auto_update" ]] \
  || fail "SUAutomaticallyUpdate does not match Rusifikator-Info.plist"

source_check_interval=$(read_plist_value "$info_plist_path" SUScheduledCheckInterval integer) \
  || fail "Source Info.plist is missing integer SUScheduledCheckInterval"
[[ "$source_check_interval" =~ '^[0-9]+$' && "$source_check_interval" -gt 0 ]] \
  || fail "Source Info.plist SUScheduledCheckInterval must be a positive integer: $source_check_interval"
packaged_check_interval=$(read_plist_value "$info_plist" SUScheduledCheckInterval integer) \
  || fail "Packaged Info.plist is missing integer SUScheduledCheckInterval"
[[ "$packaged_check_interval" =~ '^[0-9]+$' ]] \
  || fail "SUScheduledCheckInterval must be a positive integer: $packaged_check_interval"
(( packaged_check_interval > 0 )) \
  || fail "SUScheduledCheckInterval must be a positive integer: $packaged_check_interval"
[[ "$packaged_check_interval" == "$source_check_interval" ]] \
  || fail "SUScheduledCheckInterval does not match Rusifikator-Info.plist: $packaged_check_interval"

[[ "$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist")" == "$display_version" ]]
[[ "$("$plist_buddy" -c "Print :CFBundleVersion" "$info_plist")" == "$canonical_version" ]]

# The shipped bundle must not contain private maintainer tooling or
# develop-time Sparkle headers.
while IFS= read -r -d '' entry; do
  [[ "$entry" == "$app_path" ]] && continue
  relative=${entry#"$app_path"/}
  for component in "${(s:/:)relative}"; do
    case "$component" in
      .claude|.agents|.git|SKILL.md|AGENTS.md|CLAUDE.md)
        fail "Bundle contains private file: $relative" ;;
    esac
  done
  case "/$relative/" in
    */Headers/*|*/PrivateHeaders/*|*/Modules/*)
      fail "Bundle contains Sparkle header material: $relative" ;;
  esac
  case "$relative" in
    *.h|*.modulemap|*.swiftmodule|*.swiftinterface)
      fail "Bundle contains Sparkle header material: $relative" ;;
  esac
done < <(find "$app_path" -print0)

# Contents/Resources must contain exactly the executable target's resources
# declared in Package.swift.
package_swift="$repo_root/Package.swift"
[[ -f "$package_swift" ]] || fail "Package.swift is missing: $package_swift"
resources_block=$(awk '
  /\.executableTarget\(/ { in_target = 1 }
  in_target && /resources:[[:space:]]*\[/ { in_resources = 1; next }
  in_resources {
    if ($0 ~ /\]/) { exit }
    print
  }
' "$package_swift")
resource_declarations=$(print -r -- "$resources_block" \
  | grep -oE '\.(copy|process)\("[^"]+"\)' || true)
[[ -n "$resource_declarations" ]] \
  || fail "Package.swift executableTarget declares no readable resources"
expected_resources=()
while IFS= read -r declaration; do
  [[ -n "$declaration" ]] || continue
  resource_path=${declaration#*\"}
  resource_path=${resource_path%\"*}
  expected_resources+=("${resource_path:t}")
done <<< "$resource_declarations"
resources_dir="$app_path/Contents/Resources"
[[ -d "$resources_dir" ]] \
  || fail "Application resources directory is missing: $resources_dir"
for resource_name in "${expected_resources[@]}"; do
  [[ -e "$resources_dir/$resource_name" ]] \
    || fail "Bundle resources do not match Package.swift: missing $resource_name"
done
while IFS= read -r -d '' entry; do
  resource_name=${entry:t}
  (( ${expected_resources[(Ie)$resource_name]} > 0 )) \
    || fail "Bundle resources do not match Package.swift: unexpected $resource_name"
done < <(find "$resources_dir" -mindepth 1 -maxdepth 1 -print0)

sparkle_framework="$app_path/Contents/Frameworks/Sparkle.framework"
[[ -d "$sparkle_framework" ]] \
  || fail "Sparkle.framework is missing from the bundle: $sparkle_framework"

# Framework symlinks must remain relative links to entries inside the bundle.
canonical_app_path=$(cd -P "$app_path" && pwd -P)
while IFS= read -r -d '' link; do
  relative=${link#"$app_path"/}
  target=$(readlink "$link")
  [[ "$target" != /* ]] \
    || fail "Bundle symlink must be relative: $relative -> $target"
  [[ -e "$link" ]] \
    || fail "Bundle symlink is broken: $relative -> $target"
  resolved=${link:A}
  [[ "$resolved" == "${canonical_app_path%/}"/* ]] \
    || fail "Bundle symlink escapes the bundle: $relative -> $target"
done < <(find "$app_path" -type l -print0)

# The application is Apple Silicon only; every Mach-O binary in the bundle,
# including nested helpers, must carry only the arm64 slice.
executable_architectures=$(lipo -archs "$executable" 2>/dev/null) \
  || fail "Application executable is not a Mach-O binary: $executable"
[[ "$executable_architectures" == "arm64" ]] \
  || fail "Application executable must be arm64 only, got: $executable_architectures"
while IFS= read -r -d '' binary; do
  architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
  [[ -n "$architectures" ]] || continue
  [[ "$architectures" == "arm64" ]] \
    || fail "Bundle binary must be arm64 only: ${binary#"$app_path"/} ($architectures)"
done < <(find "$app_path" -type f -print0)

cmp "$repo_root/Tests/Fixtures/ExpectedSystemPrompt.txt" "$prompt"
[[ -s "$icon" ]]
codesign --verify --deep --strict --verbose=2 "$app_path"

if [[ "${RUSIFIKATOR_SMOKE_STATIC_ONLY:-0}" == "1" ]]; then
  print "Static checks passed: $app_path"
  exit 0
fi

running_elsewhere=$(foreign_instances)
[[ -z "$running_elsewhere" ]] || {
  print -u2 "Another copy of Русификатор is running and owns this session:"
  print -u2 "$running_elsewhere"
  print -u2 "Quit it before running the smoke test."
  exit 1
}

before_pids=("${(@f)$(bundle_processes)}")
open -gj -n "$app_path"

deadline=$((SECONDS + 10))
while (( SECONDS < deadline )); do
  for pid in "${(@f)$(bundle_processes)}"; do
    if ! contains_pid "$pid" "${before_pids[@]}"; then
      smoke_pids+=("$pid")
    fi
  done

  (( ${#smoke_pids[@]} > 0 )) && break
  sleep 0.1
done

(( ${#smoke_pids[@]} > 0 )) || {
  print -u2 "Application did not start within 10 seconds: $app_path"
  exit 1
}

sleep 1
for pid in "${smoke_pids[@]}"; do
  is_smoke_process "$pid" || {
    print -u2 "Application exited during smoke test: $app_path"
    exit 1
  }
done

(( ${#smoke_pids[@]} == 1 )) || {
  print -u2 "Expected exactly one running instance, found ${#smoke_pids[@]}"
  exit 1
}
primary_pid=${smoke_pids[1]}

# A second copy must hand the session back to the running one and exit before
# it can add another menu bar icon.
open -gj -n "$app_path"
sleep 3

running=("${(@f)$(bundle_processes)}")
running=("${(@)running:#}")
(( ${#running[@]} == 1 )) || {
  print -u2 "A second instance stayed alive: ${running[*]}"
  exit 1
}
[[ "${running[1]}" == "$primary_pid" ]] || {
  print -u2 "The original instance was replaced: ${running[1]} != $primary_pid"
  exit 1
}

print "Smoke test passed: $app_path"
