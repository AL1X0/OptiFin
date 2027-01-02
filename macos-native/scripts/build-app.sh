#!/usr/bin/env bash
# Compile OptiFin.app (Apple Silicon + Intel), embarque libmpv, signe « ad hoc ».
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
"$root/scripts/fetch-mpv.sh"
version=${OPTIFIN_VERSION:-1.0.0}
build=${OPTIFIN_BUILD:-1}
out=${1:-"$root/build/OptiFin.app"}

swift build -c release --arch arm64 --arch x86_64 --product OptiFin

bin="$root/.build/out/Products/Release/OptiFin"
if [[ ! -x "$bin" ]]; then
  bin="$root/.build/apple/Products/Release/OptiFin"
fi
test -x "$bin"
lipo "$bin" -verify_arch arm64
lipo "$bin" -verify_arch x86_64

rm -rf "$out"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Frameworks" "$out/Contents/Resources"
cp "$bin" "$out/Contents/MacOS/OptiFin"
cp "$root/Vendor/mpv-lib/libmpv.2.dylib" "$out/Contents/Frameworks/libmpv.2.dylib"
cp "$root/Vendor/vulkan/libMoltenVK.dylib" "$out/Contents/Frameworks/libMoltenVK.dylib"
cp "$root/Vendor/vulkan/libvulkan.1.dylib" "$out/Contents/Frameworks/libvulkan.1.dylib"
cp "$root/Vendor/vulkan/libvulkan.1.dylib" "$out/Contents/Frameworks/libvulkan.dylib"
install_name_tool -id "@rpath/libmpv.2.dylib" "$out/Contents/Frameworks/libmpv.2.dylib" || true
install_name_tool -add_rpath "@loader_path" "$out/Contents/Frameworks/libmpv.2.dylib" || true
install_name_tool -id "@rpath/libMoltenVK.dylib" "$out/Contents/Frameworks/libMoltenVK.dylib" || true
install_name_tool -id "@rpath/libvulkan.1.dylib" "$out/Contents/Frameworks/libvulkan.1.dylib" || true
install_name_tool -id "@rpath/libvulkan.dylib" "$out/Contents/Frameworks/libvulkan.dylib" || true
install_name_tool -add_rpath "@executable_path/../Frameworks" "$out/Contents/MacOS/OptiFin" || true
cat > "$out/Contents/Resources/MoltenVK_icd.json" <<'ICD'
{
  "file_format_version": "1.0.0",
  "ICD": {
    "library_path": "../Frameworks/libMoltenVK.dylib",
    "api_version": "1.4.0",
    "is_portability_driver": true
  }
}
ICD

# Icône
iconset="$root/build/AppIcon.iconset"
rm -rf "$iconset"
mkdir -p "$iconset"
src="$root/Resources/Assets.xcassets/AppIcon.appiconset"
cp "$src/app_icon_16.png" "$iconset/icon_16x16.png"
cp "$src/app_icon_32.png" "$iconset/icon_16x16@2x.png"
cp "$src/app_icon_32.png" "$iconset/icon_32x32.png"
cp "$src/app_icon_64.png" "$iconset/icon_32x32@2x.png"
cp "$src/app_icon_128.png" "$iconset/icon_128x128.png"
cp "$src/app_icon_256.png" "$iconset/icon_128x128@2x.png"
cp "$src/app_icon_256.png" "$iconset/icon_256x256.png"
cp "$src/app_icon_512.png" "$iconset/icon_256x256@2x.png"
cp "$src/app_icon_512.png" "$iconset/icon_512x512.png"
cp "$src/app_icon_1024.png" "$iconset/icon_512x512@2x.png"
iconutil -c icns "$iconset" -o "$out/Contents/Resources/AppIcon.icns"

cat > "$out/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>CFBundleExecutable</key><string>OptiFin</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>app.optifin.optifin</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>OptiFin</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${build}</string>
  <key>CFBundleLocalizations</key>
  <array><string>fr</string><string>en</string></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>OptiFin recherche les serveurs Jellyfin présents sur votre réseau local.</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 OptiFin</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSQuitAlwaysKeepsWindows</key><false/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$out"
echo "Construit : $out"
lipo -info "$out/Contents/MacOS/OptiFin"
lipo -info "$out/Contents/Frameworks/libmpv.2.dylib"
