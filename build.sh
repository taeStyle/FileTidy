#!/bin/zsh
# build/FileTidy.app 을 만든다. 설치는 /Applications 로 복사하면 된다.
set -e
cd "${0:A:h}"
source ./sign.sh
fetch_sparkle
FLAGS=(-O -swift-version 5 -suppress-warnings -target arm64-apple-macosx14.0 -parse-as-library)
A=build/FileTidy.app
mkdir -p build
# 앱 아이콘: icon/AppIcon.png(1024px, Figma 에서 내보낸 것)로 여러 크기를 만들어 icns 로 묶는다
if [ ! -f build/AppIcon.icns ] || [ icon/AppIcon.png -nt build/AppIcon.icns ]; then
  rm -rf build/AppIcon.iconset; mkdir -p build/AppIcon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s icon/AppIcon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) icon/AppIcon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
rm -rf "$A"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp Info.plist "$A/Contents/"
cp build/AppIcon.icns "$A/Contents/Resources/"
swiftc $FLAGS Lang.swift Core.swift Faces.swift App.swift Updates.swift $SPARKLE_FLAGS -o "$A/Contents/MacOS/FileTidy"
embed_and_sign "$A"
echo "built $A"
