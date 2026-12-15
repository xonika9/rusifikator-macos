#!/bin/zsh

set -euo pipefail
zmodload zsh/system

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
typeset -A smoke_start_tokens

fail() {
  print -u2 "$1"
  exit 1
}

read_plist_value() {
  plutil -extract "$2" raw -expect "$3" -o - "$1"
}

# Ownership comes from the launch itself: the pid is this shell's child and the
# kernel start time protects against a recycled pid during cleanup.
process_start_token() {
  local pid=$1 token
  token=$(ps -p "$pid" -o lstart= 2>/dev/null) || return 1
  token=${token#"${token%%[![:space:]]*}"}
  token=${token%"${token##*[![:space:]]}"}
  [[ -n "$token" ]] || return 1
  print -r -- "$token"
}

process_state() {
  local pid=$1 state
  state=$(ps -p "$pid" -o stat= 2>/dev/null) || return 1
  state=${state#"${state%%[![:space:]]*}"}
  state=${state%"${state##*[![:space:]]}"}
  [[ -n "$state" ]] || return 1
  print -r -- "$state"
}

process_is_present() {
  local pid=$1
  [[ "$pid" == <-> ]] || return 1
  kill -0 "$pid" 2>/dev/null
}

# Prints owned, gone or unclear. Only an owned process may receive a signal.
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
    print unclear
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
  "$executable" >/dev/null 2>&1 &
  pid=$!
  [[ "$pid" == <-> && "$pid" != 0 ]] || {
    print -u2 "Could not start application: $app_path"
    exit 1
  }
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
  local pid deadline
  if (( ${#smoke_pids[@]} == 0 )); then
    return 0
  fi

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
      return 0
    fi
    sleep 0.1
  done

  for pid in "${smoke_pids[@]}"; do
    if [[ "$(process_classification "$pid")" == owned ]]; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  return 0
}

trap cleanup_smoke_processes EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ -d "$app_path" ]] || {
  print -u2 "Application bundle is missing: $app_path"
  exit 1
}
[[ -x "$executable" ]] || {
  print -u2 "Application executable is not executable: $executable"
  exit 1
}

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

instance_lock="$HOME/Library/Application Support/Rusifikator/$bundle_identifier.instance.lock"
if session_is_busy; then
  print -u2 "Another copy of Русификатор already owns this user session (bundle $bundle_identifier)."
  print -u2 "Session lock is held: $instance_lock"
  print -u2 "Quit the running copy before running the smoke test."
  exit 1
fi

launch_instance
primary_pid=$launched_pid
sleep 1
if ! require_owned_running "$primary_pid" "Application exited during smoke test: $app_path"; then
  exit 1
fi
if ! session_is_busy; then
  print -u2 "Application did not claim the user session lock: $instance_lock"
  exit 1
fi

# A second copy must hand the session back to the running one and exit before
# it can add another menu bar icon.
launch_instance
second_pid=$launched_pid
deadline=$((SECONDS + 5))
while true; do
  case "$(process_classification "$second_pid")" in
    owned)
      if (( SECONDS >= deadline )); then
        print -u2 "Second instance did not exit within 5 seconds: $second_pid"
        exit 1
      fi
      sleep 0.1
      ;;
    gone)
      break
      ;;
    *)
      print -u2 "Cannot verify ownership of launched process $second_pid; refusing to signal or continue"
      exit 1
      ;;
  esac
done

if wait "$second_pid"; then
  second_status=0
else
  second_status=$?
fi
if (( second_status != 0 )); then
  print -u2 "Second instance exited with status $second_status: $app_path"
  exit 1
fi
if ! require_owned_running "$primary_pid" "The original instance exited during smoke test: $app_path"; then
  exit 1
fi

print "Smoke test passed: $app_path"
