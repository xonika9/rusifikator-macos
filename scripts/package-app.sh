#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
cd "$repo_root"

swift build -c release
bin_path=$(swift build -c release --show-bin-path)
executable_path="$bin_path/Rusifikator"
sparkle_framework_path="$bin_path/Sparkle.framework"
info_plist_path="$repo_root/Sources/Rusifikator/Resources/Rusifikator-Info.plist"
app_path="$repo_root/dist/Rusifikator.app"
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/rusifikator-package.XXXXXX")
staging_app="$staging_root/Rusifikator.app"

cleanup() {
  rm -rf "$staging_root"
}
trap cleanup EXIT

[[ -x "$executable_path" ]] || {
  print -u2 "Release executable is missing: $executable_path"
  exit 1
}
[[ -d "$sparkle_framework_path" ]] || {
  print -u2 "Sparkle.framework is missing: $sparkle_framework_path"
  exit 1
}
install -d "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources" \
  "$staging_app/Contents/Frameworks"
ditto "$sparkle_framework_path" "$staging_app/Contents/Frameworks/Sparkle.framework"
install -m 755 "$executable_path" "$staging_app/Contents/MacOS/Rusifikator"
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"
app_architectures=$(lipo -archs "$staging_app/Contents/MacOS/Rusifikator")
if [[ "$app_architectures" != *" "* ]]; then
  while IFS= read -r -d '' binary; do
    binary_architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
    [[ "$binary_architectures" == *" "* ]] || continue
    [[ "$binary_architectures" == *"$app_architectures"* ]] || {
      print -u2 "No $app_architectures slice in $binary"
      exit 1
    }
    lipo "$binary" -thin "$app_architectures" -output "$binary.thin"
    install -m 755 "$binary.thin" "$binary"
    rm -f "$binary.thin"
  done < <(find "$staged_sparkle" -type f -print0)
fi
rm -rf "$staged_sparkle/Versions/B/Headers" \
  "$staged_sparkle/Versions/B/PrivateHeaders" \
  "$staged_sparkle/Versions/B/Modules"
rm -f "$staged_sparkle/Headers" "$staged_sparkle/PrivateHeaders" \
  "$staged_sparkle/Modules"
strip -x "$staging_app/Contents/MacOS/Rusifikator"
install -m 644 "$info_plist_path" "$staging_app/Contents/Info.plist"
install -m 644 \
  "$repo_root/Sources/Rusifikator/Resources/SystemPrompt.txt" \
  "$staging_app/Contents/Resources/SystemPrompt.txt"
install -m 644 \
  "$repo_root/Sources/Rusifikator/Resources/Rusifikator.icns" \
  "$staging_app/Contents/Resources/Rusifikator.icns"

plutil -lint "$staging_app/Contents/Info.plist"

# Sign inner-to-outer and never pass --deep (TN3127): deep signing strips
# Sparkle/Autoupdate's entitlements and helpers' hardened runtime flag.
sparkle_xpc_downloader="$staged_sparkle/Versions/B/XPCServices/Downloader.xpc"
sparkle_xpc_installer="$staged_sparkle/Versions/B/XPCServices/Installer.xpc"
sparkle_updater="$staged_sparkle/Versions/B/Updater.app"
sparkle_autoupdate="$staged_sparkle/Versions/B/Autoupdate"
for helper in "$sparkle_xpc_downloader" "$sparkle_xpc_installer" "$sparkle_updater"; do
  [[ -d "$helper" ]] || {
    print -u2 "Sparkle helper is missing: $helper"
    exit 1
  }
done
[[ -f "$sparkle_autoupdate" ]] || {
  print -u2 "Sparkle helper is missing: $sparkle_autoupdate"
  exit 1
}

sign_identity=${RUSIFIKATOR_SIGN_IDENTITY:--}
if [[ "$sign_identity" == "Developer ID Application:"* ]]; then
  helper_sign_flags=(--force --sign "$sign_identity" --timestamp --options runtime)
  outer_sign_flags=(--force --sign "$sign_identity" --timestamp --options runtime)
else
  helper_sign_flags=(--force --sign "$sign_identity" --timestamp=none --options runtime)
  outer_sign_flags=(--force --sign "$sign_identity" --timestamp=none)
fi

codesign "${helper_sign_flags[@]}" "$sparkle_xpc_downloader"
codesign "${helper_sign_flags[@]}" "$sparkle_xpc_installer"
codesign "${helper_sign_flags[@]}" "$sparkle_updater"
codesign "${helper_sign_flags[@]}" --preserve-metadata=entitlements "$sparkle_autoupdate"
codesign "${outer_sign_flags[@]}" "$staged_sparkle"
codesign "${outer_sign_flags[@]}" "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"
RUSIFIKATOR_SMOKE_STATIC_ONLY=1 "$repo_root/scripts/smoke-test-app.sh" "$staging_app"

install -d "$repo_root/dist"
rm -rf "$app_path"
mv "$staging_app" "$app_path"

print "Packaged $app_path"
