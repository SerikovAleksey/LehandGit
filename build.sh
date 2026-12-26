#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/environment.sh

version=1.0.0
build=1
id=app.lehandgit.LehandGit
app=.build/LehandGit.app
ext="$app/Contents/PlugIns/LehandGitFinder.appex"
helper="$app/Contents/Helpers/LehandGitStatus.app"
archs=(${ARCHS:-$host})
if [[ ${1:-} == dmg ]]; then archs=(arm64 x86_64); fi
sign=(--force --sign "${IDENTITY:--}")
if [[ ${IDENTITY:--} != - ]]; then sign+=(--options runtime --timestamp); fi

rm -rf "$app"
mkdir -p "$ext/Contents/MacOS" "$app/Contents/MacOS" "$app/Contents/Resources" \
  "$helper/Contents/MacOS"
swiftc "${flags[@]}" -target "$host-apple-macosx14.0" Tools/Icon.swift -o .build/icon
.build/icon "$app/Contents/Resources/LehandGit.icns"
cp LICENSE "$app/Contents/Resources/"
compile() {
  local output="$1" arch
  shift
  local parts=()
  for arch in "${archs[@]}"; do
    echo "Building ${output##*/} ($arch)"
    local part=".build/${output##*/}-$arch"
    swiftc "${flags[@]}" -target "$arch-apple-macosx14.0" -parse-as-library -O -whole-module-optimization \
      -module-name "${output##*/}" "$@" -o "$part"
    parts+=("$part")
  done
  xcrun lipo -create "${parts[@]}" -output "$output"
}
compile "$app/Contents/MacOS/LehandGit" "${app_sources[@]}"
compile "$ext/Contents/MacOS/LehandGitFinder" -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
  Sources/{Finder,Shared}.swift
compile "$helper/Contents/MacOS/LehandGitStatus" Sources/{Git,Monitor,Shared,Status}.swift

bundle_info() {
  local bundle="$1" name="$2" executable="$3" suffix="$4" type="$5"
  {
    cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$executable</string>
<key>CFBundleIdentifier</key><string>$id$suffix</string>
<key>CFBundlePackageType</key><string>$type</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
PLIST
    cat
    echo '</dict></plist>'
  } > "$bundle/Contents/Info.plist"
  plutil -lint "$bundle/Contents/Info.plist"
}
bundle_info "$helper" "LehandGit Status" LehandGitStatus .status APPL <<'PLIST'
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>lehandgit-status</string></array></dict></array>
<key>LSBackgroundOnly</key><true/>
PLIST
bundle_info "$app" LehandGit LehandGit "" APPL <<'PLIST'
<key>CFBundleIconFile</key><string>LehandGit.icns</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>lehandgit</string></array></dict></array>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Папка проекта</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.folder</string></array>
</dict></array>
PLIST
bundle_info "$ext" "LehandGit Finder" LehandGitFinder .finder "XPC!" <<'PLIST'
<key>NSExtension</key><dict>
<key>NSExtensionPointIdentifier</key><string>com.apple.FinderSync</string>
<key>NSExtensionPrincipalClass</key><string>FinderMenu</string>
</dict>
PLIST
codesign "${sign[@]}" "$helper"
codesign "${sign[@]}" --entitlements Tools/Finder.entitlements "$ext"
codesign "${sign[@]}" "$app"
codesign --verify --strict --deep --all-architectures "$app"
echo "$PWD/$app"

if [[ ${1:-} == dmg ]]; then
  ./Tools/package.sh "$version"
fi
