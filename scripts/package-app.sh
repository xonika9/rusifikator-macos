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
# ditto keeps the framework's symlinks and sealed resources intact; a copy that
# follows symlinks breaks its code signature.
ditto "$sparkle_framework_path" "$staging_app/Contents/Frameworks/Sparkle.framework"
install -m 755 "$executable_path" "$staging_app/Contents/MacOS/Rusifikator"
# Sparkle is distributed as universal binaries while this application is built
# for one architecture (README: Apple Silicon, arm64). Keep only the slice the
# application can load, so the update machinery carries no foreign code. The
# bundle is re-signed below, and the packaging guard compares the framework's
# external symbols with a frozen snapshot.
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"
app_architectures=$(lipo -archs "$staging_app/Contents/MacOS/Rusifikator")
if [[ "$app_architectures" != *" "* ]]; then
  while IFS= read -r -d '' binary; do
    binary_architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
    # Only fat binaries need work; a thin binary is already at its final size.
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
# Headers and module maps are develop-time material for code that links against
# Sparkle. This bundle is the finished application, which links against the
# build artifacts rather than this copy, so the shipped framework does not need
# them. The symlinks point at the removed versioned directories.
rm -rf "$staged_sparkle/Versions/B/Headers" \
  "$staged_sparkle/Versions/B/PrivateHeaders" \
  "$staged_sparkle/Versions/B/Modules"
rm -f "$staged_sparkle/Headers" "$staged_sparkle/PrivateHeaders" \
  "$staged_sparkle/Modules"
# The release build keeps every local symbol in the symbol table, which nothing
# reads at run time. Debugging information is not part of the shipped bundle, so
# removing local symbols shrinks the executable without touching exported names,
# Swift metadata, or the sections the runtime loads. External symbols are
# compared against a frozen snapshot by the packaging guard.
strip -x "$staging_app/Contents/MacOS/Rusifikator"
install -m 644 "$info_plist_path" "$staging_app/Contents/Info.plist"
install -m 644 \
  "$repo_root/Sources/Rusifikator/Resources/SystemPrompt.txt" \
  "$staging_app/Contents/Resources/SystemPrompt.txt"
install -m 644 \
  "$repo_root/Sources/Rusifikator/Resources/Rusifikator.icns" \
  "$staging_app/Contents/Resources/Rusifikator.icns"

plutil -lint "$staging_app/Contents/Info.plist"
codesign --force --deep --sign - --timestamp=none "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"
RUSIFIKATOR_SMOKE_STATIC_ONLY=1 "$repo_root/scripts/smoke-test-app.sh" "$staging_app"

install -d "$repo_root/dist"
rm -rf "$app_path"
mv "$staging_app" "$app_path"

print "Packaged $app_path"
