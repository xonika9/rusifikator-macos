#!/bin/zsh

set -euo pipefail
zmodload zsh/system

source "${0:A:h}/release-metadata.sh"
tested_app_path=${1:-"$app_path"}
tested_app_path=${tested_app_path:A}
info_plist="$tested_app_path/Contents/Info.plist"
executable="$tested_app_path/Contents/MacOS/Rusifikator"
prompt="$tested_app_path/Contents/Resources/SystemPrompt.txt"
icon="$tested_app_path/Contents/Resources/Rusifikator.icns"
smoke_pids=()
typeset -A smoke_start_tokens
smoke_data_dir=
smoke_data_dir_owned=0

fail() {
  print -u2 "$1"
  exit 1
}

read_plist_value() {
  plutil -extract "$2" raw -expect "$3" -o - "$1"
}

ps_field() {
  local pid=$1 field=$2 value
  value=$(ps -p "$pid" -o "$field=" 2>/dev/null) || return 1
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  [[ -n "$value" ]] || return 1
  print -r -- "$value"
}

# Ownership comes from the launch itself: the pid is this shell's child and the
# kernel start time protects against a recycled pid during cleanup.
process_start_token() {
  ps_field "$1" lstart
}

process_state() {
  ps_field "$1" stat
}

process_is_present() {
  local pid=$1
  [[ "$pid" == <-> ]] || return 1
  kill -0 "$pid" 2>/dev/null
}

process_classification() {
  local pid=$1 expected=${smoke_start_tokens[$1]:-} state current
  [[ "$pid" == <-> ]] || {
    print unclear
    return
  }
  state=$(process_state "$pid") || {
    print gone
    return
  }
  [[ "$state" == Z* ]] && {
    print gone
    return
  }
  [[ -n "$expected" ]] || {
    print unclear
    return
  }
  current=$(process_start_token "$pid") || {
    if ! state=$(process_state "$pid") || [[ "$state" == Z* ]]; then
      print gone
    else
      print unclear
    fi
    return
  }
  if [[ "$current" == "$expected" ]]; then
    print owned
  else
    print unclear
  fi
}

require_owned_running() {
  local pid=$1 message=$2
  case "$(process_classification "$pid")" in
    owned)
      return 0
      ;;
    gone)
      print -u2 "$message"
      return 1
      ;;
    *)
      print -u2 "Cannot verify ownership of launched process $pid; refusing to signal or continue"
      return 1
      ;;
  esac
}

launched_pid=
launch_instance() {
  local pid token
  RUSIFIKATOR_DATA_DIR="$smoke_data_dir" "$executable" >/dev/null 2>&1 &
  pid=$!
  [[ "$pid" == <-> && "$pid" != 0 ]] \
    || fail "Could not start application: $tested_app_path"
  smoke_pids+=("$pid")
  if token=$(process_start_token "$pid"); then
    smoke_start_tokens[$pid]="$token"
  fi
  launched_pid=$pid
}

session_is_busy() {
  [[ -e "$instance_lock" ]] || return 1
  local lock_fd
  if zsystem flock -t 0 -f lock_fd "$instance_lock" 2>/dev/null; then
    zsystem flock -u "$lock_fd" 2>/dev/null || true
    return 1
  fi
  return 0
}

cleanup_smoke_processes() {
  local exit_status=$?
  trap '' INT TERM HUP
  local pid deadline
  if (( ${#smoke_pids[@]} > 0 )); then
    for pid in "${smoke_pids[@]}"; do
      case "$(process_classification "$pid")" in
        owned)
          kill -TERM "$pid" 2>/dev/null || true
          ;;
        unclear)
          if process_is_present "$pid"; then
            print -u2 "Refusing to signal process $pid: ownership is unclear"
          fi
          ;;
      esac
    done

    deadline=$((SECONDS + 5))
    while (( SECONDS < deadline )); do
      local -i alive=0
      for pid in "${smoke_pids[@]}"; do
        if [[ "$(process_classification "$pid")" == owned ]]; then
          alive=1
        fi
      done
      if (( alive == 0 )); then
        break
      fi
      sleep 0.1
    done

    for pid in "${smoke_pids[@]}"; do
      if [[ "$(process_classification "$pid")" == owned ]]; then
        kill -KILL "$pid" 2>/dev/null || true
      fi
    done
  fi

  if (( smoke_data_dir_owned )) && [[ -n "$smoke_data_dir" && -d "$smoke_data_dir" ]]; then
    rm -rf "$smoke_data_dir"
  fi
  exit "$exit_status"
}

trap cleanup_smoke_processes EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

[[ -d "$tested_app_path" ]] \
  || fail "Application bundle is missing: $tested_app_path"
[[ -x "$executable" ]] \
  || fail "Application executable is not executable: $executable"

plutil -lint "$info_plist"
bundle_identifier=$("$plist_buddy" -c "Print :CFBundleIdentifier" "$info_plist")
[[ "$bundle_identifier" == "dev.gotacat.Rusifikator" ]]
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

source_auto_update=$(read_plist_value "$info_plist_path" SUAutomaticallyUpdate bool) \
  || fail "Source Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$source_auto_update" == "false" ]] \
  || fail "Source Info.plist must disable SUAutomaticallyUpdate so the user confirms installation"
