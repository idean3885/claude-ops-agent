#!/usr/bin/env bash
# Nook 설치의 유일한 진입점. 멱등이라 업데이트도 이 명령 하나다 (docs/design/nook.md).
#   macOS 확인 → 릴리즈의 앱 받기 · 원본 대조 → 서명 신원 확인(없으면 만든다) → 이 맥의 인증서로 서명 → /Applications 의 셸 교체 → LaunchAgent 로 실행(로그인 때 자동 실행)
#   → 모듈 작업 · 업데이트 작업 등록(launchd, #1488 · #1470) → 설치되어 있던 모듈만 새 앱으로 교체(modules.sh sync) → 손쉬운 사용 권한 확인(Secrets 가 있을 때)
# 새로 설치하면 모듈은 하나도 없다. 사람이 상단 바의 Nook 에서 필요한 것을 설치한다.
# 사람 몫:
#   - 최초 설치: 인증서 신뢰 대화상자의 맥 로그인 암호 1회. 손쉬운 사용 토글은 Secrets 모듈을 설치했을 때 1회.
#   - 매 실행(재실행 · 업데이트 포함): 서명 확인 1회. codesign 이 서명 키를 쓸 때 macOS 가 묻는다.
#     키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다(누르면 고친 소스도 확인 없이 서명된다).
#   bash install.sh [--from <폴더>] [--rotate-cert]
#   --from  릴리즈에서 받는 대신 폴더의 Nook.zip · Nook.zip.sha256 을 쓴다. package.sh 나 PR 의 GitHub 빌드로 만든 것을 릴리즈 전에 시험할 때 쓴다.
#           대조 · 서명 · 교체는 릴리즈 설치와 같다.
# 개발 도구(git · swift)를 쓰지 않는다. 받을 릴리즈는 이 스크립트와 함께 온 레포의 VERSION 이 정한다 (ADR-0057, #1533).
#   --rotate-cert  서명 키를 make-cert.sh --rotate 로 새로 만든 뒤 이어서 설치한다(이전 방식 서명 키를 바꿀 때).
#   NOOK_SIGN_ID=<신원>  기본 "ops-agent local code signing"
#   NOOK_DIST=<디렉토리>  받은 앱을 두고 서명할 자리. 기본 ~/Library/Caches/Nook/dist
#   시험용 변수(modules.sh 머리말)가 있으면 인증서를 건너뛰고 가짜 HOME 에 설치한다. --from · NOOK_RELEASES_URL 이 없으면 NOOK_DIST 의 번들을 그대로 쓴다. 실제 자리에는 쓸 수 없다.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# 종료 · launchd 등록 · 서명 확인 함수와 파일 자리를 함께 쓴다.
# shellcheck source=modules.sh
. "$HERE/modules.sh"
SAY_NAME="install.sh"
# shellcheck source=app.sh
. "$HERE/app.sh"
DEFAULT_SIGN_ID="ops-agent local code signing"
SIGN_ID="${NOOK_SIGN_ID:-$DEFAULT_SIGN_ID}"
# make-cert.sh 가 지금 방식(서명 키 접근 목록에 codesign 없음)으로 키를 만들 때 남기는 표식.
SIGNING_KEY_MARKER="$SUPPORT/signing-key-acl-v2"
DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"
# Finder 「응용 프로그램」 · Spotlight · Launchpad 에 보이는 자리. 상단 바 아이콘이 가려지면 사람이 여기서 앱을 다시 열어 설정에 닿는다 (#1507).
# admin 그룹이 쓸 수 있어 관리자 계정이면 sudo 가 필요 없다.
TARGET="$SHELL_APP"
TARGET_DIR="$(dirname "$TARGET")"
# #1507 이전 설치 자리. 홈 폴더 아래라 Finder 목록 · Spotlight 색인에 나오지 않을 수 있었다. 설치 뒤 지운다.
LEGACY_TARGET_DIR="$HOME/Applications"
ACCESSIBILITY_PANE="x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
# 셸을 띄우는 LaunchAgent. 모듈의 LaunchAgent · 명령줄 링크는 modules.sh 가 맡는다.
SHELL_PLIST="$AGENTS/$SHELL_BUNDLE_ID.plist"
# 모듈 구조 이전의 Nook. 번들 ID 와 LaunchAgent 이름은 Secrets 가 물려받았다.
PREVIOUS_BUNDLE_ID="io.github.idean3885.nook"
# 모듈 작업 (#1488). 셸이 요청 파일을 쓰면 launchd 가 설치본 안의 modules.sh 를 띄운다.
MODULES_LABEL="io.github.idean3885.nook.modules"
MODULES_PLIST="$AGENTS/$MODULES_LABEL.plist"
# 업데이트 작업 (#1470). 앱이 트리거 파일에 요청을 쓰면 launchd 가 업데이트 스크립트를 띄운다.
UPDATE_LABEL="io.github.idean3885.nook.update"
UPDATE_PLIST="$AGENTS/$UPDATE_LABEL.plist"

