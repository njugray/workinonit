#!/bin/zsh
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
destination="${1:-$HOME/Applications/WorkinOnIt.app}"

# Preserve environment overrides before loading defaults from version.env
_env_app_version="${APP_VERSION-}"
_env_app_build="${APP_BUILD-}"
_env_bundle_id="${BUNDLE_ID-}"
_env_sparkle_feed_url="${SPARKLE_FEED_URL-}"
_env_sparkle_public_ed_key="${SPARKLE_PUBLIC_ED_KEY-}"

if [[ -f "$repo_root/version.env" ]]; then
    source "$repo_root/version.env"
fi

[[ -n "$_env_app_version" ]] && APP_VERSION="$_env_app_version"
[[ -n "$_env_app_build" ]] && APP_BUILD="$_env_app_build"
[[ -n "$_env_bundle_id" ]] && BUNDLE_ID="$_env_bundle_id"
[[ -n "$_env_sparkle_feed_url" ]] && SPARKLE_FEED_URL="$_env_sparkle_feed_url"
[[ -n "$_env_sparkle_public_ed_key" ]] && SPARKLE_PUBLIC_ED_KEY="$_env_sparkle_public_ed_key"

APP_VERSION="${APP_VERSION:-0.5.0}"
APP_BUILD="${APP_BUILD:-1}"
BUNDLE_ID="${BUNDLE_ID:-io.github.njugray.workinonit}"
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://github.com/njugray/workinonit/releases/latest/download/appcast.xml}"
SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
INCLUDE_PERF_DIAGNOSTICS="${INCLUDE_PERF_DIAGNOSTICS:-1}"

destination_parent="$(dirname -- "$destination")"
mkdir -p -- "$destination_parent"

build_dir="$(mktemp -d "$destination_parent/.workinonit-build.XXXXXX")"
trap 'rm -rf -- "$build_dir"' EXIT

bundle="$build_dir/WorkinOnIt.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$bundle/Contents/Frameworks"

swift_build_flags=()
if [[ "$INCLUDE_PERF_DIAGNOSTICS" == "1" ]]; then
    swift_build_flags+=(-Xswiftc -DENABLE_PERF_DIAGNOSTICS)
fi

xcrun swift build -c release "${swift_build_flags[@]}" --package-path "$repo_root"
bin_dir="$(xcrun swift build -c release "${swift_build_flags[@]}" --show-bin-path --package-path "$repo_root")"

cp "$bin_dir/WorkinOnIt" "$bundle/Contents/MacOS/WorkinOnIt"
/usr/bin/strip -x "$bundle/Contents/MacOS/WorkinOnIt"

# Precompile Metal shader library + retain .metal source fallback + bundle textures
xcrun -sdk macosx metal -c -O2 -mmacosx-version-min=14.0 \
    "$repo_root/Sources/WorkinOnItApp/Metal/HeliosShaders.metal" \
    -o "$build_dir/HeliosShaders.air"
xcrun -sdk macosx metallib "$build_dir/HeliosShaders.air" \
    -o "$bundle/Contents/Resources/HeliosShaders.metallib"
cp "$repo_root/Sources/WorkinOnItApp/Metal/HeliosShaders.metal" "$bundle/Contents/Resources/HeliosShaders.metal"
/usr/bin/ditto "$repo_root/Resources/HeliosTextures" "$bundle/Contents/Resources/HeliosTextures"

