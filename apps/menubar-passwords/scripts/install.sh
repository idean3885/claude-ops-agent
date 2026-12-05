#!/usr/bin/env bash
# 상단 바 암호 앱 설치의 유일한 진입점. 멱등이라 업데이트도 이 명령 하나다.
#   서명 신원 확인(없으면 만든다) → 빌드 · 서명 → ~/Applications 교체 → 실행 → 손쉬운 사용 권한 확인
# 사람 몫:
#   - 최초 설치: 인증서 신뢰 대화상자의 맥 로그인 암호 1회, 손쉬운 사용 토글 1회.
#   - 매 실행(재실행 · 업데이트 포함): 서명 확인 1회. codesign 이 서명 키를 쓸 때 macOS 가 묻는다.
#     키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다(누르면 고친 소스도 확인 없이 서명된다).
#   bash install.sh [--rotate-cert]
#   --rotate-cert  서명 키를 make-cert.sh --rotate 로 새로 만든 뒤 이어서 설치한다(이전 방식 서명 키를 바꿀 때).
#   MENUBAR_APP_SIGN_ID=<신원>  기본 "ops-agent local code signing"
#   MENUBAR_APP_DIST=<디렉토리>  빌드 번들을 둘 자리. build.sh 와 같은 값을 쓴다. 기본 ~/Library/Caches/MenubarPasswords/dist
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_SIGN_ID="ops-agent local code signing"
SIGN_ID="${MENUBAR_APP_SIGN_ID:-$DEFAULT_SIGN_ID}"
# make-cert.sh 가 지금 방식(서명 키 접근 목록에 codesign 없음)으로 키를 만들 때 남기는 표식.
SIGNING_KEY_MARKER="$HOME/Library/Application Support/MenubarPasswords/signing-key-acl-v2"
DIST="${MENUBAR_APP_DIST:-$HOME/Library/Caches/MenubarPasswords/dist}"
TARGET_DIR="$HOME/Applications"
TARGET="$TARGET_DIR/MenubarPasswords.app"
ACCESSIBILITY_PANE="x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

ROTATE_CERT=0
case "${1:-}" in
  "") ;;
  --rotate-cert) ROTATE_CERT=1 ;;
  *) echo "install.sh: 모르는 옵션: $1 (쓸 수 있는 것: --rotate-cert)" >&2; exit 64 ;;
esac

# 애드혹은 빌드마다 서명이 바뀌어 키체인 접근 허용과 손쉬운 사용 권한이 초기화된다 (ADR-0051 「자체 서명 인증서로 서명한다」).
if [ "$SIGN_ID" = "-" ]; then
  echo "install.sh: 애드혹 서명(-)으로는 설치하지 않는다." >&2
  exit 1
fi

# 1. 서명 신원. 없으면 만들고 신뢰한다(여기서 macOS 가 맥 로그인 암호를 묻는다).
#    0.1.x 의 make-cert.sh 는 서명 키 접근 목록에 codesign 을 넣어 확인 없이 서명됐다. 표식이 없으면 그 키다.
if [ "$SIGN_ID" = "$DEFAULT_SIGN_ID" ]; then NAME_ARG=""; else NAME_ARG=" \"$SIGN_ID\""; fi
if [ "$ROTATE_CERT" = 1 ]; then
  bash "$HERE/make-cert.sh" --rotate "$SIGN_ID"
else
  # 출력을 다 받은 뒤 본다. grep -q 로 바로 물리면 security 가 SIGPIPE 로 끝나 pipefail 에 걸린다.
  IDENTITIES="$(security find-identity -v -p codesigning)"
  if grep -qF "\"$SIGN_ID\"" <<<"$IDENTITIES" && ! { [ -f "$SIGNING_KEY_MARKER" ] && grep -qxF "$SIGN_ID" "$SIGNING_KEY_MARKER"; }; then
    echo "install.sh: 이전 방식으로 만든 서명 키(코드 서명 도구가 확인 없이 씀)다. \`bash $HERE/make-cert.sh --rotate$NAME_ARG\` 로 바꾼다." >&2
    echo "install.sh: 바꾸고 이어서 설치하려면 \`MENUBAR_APP_SIGN_ID=\"$SIGN_ID\" bash $HERE/install.sh --rotate-cert\` 를 실행한다." >&2
    exit 1
  fi
  bash "$HERE/make-cert.sh" "$SIGN_ID"
fi

# 2. 빌드 · 하드닝 런타임 서명
echo "install.sh: 서명할 때 macOS 가 서명 키 사용을 묻는다. 키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다."
MENUBAR_APP_SIGN_ID="$SIGN_ID" MENUBAR_APP_DIST="$DIST" bash "$HERE/build.sh"

# 3. 실행 중이면 종료하고 교체한다
wait_until_stopped() {  # wait_until_stopped <초> → 멈췄으면 0
  local i
  for ((i = 0; i < $1 * 2; i++)); do
    pgrep -xq MenubarPasswords || return 0
    sleep 0.5
  done
  ! pgrep -xq MenubarPasswords
}
if pgrep -xq MenubarPasswords; then
  echo "install.sh: 실행 중인 MenubarPasswords 를 종료한다."
  osascript -e 'quit app "MenubarPasswords"' >/dev/null 2>&1 || true
  if ! wait_until_stopped 5; then
    pkill -x MenubarPasswords || true
    wait_until_stopped 5 || { echo "install.sh: MenubarPasswords 가 종료되지 않는다." >&2; exit 1; }
  fi
fi
mkdir -p "$TARGET_DIR"
rm -rf "$TARGET"
ditto "$DIST/MenubarPasswords.app" "$TARGET"
codesign --verify --strict "$TARGET"
echo "install.sh: 설치했다: $TARGET"

# 4. 실행. 앱은 시작할 때 손쉬운 사용 권한이 없으면 요청해 목록에 자신을 올린다.
open "$TARGET"
sleep 2

# 5. 손쉬운 사용 권한. 실행 파일을 직접 부르면 TCC 가 책임 프로세스(터미널)의 권한을 본다.
#    open 으로 띄워 앱 자신의 권한을 본다. 하위 명령은 요청 윈도우를 띄우지 않고 결과만 낸다.
REPLY_FILE="$(mktemp)"
trap 'rm -f "$REPLY_FILE"' EXIT
# 하위 명령이 빨리 끝나면 open -W 가 붙잡지 못하므로 대기 없이 띄우고 결과 줄을 최대 5초 기다린다.
open -n -g --stdout "$REPLY_FILE" "$TARGET" --args --check-accessibility >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q '^accessibility=' "$REPLY_FILE" && break; sleep 0.5; done
if grep -q '^accessibility=true$' "$REPLY_FILE"; then
  echo "install.sh: 손쉬운 사용 권한: 켜져 있다."
  echo "install.sh: 남은 사람 몫 없음. 다음 업데이트에서도 서명 확인(키체인 암호 + 「허용」, 「항상 허용」 금지)이 1회 뜬다."
else
  open "$ACCESSIBILITY_PANE"
  echo "install.sh: 손쉬운 사용 설정 화면을 열었다. 목록의 MenubarPasswords 를 켜 주세요(안내 대화상자의 「시스템 설정 열기」로 와도 같다)."
  echo "install.sh: 남은 사람 몫: 손쉬운 사용에서 MenubarPasswords 토글 1회. 다음 업데이트에서도 서명 확인(키체인 암호 + 「허용」, 「항상 허용」 금지)이 1회 뜬다."
fi