ROTATE_CERT=0; FROM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rotate-cert) ROTATE_CERT=1 ;;
    --from) FROM="${2:-}"; [ -d "$FROM" ] || { echo "install.sh: --from 의 폴더가 없다: ${FROM:--}" >&2; exit 64; }; shift ;;
    *) echo "install.sh: 모르는 옵션: $1 (쓸 수 있는 것: --from <폴더> · --rotate-cert)" >&2; exit 64 ;;
  esac
  shift
done

require_isolation || exit 64

# 설치 전 점검. 맞지 않으면 아무것도 바꾸기 전에 할 일을 알리고 멈춘다. 대신 설치하지 않는다.
version_below() { awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, "."); exit !(x[1] + 0 < y[1] + 0 || (x[1] + 0 == y[1] + 0 && x[2] + 0 < y[2] + 0)) }'; }
MACOS="$("${NOOK_TEST_BIN:-/usr/bin}/sw_vers" -productVersion)"
if version_below "$MACOS" 13; then
  echo "install.sh: macOS 13 이상에서 쓸 수 있다(지금 $MACOS). macOS 를 업데이트한 뒤 다시 실행한다." >&2
  exit 69
fi
if version_below "$MACOS" 14; then echo "install.sh: Capture 는 macOS 14 이상에서 쓸 수 있다(지금 $MACOS). 나머지는 그대로 쓴다."; fi
# 애드혹은 앱마다 서명이 바뀌어 키체인 접근 허용과 손쉬운 사용 권한이 초기화된다 (ADR-0051 「자체 서명 인증서로 서명한다」).
if [ "$SIGN_ID" = "-" ] && ! test_mode; then
  echo "install.sh: 애드혹 서명(-)으로는 설치하지 않는다." >&2
  exit 1
fi

# 설치할 앱. 받지 못하거나 원본과 다르면 이 맥에서 아무것도 바꾸기 전에 멈춘다.
#   같은 버전의 앱만 받는다: 릴리즈 번호는 레포의 VERSION, 앱 버전은 apps/nook/VERSION.
PREPARED=0
if test_mode && [ -z "$FROM${NOOK_RELEASES_URL:-}" ]; then
  echo "install.sh: 시험용 실행이라 $DIST 의 번들을 그대로 쓴다."
else
  mkdir -p "$DIST"
  PREPARED=1
  if [ -n "$FROM" ]; then
    echo "install.sh: 릴리즈 대신 이 폴더의 앱을 설치한다: $FROM"
  else
    FROM="$DIST"; rm -f "$DIST/$APP_ZIP" "$DIST/$APP_SUM"
    RELEASE="v$(tr -d '[:space:]' < "$HERE/../../../VERSION")"
    echo "install.sh: 앱을 받는 중: $RELEASE"
    fetch_app "$RELEASE" "$DIST" || { echo "install.sh: 앱을 받지 못했다($RELEASE). 인터넷 연결을 확인하고 다시 실행한다." >&2; exit "$APP_FETCH_FAILED"; }
  fi
  unpack_app "$FROM" "$(tr -d '[:space:]' < "$HERE/../VERSION")" "$DIST" || { echo "install.sh: 설치하지 않는다." >&2; exit "$APP_MISMATCH"; }
fi

