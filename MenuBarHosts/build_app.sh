#!/usr/bin/env bash
set -euo pipefail

project_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$project_directory"

# Keep caches inside the project, including when building in a restricted workspace.
mkdir -p .build/clang-cache .build/swift-cache
export CLANG_MODULE_CACHE_PATH="$project_directory/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_directory/.build/swift-cache"
build_options=(--disable-sandbox --build-system native --cache-path "$project_directory/.build/shared-cache")
swift build "${build_options[@]}" -c release
binary_directory="$(swift build "${build_options[@]}" -c release --show-bin-path)"

app_bundle="$project_directory/build/Hosts.app"
contents="$app_bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
iconset="$project_directory/build/HostsIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/HostsIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina_size=$((size * 2))
    sips -z "$retina_size" "$retina_size" Assets/HostsIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$contents/Resources/HostsIcon.icns"
swift -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" scripts/generate_status_icon.swift "$contents/Resources/HostsStatusTemplate.pdf"
# Replace executable inodes so a running development instance retains its old
# signed image until it is restarted, rather than overwriting mapped code.
cp "$binary_directory/MenuBarHosts" "$contents/MacOS/.MenuBarHosts.new"
mv -f "$contents/MacOS/.MenuBarHosts.new" "$contents/MacOS/MenuBarHosts"
cp "$binary_directory/HostsWriter" "$contents/Helpers/.HostsWriter.new"
mv -f "$contents/Helpers/.HostsWriter.new" "$contents/Helpers/HostsWriter"

cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>MenuBarHosts</string>
    <key>CFBundleIdentifier</key><string>io.github.anarkh.menubarhosts</string>
    <key>CFBundleName</key><string>Hosts</string>
    <key>CFBundleDisplayName</key><string>Hosts</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>HostsIcon.icns</string>
    <key>CFBundleShortVersionString</key><string>1.0.6</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$contents/Helpers/HostsWriter"
codesign --force --sign - "$app_bundle"
codesign --verify --deep --strict "$app_bundle"
plutil -lint "$contents/Info.plist"
echo "构建完成：$app_bundle"
