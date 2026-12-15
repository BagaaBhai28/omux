#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
configuration="${1:-debug}"
case "$configuration" in
    debug|release) ;;
    *) printf 'Usage: %s [debug|release]\n' "$0" >&2; exit 2 ;;
esac

mkdir -p .build/module-cache
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"

swift_args=(
    --build-system native
    --cache-path "$PWD/.build/cache"
    --config-path "$PWD/.build/config"
    --security-path "$PWD/.build/security"
    -c "$configuration"
)
if [[ "${OMUX_SWIFTPM_NO_SANDBOX:-0}" == 1 ]]; then
    swift_args+=(--disable-sandbox)
fi
swift build "${swift_args[@]}"
bin_dir="$(swift build "${swift_args[@]}" --show-bin-path)"

output_directory="${OMUX_BUILD_OUTPUT:-$PWD/dist}"
mkdir -p "$output_directory"
output_directory="$(cd "$output_directory" && pwd)"
destination="$output_directory/omux.app"
staging="$(mktemp -d "$output_directory/.omux.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/omux.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" "$app/Contents/Frameworks"
install -m 755 "$bin_dir/omux" "$app/Contents/MacOS/omux"
install -m 755 "$bin_dir/omux-pty" "$app/Contents/Helpers/omux-pty"
install -m 755 "$bin_dir/omuxctl" "$app/Contents/Helpers/omuxctl"
install -m 644 scripts/Info.plist "$app/Contents/Info.plist"
plist="$app/Contents/Info.plist"
if [[ -n "${OMUX_VERSION:-}" ]]; then
    [[ "$OMUX_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    plutil -replace CFBundleShortVersionString -string "$OMUX_VERSION" "$plist"
fi
if [[ -n "${OMUX_BUILD_NUMBER:-}" ]]; then
    [[ "$OMUX_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]
    plutil -replace CFBundleVersion -string "$OMUX_BUILD_NUMBER" "$plist"
fi
install -m 644 scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
if [[ -d "$bin_dir/SwiftTerm_SwiftTerm.bundle" ]]; then
    cp -R "$bin_dir/SwiftTerm_SwiftTerm.bundle" "$app/Contents/Resources/"
fi
install -m 644 Sources/OmuxSessions/Resources/DesignPicker.txt "$app/Contents/Resources/DesignPicker.txt"
install -m 644 Sources/OmuxSessions/Resources/OmnixAccount.json "$app/Contents/Resources/OmnixAccount.json"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
install -m 644 .build/checkouts/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
ditto "$bin_dir/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
if [[ -n "${OMUX_UPDATE_FEED_URL:-}" || -n "${OMUX_UPDATE_PUBLIC_KEY:-}" ]]; then
    : "${OMUX_UPDATE_FEED_URL:?Set the HTTPS Sparkle feed URL}"
    : "${OMUX_UPDATE_PUBLIC_KEY:?Set the Sparkle EdDSA public key}"
    plutil -insert SUFeedURL -string "$OMUX_UPDATE_FEED_URL" "$plist"
    plutil -insert SUPublicEDKey -string "$OMUX_UPDATE_PUBLIC_KEY" "$plist"
    plutil -insert SUEnableAutomaticChecks -bool YES "$plist"
    plutil -insert SUAllowsAutomaticUpdates -bool YES "$plist"
    if [[ "${OMUX_UPDATE_REQUIRE_SIGNED_FEED:-0}" == 1 ]]; then
        plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
        plutil -insert SURequireSignedFeed -bool YES "$plist"
        plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
    fi
fi
signing_identity="${OMUX_CODESIGN_IDENTITY:--}"
signing_args=(--force --sign "$signing_identity")
if [[ "$configuration" == release && "$signing_identity" != - ]]; then
    signing_args+=(--options runtime --timestamp)
fi
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sparkle_version="$sparkle/Versions/Current"
for helper in "$sparkle_version"/XPCServices/*.xpc "$sparkle_version"/Updater.app "$sparkle_version"/Autoupdate; do
    if [[ -e "$helper" ]]; then codesign "${signing_args[@]}" --preserve-metadata=entitlements "$helper"; fi
done
codesign "${signing_args[@]}" "$sparkle"
codesign "${signing_args[@]}" "$app/Contents/Helpers/omux-pty"
codesign "${signing_args[@]}" "$app/Contents/Helpers/omuxctl"
if [[ "${OMUX_EMBEDDED:-0}" == 1 ]]; then
    (cd NetworkHelper && go build -mod=readonly -trimpath -o "$app/Contents/Helpers/omux-network" .)
    codesign "${signing_args[@]}" "$app/Contents/Helpers/omux-network"
fi
codesign "${signing_args[@]}" "$app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
    exit 1
fi
printf '%s\n' "$destination"
