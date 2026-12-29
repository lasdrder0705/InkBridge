#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:-mac}"
out="${LAB_OUTPUT:-$PWD/build}/$target"
app="$out/墨页课件工坊.app"
flags=(-swift-version 5 -parse-as-library)
extra=()
qa=""
case "$target" in
  mac|qa)
    resources="$app/Contents/Resources"
    binary="$app/Contents/MacOS"
    plist="$app/Contents/Info.plist"
    sdk=macosx
    cpu=arm64-apple-macosx14.0
    if [[ "$target" == "qa" ]]; then
      flags+=(-D LAB_QA)
      extra+=(tests/AppTests.swift)
      qa=".qa"
    else
      flags+=(-O)
    fi
    ;;
  ios)
    resources="$app"
    binary="$app"
    plist="$app/Info.plist"
    sdk=iphoneos
    cpu=arm64-apple-ios17.0
    flags+=(-O)
    ;;
  *) echo '构建目标应为 mac、qa 或 ios' >&2; exit 1;;
esac
mkdir -p "$resources" "$binary"
LAB_RESOURCES="$resources" node scripts/bundle.mjs
xcrun --sdk "$sdk" swiftc "${flags[@]}" -target "$cpu" -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
  native/*.swift ${extra[@]+"${extra[@]}"} -o "$binary/InkHTMLLab"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>墨页课件工坊</string>
<key>CFBundleDisplayName</key><string>墨页课件工坊</string>
<key>CFBundleExecutable</key><string>InkHTMLLab</string>
<key>CFBundleIdentifier</key><string>cn.inkbridge.html-lab$qa</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>3</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>CFBundleLocalizations</key><array><string>zh_CN</string></array>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSLocalNetworkUsageDescription</key><string>按您设置的局域网地址查询模型并发送编程请求。</string>
</dict></plist>
PLIST
if [[ "$sdk" == "macosx" ]]; then
  plutil -insert LSMinimumSystemVersion -string 14.0 "$plist"
  plutil -insert NSHighResolutionCapable -bool YES "$plist"
  plutil -insert NSPrincipalClass -string NSApplication "$plist"
  plutil -insert LSApplicationCategoryType -string public.app-category.education "$plist"
  plutil -insert CFBundleIconFile -string InkHTMLLab.icns "$plist"
  swift scripts/Icon.swift "$out/Lab.iconset"
  iconutil -c icns "$out/Lab.iconset" -o "$resources/InkHTMLLab.icns"
  codesign --force --sign - --timestamp=none "$app"
  codesign --verify --strict --deep "$app"
else
  plutil -insert MinimumOSVersion -string 17.0 "$plist"
  plutil -insert UIDeviceFamily -json '[2]' "$plist"
  plutil -insert UIApplicationSceneManifest -json '{"UIApplicationSupportsMultipleScenes":false}' "$plist"
  plutil -insert UISupportedInterfaceOrientations -json '["UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight","UIInterfaceOrientationPortrait","UIInterfaceOrientationPortraitUpsideDown"]' "$plist"
  plutil -insert UILaunchScreen -json '{}' "$plist"
fi
plutil -lint "$plist"
echo "构建完成 $app"
