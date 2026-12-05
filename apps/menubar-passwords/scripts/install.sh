#!/usr/bin/env bash
# 자체 서명 인증서로 빌드 · 서명해 ~/Applications 에 둔다.
#   MENUBAR_APP_SIGN_ID=<신원>  기본 "ops-agent local code signing"
#   MENUBAR_APP_DIST=<디렉토리>  빌드 번들을 둘 자리. build.sh 와 같은 값을 쓴다. 기본 apps/menubar-passwords/dist
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SIGN_ID="${MENUBAR_APP_SIGN_ID:-ops-agent local code signing}"
DIST="${MENUBAR_APP_DIST:-$(cd "$HERE/.." && pwd)/dist}"
TARGET_DIR="$HOME/Applications"
TARGET="$TARGET_DIR/MenubarPasswords.app"

# 애드혹은 빌드마다 서명이 바뀌어 키체인 접근 허용과 손쉬운 사용 권한이 초기화된다 (ADR-0051 「자체 서명 인증서로 서명한다」).
if [ "$SIGN_ID" = "-" ] || ! security find-identity -v -p codesigning | grep -qF "\"$SIGN_ID\""; then
  cat >&2 <<GUIDE
install.sh: 코드 서명 신원 "$SIGN_ID" 이 키체인에 없다(또는 신뢰되지 않았다).
먼저 인증서를 만들고, 출력되는 명령을 직접 실행한 뒤 다시 설치한다.

  bash "$HERE/make-cert.sh"
GUIDE
  exit 1
fi

MENUBAR_APP_SIGN_ID="$SIGN_ID" MENUBAR_APP_DIST="$DIST" bash "$HERE/build.sh"

mkdir -p "$TARGET_DIR"
if pgrep -xq MenubarPasswords; then
  echo "install.sh: 실행 중인 MenubarPasswords 를 먼저 종료한다(메뉴 > 종료)." >&2
  exit 1
fi
rm -rf "$TARGET"
ditto "$DIST/MenubarPasswords.app" "$TARGET"
codesign --verify --strict "$TARGET"

cat <<GUIDE
설치했다: $TARGET

남은 단계(사람이 한다):
1) 앱을 연다: open "$TARGET"
2) 메뉴 막대의 열쇠 아이콘 > 「손쉬운 사용 권한 확인」에서 권한을 켠다.
3) 로그인할 때 자동으로 열리게 하려면 시스템 설정 > 일반 > 로그인 항목 > 「로그인 시 열기」에 $TARGET 을 더한다.
GUIDE
