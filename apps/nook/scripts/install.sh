#!/usr/bin/env bash
# 상단 바 암호 앱 설치의 유일한 진입점. 멱등이라 업데이트도 이 명령 하나다.
#   서명 신원 확인(없으면 만든다) → 빌드 · 서명 → /Applications 교체 → LaunchAgent 로 실행(로그인 때 자동 실행 · 에이전트 XPC 서비스)
#   → 명령줄 도구 nook 링크 → 업데이트 작업 등록(launchd, #1470) → 손쉬운 사용 권한 확인
# 사람 몫:
#   - 최초 설치: 인증서 신뢰 대화상자의 맥 로그인 암호 1회, 손쉬운 사용 토글 1회.
#   - 매 실행(재실행 · 업데이트 포함): 서명 확인 1회. codesign 이 서명 키를 쓸 때 macOS 가 묻는다.
#     키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다(누르면 고친 소스도 확인 없이 서명된다).
#   bash install.sh [--rotate-cert]
#   --rotate-cert  서명 키를 make-cert.sh --rotate 로 새로 만든 뒤 이어서 설치한다(이전 방식 서명 키를 바꿀 때).
#   NOOK_SIGN_ID=<신원>  기본 "ops-agent local code signing"
#   NOOK_DIST=<디렉토리>  빌드 번들을 둘 자리. build.sh 와 같은 값을 쓴다. 기본 ~/Library/Caches/Nook/dist
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_SIGN_ID="ops-agent local code signing"
SIGN_ID="${NOOK_SIGN_ID:-$DEFAULT_SIGN_ID}"
# make-cert.sh 가 지금 방식(서명 키 접근 목록에 codesign 없음)으로 키를 만들 때 남기는 표식.
SIGNING_KEY_MARKER="$HOME/Library/Application Support/Nook/signing-key-acl-v2"
DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"
# Finder 「응용 프로그램」 · Spotlight · Launchpad 에 보이는 자리. 상단 바 아이콘이 가려지면 사람이 여기서 앱을 다시 열어 설정에 닿는다 (#1507).
# admin 그룹이 쓸 수 있어 관리자 계정이면 sudo 가 필요 없다.
TARGET_DIR="/Applications"
TARGET="$TARGET_DIR/Nook.app"
# #1507 이전 설치 자리. 홈 폴더 아래라 Finder 목록 · Spotlight 색인에 나오지 않을 수 있었다. 설치 뒤 지운다.
LEGACY_TARGET_DIR="$HOME/Applications"
ACCESSIBILITY_PANE="x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
# 앱을 띄우는 LaunchAgent. 에이전트 XPC 서비스(MachServices)는 launchd 가 앱을 띄웠을 때만 등록된다 (#1468).
AGENT_LABEL="io.github.idean3885.nook"
AGENT_SERVICE="io.github.idean3885.nook.agent"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
# 명령줄 도구 링크 자리. 사용자 PATH 의 흔한 자리이고 관리자 권한이 필요 없다.
CLI_LINK_DIR="$HOME/.local/bin"
# 업데이트 작업 (#1470). 앱이 트리거 파일에 요청을 쓰면 launchd 가 업데이트 스크립트를 띄운다.
UPDATE_LABEL="io.github.idean3885.nook.update"
UPDATE_PLIST="$HOME/Library/LaunchAgents/$UPDATE_LABEL.plist"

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

# 0. 이전 이름(MenubarPasswords)에서 옮긴다. 설정 폴더(서명 키 표식 · 암호 규칙)는 새 이름으로 옮기고,
#    이전 앱은 종료해 지우고, 이전 빌드 캐시는 지운다. 키체인 항목은 그대로 두고 이관(#1469)이 옮긴다.
OLD_NAME="MenubarPasswords"
OLD_SUPPORT="$HOME/Library/Application Support/$OLD_NAME"
NEW_SUPPORT="$HOME/Library/Application Support/Nook"
if [ -d "$OLD_SUPPORT" ] && [ ! -e "$NEW_SUPPORT" ]; then
  mv "$OLD_SUPPORT" "$NEW_SUPPORT"
  echo "install.sh: 설정 폴더를 옮겼다: $OLD_SUPPORT → $NEW_SUPPORT"