# 0. 이전 이름(MenubarPasswords)에서 옮긴다. 설정 폴더(서명 키 표식 · 암호 규칙)는 새 이름으로 옮기고,
#    이전 앱은 종료해 지우고, 이전 빌드 캐시는 지운다. 키체인 항목은 그대로 두고 이관(#1469)이 옮긴다.
OLD_NAME="MenubarPasswords"
OLD_SUPPORT="$HOME/Library/Application Support/$OLD_NAME"
if [ -d "$OLD_SUPPORT" ] && [ ! -e "$SUPPORT" ]; then
  mv "$OLD_SUPPORT" "$SUPPORT"
  echo "install.sh: 설정 폴더를 옮겼다: $OLD_SUPPORT → $SUPPORT"
fi

# 0b. 모듈 구조 이전의 Nook 에서 올라오면 Secrets 를 이어서 설치한다. 이전 앱을 바꾸거나 지우기 전에 표식을 남겨, 중간에 실패해 다시 실행해도 빠지지 않게 한다.
#     근거는 사람이 Secrets 를 제거하면 남지 않는 것만 쓴다: 이전 앱 자체(번들 ID), 이전 앱을 가리키는 LaunchAgent.
#     금고 파일은 근거가 아니다. 제거해도 남으므로, 근거로 쓰면 제거한 Secrets 가 업데이트 때 되살아난다.
bundle_id() { plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null || true; }
is_previous_install() {
  local program
  [ "$(bundle_id "$TARGET")" = "$PREVIOUS_BUNDLE_ID" ] && return 0
  [ "$(bundle_id "$LEGACY_TARGET_DIR/Nook.app")" = "$PREVIOUS_BUNDLE_ID" ] && return 0
  [ -d "$LEGACY_TARGET_DIR/$OLD_NAME.app" ] && return 0
  program="$(plutil -extract ProgramArguments.0 raw -o - "$AGENTS/$PREVIOUS_BUNDLE_ID.plist" 2>/dev/null || true)"
  case "$program" in */Nook.app/Contents/MacOS/Nook) return 0 ;; esac
  return 1
}
mkdir -p "$SUPPORT"
if is_previous_install; then
  : > "$SECRETS_PENDING"
  echo "install.sh: 이전 버전의 Nook 을 찾았다. Secrets 를 이어서 설치한다."
fi

quit_app "io.github.idean3885.menubar-passwords" "$OLD_NAME" || true
if [ -d "$LEGACY_TARGET_DIR/$OLD_NAME.app" ]; then
  rm -rf "$LEGACY_TARGET_DIR/$OLD_NAME.app"
  echo "install.sh: 이전 이름의 앱을 지웠다: $LEGACY_TARGET_DIR/$OLD_NAME.app. 손쉬운 사용 목록에 남은 $OLD_NAME 항목은 「-」로 지운다."
fi
rm -rf "$HOME/Library/Caches/$OLD_NAME"

# 1. 서명 신원. 없으면 만들고 신뢰한다(여기서 macOS 가 맥 로그인 암호를 묻는다).
#    0.1.x 의 make-cert.sh 는 서명 키 접근 목록에 codesign 을 넣어 확인 없이 서명됐다. 표식이 없으면 그 키다.
if test_mode; then
  echo "install.sh: 시험용 실행이라 인증서를 건너뛴다."
else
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

  echo "install.sh: 서명할 때 macOS 가 서명 키 사용을 묻는다. 키체인 암호를 넣고 「허용」을 누른다. 「항상 허용」은 누르지 않는다."
fi

# 2. 이 맥의 인증서로 다시 서명한다. macOS 권한과 에이전트 연결은 인증서를 보므로, 어디서 빌드했든 업데이트해도 이어진다.
if [ "$PREPARED" = 1 ]; then
  report_stage signing
  sign_app "$SIGN_ID" "$DIST/Nook.app" "$HERE/../support/Nook.entitlements" || { echo "install.sh: 서명하지 못했다. 설치하지 않는다." >&2; exit 1; }
fi