# Build lean lossless Retina macOS AppIcon.icns (up to 256pt@2x = 512x512, avoiding redundant 1024px/duplicate bloat)
icon_source="$repo_root/Resources/AppIcon/AppIcon-1024.png"
icon_plist=""
if [[ -f "$icon_source" ]]; then
    iconset_dir="$build_dir/AppIcon.iconset"
    mkdir -p "$iconset_dir"
    /usr/bin/sips -z 16 16     "$icon_source" --out "$iconset_dir/icon_16x16.png"      >/dev/null
    /usr/bin/sips -z 32 32     "$icon_source" --out "$iconset_dir/icon_16x16@2x.png"   >/dev/null
    /usr/bin/sips -z 32 32     "$icon_source" --out "$iconset_dir/icon_32x32.png"      >/dev/null
    /usr/bin/sips -z 64 64     "$icon_source" --out "$iconset_dir/icon_32x32@2x.png"   >/dev/null
    /usr/bin/sips -z 128 128   "$icon_source" --out "$iconset_dir/icon_128x128.png"    >/dev/null
    /usr/bin/sips -z 256 256   "$icon_source" --out "$iconset_dir/icon_128x128@2x.png" >/dev/null
    /usr/bin/sips -z 256 256   "$icon_source" --out "$iconset_dir/icon_256x256.png"    >/dev/null
    /usr/bin/sips -z 512 512   "$icon_source" --out "$iconset_dir/icon_256x256@2x.png" >/dev/null
    /usr/bin/iconutil -c icns "$iconset_dir" -o "$bundle/Contents/Resources/AppIcon.icns"
    icon_plist="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
fi

# Locate and embed Sparkle.framework while preserving symlinks
sparkle_framework=""
if [[ -d "$bin_dir/Sparkle.framework" ]]; then
    sparkle_framework="$bin_dir/Sparkle.framework"
else
    sparkle_framework="$(find "$repo_root/.build/artifacts" -type d -name "Sparkle.framework" -path "*macos*" | head -n 1 || true)"
fi
if [[ -z "$sparkle_framework" || ! -d "$sparkle_framework" ]]; then
    print -u2 "Error: Could not locate Sparkle.framework in SwiftPM build artifacts."
    exit 1
fi
/usr/bin/ditto "$sparkle_framework" "$bundle/Contents/Frameworks/Sparkle.framework"

sparkle_key_plist=""
if [[ -n "$SPARKLE_PUBLIC_ED_KEY" ]]; then
    sparkle_key_plist="    <key>SUPublicEDKey</key>
    <string>${SPARKLE_PUBLIC_ED_KEY}</string>"
fi

cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>workin’ on it</string>
    <key>CFBundleDisplayName</key>
    <string>workin’ on it</string>
    <key>CFBundleExecutable</key>
    <string>WorkinOnIt</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
${icon_plist}
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>SUFeedURL</key>
    <string>${SPARKLE_FEED_URL}</string>
${sparkle_key_plist}
</dict>
</plist>
PLIST

sign_item() {
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        /usr/bin/codesign --force --sign - "$@"
    else
        /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"
    fi
}

# Sign Sparkle nested components inside-out before signing the outer bundle
embedded_sparkle="$bundle/Contents/Frameworks/Sparkle.framework"
sparkle_version_dir="$(cd -- "$embedded_sparkle/Versions/Current" && pwd -P)"

for xpc in \
    "$sparkle_version_dir/XPCServices/Downloader.xpc" \
    "$sparkle_version_dir/XPCServices/Installer.xpc" \
    "$sparkle_version_dir/Updater.app"
do
    if [[ -d "$xpc" ]]; then
        sign_item --preserve-metadata=entitlements "$xpc"
    fi
done

if [[ -f "$sparkle_version_dir/Autoupdate" ]]; then
    sign_item "$sparkle_version_dir/Autoupdate"
fi

sign_item "$embedded_sparkle"
sign_item "$bundle"

/usr/bin/codesign --verify --deep --strict "$bundle"

xcrun swift - "$bundle" "$destination" "$BUNDLE_ID" <<'SWIFT'
import Foundation

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let expectedBundleID = CommandLine.arguments[3]
let allowedBundleIDs: Set<String> = [expectedBundleID, "local.njugray.animation-screen-saver"]
let files = FileManager.default

if files.fileExists(atPath: destination.path) {
    let properties = try destination.resourceValues(forKeys: [.isSymbolicLinkKey])
    guard properties.isSymbolicLink != true,
          let existingID = Bundle(url: destination)?.bundleIdentifier,
          allowedBundleIDs.contains(existingID)
    else {
        fputs("Destination already contains a different item; refusing to overwrite.\n", stderr)
        exit(1)
    }
    _ = try files.replaceItemAt(destination, withItemAt: source)
} else {
    try files.moveItem(at: source, to: destination)
}
SWIFT

/usr/bin/codesign --verify --deep --strict "$destination"
print -r -- "$destination"
