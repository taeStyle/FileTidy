#!/bin/zsh
# build/FileTidy.app 을 만든다. 설치는 /Applications 로 복사하면 된다.
set -e
cd "${0:A:h}"
FLAGS=(-O -swift-version 5 -suppress-warnings -target arm64-apple-macosx14.0 -parse-as-library)
A=build/FileTidy.app
mkdir -p build
if [ ! -f build/AppIcon.icns ]; then
  swiftc $FLAGS icon.swift -o build/icon
  ./build/icon build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp Info.plist "$A/Contents/"
cp build/AppIcon.icns "$A/Contents/Resources/"
swiftc $FLAGS Core.swift Faces.swift App.swift -o "$A/Contents/MacOS/FileTidy"
codesign --force --sign - "$A"
echo "built $A"
