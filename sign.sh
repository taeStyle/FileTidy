# build.sh 와 release.sh 가 함께 쓰는 것: Sparkle(자동 업데이트) 받기와 서명하기.

SPARKLE_VERSION=2.10.1
SPARKLE_SHA256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
SPARKLE="$HOME/Library/Caches/ITchworks/Sparkle-$SPARKLE_VERSION"

# Sparkle 공식 릴리스를 한 번만 받아 캐시에 풀어 둔다. 체크섬이 다르면 멈춘다.
fetch_sparkle() {
  [ -d "$SPARKLE/Sparkle.framework" ] && return
  mkdir -p "$SPARKLE"
  local t="$SPARKLE.tar.xz"
  curl -fsSL -o "$t" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  echo "$SPARKLE_SHA256  $t" | shasum -a 256 -c - >/dev/null
  tar -xf "$t" -C "$SPARKLE"
}

SPARKLE_FLAGS=(-F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)

# 서명할 때 쓸 인증서. 배포용 맥에는 ~/.itchworks 에 ITchworks 인증서가 있어서, 버전이 바뀌어도
# 서명이 같다(손쉬운 사용 같은 권한이 업데이트 뒤에도 유지된다). 없으면 ad-hoc 으로 서명한다.
SIGN_KC="$HOME/Library/Keychains/itchworks-signing.keychain-db"
sign_args() {
  if [ -f "$SIGN_KC" ] && [ -f "$HOME/.itchworks/keychain-pass" ]; then
    security unlock-keychain -p "$(cat "$HOME/.itchworks/keychain-pass")" "$SIGN_KC"
    local id=$(security find-identity -p codesigning "$SIGN_KC" | awk '/"ITchworks"/{print $2; exit}')
    SIGN=(--sign "$id" --keychain "$SIGN_KC")
  else
    SIGN=(--sign -)
  fi
}

# 앱 안에 Sparkle.framework 를 넣고 안쪽부터 차례로 서명한다.
embed_and_sign() {
  local app="$1" fw="$1/Contents/Frameworks/Sparkle.framework"
  mkdir -p "$app/Contents/Frameworks"
  ditto "$SPARKLE/Sparkle.framework" "$fw"
  rm -rf "$fw/Versions/B/XPCServices" "$fw/XPCServices"   # 샌드박스 앱이 아니라서 쓰지 않는다
  cp "$SPARKLE/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"   # Sparkle 은 MIT 라이선스
  sign_args
  codesign --force $SIGN "$fw/Versions/B/Autoupdate"
  codesign --force $SIGN "$fw/Versions/B/Updater.app"
  codesign --force $SIGN "$fw"
  codesign --force $SIGN "$app"
}