fi
if pgrep -xq "$OLD_NAME"; then
  osascript -e "quit app \"$OLD_NAME\"" >/dev/null 2>&1 || true
  sleep 2
  pkill -x "$OLD_NAME" || true
fi
if [ -d "$LEGACY_TARGET_DIR/$OLD_NAME.app" ]; then
  rm -rf "$LEGACY_TARGET_DIR/$OLD_NAME.app"
  echo "install.sh: 이전 이름의 앱을 지웠다: $LEGACY_TARGET_DIR/$OLD_NAME.app. 손쉬운 사용 목록에 남은 $OLD_NAME 항목은 「-」로 지운다."
fi
rm -rf "$HOME/Library/Caches/$OLD_NAME"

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
    echo "install.sh: 바꾸고 이어서 설치하려면 \`NOOK_SIGN_ID=\"$SIGN_ID\" bash $HERE/install.sh --rotate-cert\` 를 실행한다." >&2
    exit 1
  fi
  bash "$HERE/make-cert.sh" "$SIGN_ID"
fi

# 2. 빌드 · 하드닝 런타임 서명
echo "install.sh: 서명할 때 macOS 가 서명 키 사용을 묻는다. 키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다."
NOOK_SIGN_ID="$SIGN_ID" NOOK_DIST="$DIST" bash "$HERE/build.sh"

# 3. 실행 중이면 종료하고 교체한다. LaunchAgent 로 띄운 앱은 등록을 내려(bootout) 종료한다.
if launchctl print "gui/$UID/$AGENT_LABEL" >/dev/null 2>&1; then
  launchctl bootout "gui/$UID/$AGENT_LABEL" 2>/dev/null || true
fi
wait_until_stopped() {  # wait_until_stopped <초> → 멈췄으면 0
  local i
  for ((i = 0; i < $1 * 2; i++)); do
    pgrep -xq Nook || return 0
    sleep 0.5
  done
  ! pgrep -xq Nook
}
if pgrep -xq Nook; then
  echo "install.sh: 실행 중인 Nook 를 종료한다."
  osascript -e 'quit app "Nook"' >/dev/null 2>&1 || true
  if ! wait_until_stopped 5; then
    pkill -x Nook || true
    wait_until_stopped 5 || { echo "install.sh: Nook 가 종료되지 않는다." >&2; exit 1; }
  fi
fi
[ -w "$TARGET_DIR" ] || { echo "install.sh: $TARGET_DIR 에 쓸 수 없다. 관리자(admin) 계정에서 실행한다." >&2; exit 1; }
rm -rf "$TARGET"
ditto "$DIST/Nook.app" "$TARGET"
codesign --verify --strict "$TARGET"
echo "install.sh: 설치했다: $TARGET"
if [ -d "$LEGACY_TARGET_DIR/Nook.app" ]; then
  rm -rf "$LEGACY_TARGET_DIR/Nook.app"
  echo "install.sh: 이전 설치 자리의 앱을 지웠다: $LEGACY_TARGET_DIR/Nook.app. 손쉬운 사용 목록에 그 경로의 Nook 이 남아 있으면 「-」로 지운다."
fi

# 4. 실행. LaunchAgent(RunAtLoad · MachServices)로 등록해 띄운다. 로그인할 때도 이 등록으로 뜨고,
#    nook 요청이 오면 앱이 꺼져 있어도 launchd 가 띄운다. 앱은 시작할 때 손쉬운 사용 권한이 없으면 요청해 목록에 자신을 올린다.
mkdir -p "$(dirname "$AGENT_PLIST")"
cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$AGENT_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$TARGET/Contents/MacOS/Nook</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>MachServices</key>
	<dict>
		<key>$AGENT_SERVICE</key>
		<true/>
	</dict>
</dict>
</plist>
PLIST
plutil -lint "$AGENT_PLIST" >/dev/null
launchctl bootstrap "gui/$UID" "$AGENT_PLIST"
echo "install.sh: LaunchAgent 로 실행했다: $AGENT_PLIST (로그인 때 자동 실행)"
sleep 2

