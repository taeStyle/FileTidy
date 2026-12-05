#!/bin/zsh
set -e
cd "${0:A:h}"
mkdir -p build
swiftc -O -swift-version 5 -suppress-warnings -target arm64-apple-macosx14.0 -parse-as-library Lang.swift Core.swift Faces.swift Tests.swift -o build/tests

# 다른 드라이브로 이동하는 경우를 시험할 임시 디스크 (외장 하드에 흔한 ExFAT)
T=$(mktemp -d)
hdiutil create -quiet -size 80m -fs ExFAT -volname FTTEST "$T/d.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$T/m" "$T/d.dmg"
trap 'hdiutil detach -quiet -force "$T/m"' EXIT
./build/tests "$T/m"
