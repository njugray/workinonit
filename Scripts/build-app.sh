#!/bin/zsh
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
destination="${1:-$HOME/Applications/WorkinOnIt.app}"
destination_parent="$(dirname -- "$destination")"
mkdir -p -- "$destination_parent"

build_dir="$(mktemp -d "$destination_parent/.workinonit-build.XXXXXX")"
trap 'rm -rf -- "$build_dir"' EXIT

bundle="$build_dir/WorkinOnIt.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"

xcrun swift build -c release --package-path "$repo_root"
bin_dir="$(xcrun swift build -c release --show-bin-path --package-path "$repo_root")"

cp "$bin_dir/WorkinOnIt" "$bundle/Contents/MacOS/WorkinOnIt"
/usr/bin/ditto "$repo_root/Resources/BuiltInAnimations" "$bundle/Contents/Resources/BuiltInAnimations"

cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>local.njugray.animation-screen-saver</string>
    <key>CFBundleName</key>
    <string>workin’ on it</string>
    <key>CFBundleDisplayName</key>
    <string>workin’ on it</string>
    <key>CFBundleExecutable</key>
    <string>WorkinOnIt</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

xcrun swift - "$bundle" "$destination" <<'SWIFT'
import Foundation

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let files = FileManager.default

if files.fileExists(atPath: destination.path) {
    let properties = try destination.resourceValues(forKeys: [.isSymbolicLinkKey])
    guard properties.isSymbolicLink != true,
          Bundle(url: destination)?.bundleIdentifier == "local.njugray.animation-screen-saver"
    else {
        fputs("Destination already contains a different item; refusing to overwrite.\n", stderr)
        exit(1)
    }
    _ = try files.replaceItemAt(destination, withItemAt: source)
} else {
    try files.moveItem(at: source, to: destination)
}
SWIFT

/usr/bin/codesign --verify --strict "$destination"
print -r -- "$destination"