report_stage installing
# 3. 셸을 끝내고 교체한다. 설치된 모듈은 여기서 건드리지 않고 5 가 바꾼다.
#    새 앱을 같은 폴더에 복사해 서명을 확인한 뒤에야 쓰던 앱을 끝낸다. 그 뒤로 어디서 실패하든 쓰던 앱을 제자리에 두고 다시 띄운다.
#    이전 버전의 Nook 은 지금 Secrets 가 쓰는 LaunchAgent 이름으로 떠 있어 그 등록도 내린다.
[ -w "$TARGET_DIR" ] || { echo "install.sh: $TARGET_DIR 에 쓸 수 없다. 관리자(admin) 계정에서 실행한다." >&2; exit 1; }
[ -d "$DIST/Nook.app" ] || { echo "install.sh: 설치할 번들이 없다: $DIST/Nook.app" >&2; exit 1; }
NEW_SHELL="$TARGET_DIR/.Nook.app.new"; OLD_SHELL="$TARGET_DIR/.Nook.app.old"
SWAPPED=0
# 잠긴 파일이 들어 있어도 지운다. 지우지 못한 나머지는 설치를 막지 않는다.
drop() { chflags -R nouchg "${1:?}" 2>/dev/null || true; rm -rf "${1:?}" 2>/dev/null || true; }
# 지난 설치가 바꾸는 도중에 끊겼으면(맥이 꺼짐) 쓰던 앱이 옆에 남아 있다.
if [ -d "$OLD_SHELL" ] && [ ! -d "$TARGET" ]; then mv "$OLD_SHELL" "$TARGET"; fi
drop "$NEW_SHELL"; drop "$OLD_SHELL"
keep_shell() {
  local code=$?
  trap - EXIT
  set +e
  # 새 앱이 제자리에 놓인 뒤에는 그것을 지킨다. 그 전이면 쓰던 앱을 제자리에 둔다.
  if [ "$SWAPPED" = 0 ] && [ -d "$OLD_SHELL" ] && [ ! -d "$TARGET" ]; then mv "$OLD_SHELL" "$TARGET"; fi
  drop "$NEW_SHELL"
  # 등록이 남아 있어도 앱은 꺼져 있을 수 있어, 도는지로 판단한다.
  if [ -d "$TARGET" ] && ! running NookShell && ! running Nook; then
    { [ -f "$SHELL_PLIST" ] && register "$SHELL_BUNDLE_ID" "$SHELL_PLIST"; } || "$OPEN" -g "$TARGET" \
      || echo "install.sh: Nook 을 다시 띄우지 못했다. 응용 프로그램에서 Nook 을 연다." >&2
  fi
  exit "$code"
}
trap keep_shell EXIT
ditto "$DIST/Nook.app" "$NEW_SHELL"
verify_shell "$NEW_SHELL" || { echo "install.sh: 새 Nook 의 서명이 맞지 않는다. 설치하지 않는다." >&2; exit 1; }
quit_app "$SHELL_BUNDLE_ID" NookShell || { echo "install.sh: Nook 이 종료되지 않는다." >&2; exit 1; }
unregister "$SHELL_BUNDLE_ID" || { echo "install.sh: LaunchAgent 등록을 내리지 못했다: $SHELL_BUNDLE_ID" >&2; exit 1; }
quit_app "$PREVIOUS_BUNDLE_ID" Nook || { echo "install.sh: 이전 버전의 Nook 이 종료되지 않는다." >&2; exit 1; }
if [ -f "$SECRETS_PENDING" ]; then
  unregister "$PREVIOUS_BUNDLE_ID" || { echo "install.sh: LaunchAgent 등록을 내리지 못했다: $PREVIOUS_BUNDLE_ID" >&2; exit 1; }
fi
# 사람이 방금 누른 모듈 설치가 셸 안의 앱을 복사하는 중일 수 있다.
wait_unlocked 60 || { echo "install.sh: 앱 설치 작업이 끝나지 않는다. 잠시 뒤 다시 실행한다." >&2; exit 1; }
if [ -d "$TARGET" ]; then mv "$TARGET" "$OLD_SHELL"; fi
mv "$NEW_SHELL" "$TARGET"
SWAPPED=1
drop "$OLD_SHELL"
echo "install.sh: 설치했다: $TARGET"
if [ -d "$LEGACY_TARGET_DIR/Nook.app" ]; then
  rm -rf "${LEGACY_TARGET_DIR:?}/Nook.app"
  echo "install.sh: 이전 설치 자리의 앱을 지웠다: $LEGACY_TARGET_DIR/Nook.app. 손쉬운 사용 목록에 그 경로의 Nook 이 남아 있으면 「-」로 지운다."
