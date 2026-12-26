#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
product="LehandGit-$1"
source=.build/source/LehandGit
image=.build/image
rm -rf .build/source "$image"
mkdir -p "$source"/{Sources,Tools,Tests} "$image" dist
cp .gitignore build.sh test.sh Build.command LICENSE README.md "$source/"
cp Sources/*.swift "$source/Sources/"
cp Tests/*.swift "$source/Tests/"
cp Tools/*.swift Tools/*.sh Tools/*.entitlements "$source/Tools/"
ditto --norsrc .build/LehandGit.app "$image/LehandGit.app"
ln -s /Applications "$image/Applications"
cp Tools/Install.txt "$image/Установка.txt"
cp Tools/Install.txt "$source/Tools/Install.txt"
ditto -c -k --norsrc --keepParent "$source" "dist/$product-Source.zip"
cp "dist/$product-Source.zip" "$image/"
hdiutil create -ov -format UDZO -fs HFS+ -srcfolder "$image" -volname LehandGit "dist/$product.dmg"
hdiutil verify "dist/$product.dmg"
(cd dist && shasum -a 256 "$product.dmg" "$product-Source.zip" > SHA256SUMS.txt)