packaged_auto_update=$(read_plist_value "$info_plist" SUAutomaticallyUpdate bool) \
  || fail "Packaged Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$packaged_auto_update" == "false" ]] \
  || fail "SUAutomaticallyUpdate must be false so the user confirms installation"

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

while IFS= read -r -d '' entry; do
  [[ "$entry" == "$tested_app_path" ]] && continue
  relative=${entry#"$tested_app_path"/}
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
done < <(find "$tested_app_path" -print0)

package_swift="$release_repo_root/Package.swift"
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
resources_dir="$tested_app_path/Contents/Resources"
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

sparkle_framework="$tested_app_path/Contents/Frameworks/Sparkle.framework"
[[ -d "$sparkle_framework" ]] \
  || fail "Sparkle.framework is missing from the bundle: $sparkle_framework"

canonical_app_path=$(cd -P "$tested_app_path" && pwd -P)
while IFS= read -r -d '' link; do
  relative=${link#"$tested_app_path"/}
  target=$(readlink "$link")
  [[ "$target" != /* ]] \
    || fail "Bundle symlink must be relative: $relative -> $target"
  [[ -e "$link" ]] \
    || fail "Bundle symlink is broken: $relative -> $target"
  resolved=${link:A}
  [[ "$resolved" == "${canonical_app_path%/}"/* ]] \
    || fail "Bundle symlink escapes the bundle: $relative -> $target"
done < <(find "$tested_app_path" -type l -print0)

executable_architectures=$(lipo -archs "$executable" 2>/dev/null) \
  || fail "Application executable is not a Mach-O binary: $executable"
[[ "$executable_architectures" == "arm64" ]] \
  || fail "Application executable must be arm64 only, got: $executable_architectures"
while IFS= read -r -d '' binary; do
  architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
  [[ -n "$architectures" ]] || continue
  [[ "$architectures" == "arm64" ]] \
    || fail "Bundle binary must be arm64 only: ${binary#"$tested_app_path"/} ($architectures)"
done < <(find "$tested_app_path" -type f -print0)

cmp "$release_repo_root/Tests/Fixtures/ExpectedSystemPrompt.txt" "$prompt"
[[ -s "$icon" ]]
codesign --verify --deep --strict --verbose=2 "$tested_app_path"

if [[ "${RUSIFIKATOR_SMOKE_STATIC_ONLY:-0}" == "1" ]]; then
  print "Static checks passed: $tested_app_path"
  exit 0
fi

if [[ -n "${RUSIFIKATOR_DATA_DIR:-}" ]]; then
  smoke_data_dir=$RUSIFIKATOR_DATA_DIR
  while [[ "$smoke_data_dir" == */ && "$smoke_data_dir" != "/" ]]; do
    smoke_data_dir=${smoke_data_dir%/}
  done
  [[ "$smoke_data_dir" == /* && "$smoke_data_dir" != "/" && "${smoke_data_dir:A}" != "/" ]] \
    || fail "RUSIFIKATOR_DATA_DIR must be an absolute non-root path: $RUSIFIKATOR_DATA_DIR"
  smoke_data_dir_owned=0
else
  smoke_tmp_base=${TMPDIR:-/tmp}
  smoke_tmp_base=${smoke_tmp_base%/}
  smoke_data_dir=$(mktemp -d "${smoke_tmp_base:-/tmp}/rusifikator-smoke.XXXXXX") \
    || fail "Could not create temporary RUSIFIKATOR_DATA_DIR"
  smoke_data_dir_owned=1
fi

instance_lock="$smoke_data_dir/$bundle_identifier.instance.lock"
if session_is_busy; then
  print -u2 "Another copy of Русификатор already owns this user session (bundle $bundle_identifier)."
  print -u2 "Session lock is held: $instance_lock"
  print -u2 "Quit the running copy before running the smoke test."
  exit 1
fi

launch_instance
primary_pid=$launched_pid
# Give the launched app a quiet initial second to claim the lock before probing with flock.
sleep 1
claim_deadline=$((SECONDS + 5))
while true; do
  if ! require_owned_running "$primary_pid" "Application exited during smoke test: $tested_app_path"; then
    exit 1
  fi
  if session_is_busy; then
    break
  fi
  if (( SECONDS >= claim_deadline )); then
    fail "Application did not claim the user session lock: $instance_lock"
  fi
  sleep 0.2
done

launch_instance
second_pid=$launched_pid
deadline=$((SECONDS + 5))
while true; do
  case "$(process_classification "$second_pid")" in
    owned)
      if (( SECONDS >= deadline )); then
        fail "Second instance did not exit within 5 seconds: $second_pid"
      fi
      sleep 0.1
      ;;
    gone)
      break
      ;;
    *)
      fail "Cannot verify ownership of launched process $second_pid; refusing to signal or continue"
      ;;
  esac
done

if wait "$second_pid"; then
  second_status=0
else
  second_status=$?
fi
(( second_status == 0 )) \
  || fail "Second instance exited with status $second_status: $tested_app_path"
if ! require_owned_running "$primary_pid" "The original instance exited during smoke test: $tested_app_path"; then
  exit 1
fi

print "Smoke test passed: $tested_app_path"