fi

# 4. 셸의 LaunchAgent(RunAtLoad) 파일. 로그인할 때도 이 등록으로 뜬다. 띄우는 것은 5 에서 모듈을 바꾼 뒤다.
mkdir -p "$AGENTS"
cat > "$SHELL_PLIST" <<SHELL_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$SHELL_BUNDLE_ID</string>
	<key>ProgramArguments</key>
	<array>
		<string>$TARGET/Contents/MacOS/NookShell</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
</dict>
</plist>
SHELL_PLIST
plutil -lint "$SHELL_PLIST" >/dev/null

# 4b. 모듈 작업 (#1488). 셸이 요청 파일(module-request)을 바꾸면 launchd 가 설치본 안의 modules.sh 를 띄운다(RunAtLoad · KeepAlive 없음).
#     이미 같은 설정으로 등록되어 있으면 내리지 않는다. 내리면 그 순간 돌고 있던 모듈 설치가 함께 끝난다.
#     업데이트 작업 안에서도(NOOK_UPDATE_JOB=1) 등록한다. 자기 등록이 아니고, 이전 버전에서 올라올 때는 이 등록이 아직 없다.
MODULES_LOG="$HOME/Library/Logs/Nook/modules.log"
mkdir -p "$(dirname "$MODULES_LOG")"
cat > "$MODULES_PLIST.new" <<MODULES_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$MODULES_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$TARGET/Contents/Resources/modules.sh</string>
		<string>job</string>
	</array>
	<key>WatchPaths</key>
	<array>
		<string>$MODULE_TRIGGER</string>
	</array>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>StandardOutPath</key>
	<string>$MODULES_LOG</string>
	<key>StandardErrorPath</key>
	<string>$MODULES_LOG</string>
</dict>
</plist>
MODULES_PLIST
plutil -lint "$MODULES_PLIST.new" >/dev/null
if registered "$MODULES_LABEL" && cmp -s "$MODULES_PLIST.new" "$MODULES_PLIST"; then
  rm -f "$MODULES_PLIST.new"
  echo "install.sh: 앱 설치 작업은 이미 등록되어 있다."
else
  wait_unlocked 60 || { echo "install.sh: 앱 설치 작업이 끝나지 않는다. 잠시 뒤 다시 실행한다." >&2; exit 1; }
  mv -f "$MODULES_PLIST.new" "$MODULES_PLIST"
  # 등록하기 전에 남은 요청을 지운다. 남아 있으면 등록하자마자 사람이 방금 누르지 않은 설치가 돈다.
  rm -f "$MODULE_TRIGGER"
  register "$MODULES_LABEL" "$MODULES_PLIST"
  echo "install.sh: 앱 설치 작업을 등록했다: $MODULES_PLIST (로그 $MODULES_LOG)"
fi

# 4c. 업데이트 작업 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
#     작업 = 업데이트 스크립트, 트리거 파일이 바뀌면 launchd 가 띄운다(RunAtLoad · KeepAlive 없음). 출력은 로그 파일로 간다.
#     업데이트 스크립트는 설정 폴더에 복사해 둔다. 받은 소스는 설치가 끝나면 지운다.
#     복사는 새 파일을 만든 뒤 이름을 바꾼다. 업데이트 작업 안이면 지금 실행 중인 스크립트를 제자리에서 덮어쓰지 않아야 한다.
#     업데이트 작업 안에서 실행 중이면(NOOK_UPDATE_JOB=1) 이 작업의 등록은 내리지 않는다. 내리면 실행 중인 이 설치가 함께 끝난다.
UPDATE_SCRIPT="$SUPPORT/update.sh"
UPDATE_TRIGGER="$SUPPORT/update-request"
UPDATE_LOG="$HOME/Library/Logs/Nook/update.log"
mkdir -p "$SUPPORT" "$(dirname "$UPDATE_LOG")"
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
  # 등록하기 전에 남은 요청을 지운다. 남아 있으면 등록하자마자 사람이 누르지 않은 업데이트가 돈다.
  rm -f "$UPDATE_TRIGGER"
  register "$UPDATE_LABEL" "$UPDATE_PLIST"
  echo "install.sh: 업데이트 작업을 등록했다: $UPDATE_PLIST (로그 $UPDATE_LOG)"