# 4b. 명령줄 도구. 번들 안 Contents/Helpers/nook 을 사용자 PATH 의 자리에 링크한다. 업데이트해도 링크는 그대로 새 번들을 가리킨다.
mkdir -p "$CLI_LINK_DIR"
ln -sfn "$TARGET/Contents/Helpers/nook" "$CLI_LINK_DIR/nook"
echo "install.sh: 명령줄 도구 링크: $CLI_LINK_DIR/nook → $TARGET/Contents/Helpers/nook"
case ":$PATH:" in
  *":$CLI_LINK_DIR:"*) ;;
  *) echo "install.sh: $CLI_LINK_DIR 가 PATH 에 없다. 셸 설정(~/.zshrc)에 export PATH=\"\$HOME/.local/bin:\$PATH\" 를 더한다." ;;
esac

# 4c. 업데이트 작업 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
#     작업 = 업데이트 스크립트, 트리거 파일이 바뀌면 launchd 가 띄운다(RunAtLoad · KeepAlive 없음). 출력은 로그 파일로 간다.
#     업데이트 스크립트는 설정 폴더에 복사해 둔다. 플러그인 설치본은 버전마다 경로가 바뀐다.
#     복사는 새 파일을 만든 뒤 이름을 바꾼다. 업데이트 작업 안이면 지금 실행 중인 스크립트를 제자리에서 덮어쓰지 않아야 한다.
#     업데이트 작업 안에서 실행 중이면(NOOK_UPDATE_JOB=1) 이 작업의 등록은 내리지 않는다. 내리면 실행 중인 이 설치가 함께 끝난다.
UPDATE_SCRIPT="$NEW_SUPPORT/update.sh"
UPDATE_TRIGGER="$NEW_SUPPORT/update-request"
UPDATE_LOG="$HOME/Library/Logs/Nook/update.log"
mkdir -p "$NEW_SUPPORT" "$(dirname "$UPDATE_LOG")"
cp "$HERE/update.sh" "$UPDATE_SCRIPT.new"
chmod 700 "$UPDATE_SCRIPT.new"
mv -f "$UPDATE_SCRIPT.new" "$UPDATE_SCRIPT"
cat > "$UPDATE_PLIST" <<UPDATE_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$UPDATE_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$UPDATE_SCRIPT</string>
	</array>
	<key>WatchPaths</key>
	<array>
		<string>$UPDATE_TRIGGER</string>
	</array>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>StandardOutPath</key>
	<string>$UPDATE_LOG</string>
	<key>StandardErrorPath</key>
	<string>$UPDATE_LOG</string>
</dict>
</plist>
UPDATE_PLIST
plutil -lint "$UPDATE_PLIST" >/dev/null
if [ "${NOOK_UPDATE_JOB:-}" = 1 ]; then
  echo "install.sh: 업데이트 작업 안이라 업데이트 작업 등록은 그대로 둔다(바뀐 설정은 다음 로그인 때 읽는다)."
else
  if launchctl print "gui/$UID/$UPDATE_LABEL" >/dev/null 2>&1; then
    launchctl bootout "gui/$UID/$UPDATE_LABEL" 2>/dev/null || true
  fi
  # 등록하기 전에 남은 요청을 지운다. 남아 있으면 등록하자마자 사람이 누르지 않은 업데이트가 돈다.
  rm -f "$UPDATE_TRIGGER"
  launchctl bootstrap "gui/$UID" "$UPDATE_PLIST"
  echo "install.sh: 업데이트 작업을 등록했다: $UPDATE_PLIST (로그 $UPDATE_LOG)"
fi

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
  echo "install.sh: 손쉬운 사용 설정 화면을 열었다. 목록의 Nook 를 켜 주세요(안내 대화상자의 「시스템 설정 열기」로 와도 같다)."
  echo "install.sh: 남은 사람 몫: 손쉬운 사용에서 Nook 토글 1회. 다음 업데이트에서도 서명 확인(키체인 암호 + 「허용」, 「항상 허용」 금지)이 1회 뜬다."
fi
