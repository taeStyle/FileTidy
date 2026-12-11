#!/bin/zsh
# 배포 파일을 build/release 에 만든다.
#   <이름>-<버전>.dmg  사이트에서 내려받는 설치 파일(앱을 응용 프로그램 폴더로 끌어다 놓는다)
#   <이름>-<버전>.zip  자동 업데이트가 받는 파일(GitHub 릴리스에 함께 올린다)
#   appcast.xml        자동 업데이트 피드(Info.plist 의 SUFeedURL 자리에 올린다)
# 쓰는 법: ./release.sh [바뀐 점 파일]
#   바뀐 점 파일은 한국어 줄들, '---' 한 줄, 영어 줄들 순서로 쓴다. 한 줄이 한 항목이다.
set -e
cd "${0:A:h}"
./build.sh
source ./sign.sh
P() { /usr/libexec/PlistBuddy -c "Print $1" Info.plist; }
NAME=$(P CFBundleName); VER=$(P CFBundleShortVersionString); BUILD=$(P CFBundleVersion); MINOS=$(P LSMinimumSystemVersion)
REPO=$(git remote get-url origin | sed -E 's#.*github.com[:/]##; s#\.git$##')
A="build/$NAME.app"; R=build/release
rm -rf "$R"; mkdir -p "$R"
ZIP="$R/$NAME-$VER.zip"; DMG="$R/$NAME-$VER.dmg"

ditto -c -k --sequesterRsrc --keepParent "$A" "$ZIP"

S=$(mktemp -d)
ditto "$A" "$S/$NAME.app"
ln -s /Applications "$S/Applications"
hdiutil create -quiet -volname "$NAME" -srcfolder "$S" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$S"
sign_args
codesign --force $SIGN "$DMG"

KEY="$HOME/.itchworks/sparkle_private_key"
if [ -f "$KEY" ]; then
  ATTR=$("$SPARKLE/bin/sign_update" --ed-key-file "$KEY" "$ZIP")
  notes() { # $1: ko 또는 en
    [ -n "$NOTES" ] || return
    local part
    if [ "$1" = ko ]; then part=$(sed '/^---$/,$d' "$NOTES"); else part=$(sed '1,/^---$/d' "$NOTES"); fi
    print -r -- "<ul>$(print -r -- "$part" | sed '/^[[:space:]]*$/d; s#.*#<li>&</li>#' | tr -d '\n')</ul>"
  }
  NOTES=${1:-}
  {
    print '<?xml version="1.0" encoding="utf-8"?>'
    print '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
    print "  <channel>"
    print "    <title>$NAME</title>"
    print "    <item>"
    print "      <title>$NAME $VER</title>"
    print "      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>"
    print "      <sparkle:version>$BUILD</sparkle:version>"
    print "      <sparkle:shortVersionString>$VER</sparkle:shortVersionString>"
    print "      <sparkle:minimumSystemVersion>$MINOS</sparkle:minimumSystemVersion>"
    print "      <link>https://github.com/$REPO/releases/tag/v$VER</link>"
    if [ -n "$NOTES" ]; then
      print "      <description><![CDATA[$(notes en)]]></description>"
      print "      <description xml:lang=\"ko\"><![CDATA[$(notes ko)]]></description>"
    fi
    print "      <enclosure url=\"https://github.com/$REPO/releases/download/v$VER/$NAME-$VER.zip\" type=\"application/octet-stream\" $ATTR/>"
    print "    </item>"
    print "  </channel>"
    print "</rss>"
  } > "$R/appcast.xml"
fi
ls -l "$R"