fi

# 0.28.0 이 적어 두던 레포 자리. 업데이트가 릴리즈에서 직접 받으므로 쓰지 않는다 (#1525).
rm -f "$SUPPORT/source-path"

# 5. 모듈, 그다음 셸 실행. 셸은 시작하면서 캡처를 미리 띄우므로, 먼저 띄우면 바꾸는 중인 앱을 열어
#    macOS 가 「손상되었거나 완전하지 않기 때문에 열 수 없습니다」를 띄운다(#1488). 모듈을 바꾸지 못했어도 셸은 띄운다.
#    설치되어 있던 것만 방금 설치한 셸에 든 것으로 바꾼다. 이전 버전에서 올라오는 중이면 Secrets 를 설치한다.
# 안의 앱만 실패한 것을 업데이트 작업이 알아보는 종료 코드(update.sh 와 같은 값).
APPS_FAILED=75
SYNCED=1
bash "$TARGET/Contents/Resources/modules.sh" sync || SYNCED=0
register "$SHELL_BUNDLE_ID" "$SHELL_PLIST"
trap - EXIT
echo "install.sh: LaunchAgent 로 실행했다: $SHELL_PLIST (로그인 때 자동 실행)"
if [ "$SYNCED" = 0 ]; then
  echo "install.sh: Nook 은 바꿨지만 안의 앱을 바꾸지 못했다. 위 출력을 확인하고 install.sh 를 다시 실행한다." >&2
  exit "$APPS_FAILED"
fi
INSTALLED=""
for id in $(module_ids "$MODULES_JSON"); do
  load_module "$MODULES_JSON" "$id" && module_installed && INSTALLED="$INSTALLED $id"
done
NEXT_UPDATE="다음 업데이트에서도 서명 확인(키체인 암호 + 「허용」, 「항상 허용」 금지)이 1회 뜬다."
if [ -z "$INSTALLED" ]; then
  echo "install.sh: 설치된 앱 없음. 상단 바의 Nook 에서 필요한 것을 설치한다."
else
  echo "install.sh: 설치된 앱:$INSTALLED"
fi
if ! load_module "$MODULES_JSON" "$SECRETS_ID" || ! module_installed; then
  echo "install.sh: 남은 사람 몫 없음. $NEXT_UPDATE"
  exit 0
fi

# 6. 손쉬운 사용 권한. Secrets 가 있을 때만 본다. 실행 파일을 직접 부르면 TCC 가 책임 프로세스(터미널)의 권한을 본다.
#    open 으로 띄워 앱 자신의 권한을 본다. 하위 명령은 요청 윈도우를 띄우지 않고 결과만 낸다.
REPLY_FILE="$(mktemp)"
trap 'rm -f "$REPLY_FILE"' EXIT
# 하위 명령이 빨리 끝나면 open -W 가 붙잡지 못하므로 대기 없이 띄우고 결과 줄을 최대 5초 기다린다.
"$OPEN" -n -g --stdout "$REPLY_FILE" "$M_APP" --args --check-accessibility >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q '^accessibility=' "$REPLY_FILE" && break; sleep 0.5; done
if grep -q '^accessibility=true$' "$REPLY_FILE"; then
  echo "install.sh: 손쉬운 사용 권한: 켜져 있다."
  echo "install.sh: 남은 사람 몫 없음. $NEXT_UPDATE"
else
  "$OPEN" "$ACCESSIBILITY_PANE"
  echo "install.sh: 손쉬운 사용 설정 화면을 열었다. 목록의 「Nook Secrets」를 켜 주세요(안내 대화상자의 「시스템 설정 열기」로 와도 같다)."
  echo "install.sh: 남은 사람 몫: 손쉬운 사용에서 「Nook Secrets」 토글 1회. $NEXT_UPDATE"
fi
