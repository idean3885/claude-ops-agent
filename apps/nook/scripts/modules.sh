#!/usr/bin/env bash
# 모듈 설치 · 삭제 (docs/design/nook.md, #1488).
#   modules.sh install <id>   Nook 안에 든 앱을 설치 자리에 놓고 띄운다. 이미 있으면 바꾼다.
#   modules.sh remove <id>    한 번 확인받고 앱을 삭제한다(docs/removal-policy.md, #1565). 앱의 데이터는 그 앱이 지운다.
#   modules.sh sync           설치된 모듈만 Nook 안에 든 것으로 바꾼다(install.sh 가 마지막에 부른다).
#   modules.sh job            launchd 작업. 셸이 쓴 요청 파일(module-request) 한 장을 처리하고 상태 파일(module-status.json)에 적는다.
# 빌드가 이 파일을 Nook.app/Contents/Resources 에 넣고 서명한다. 설치본은 그 안의 것을 실행하고, install.sh · build.sh · uninstall.sh 는 함수만 빌려 쓴다.
# 빌드하지 않고 키체인을 쓰지 않는다. 설치할 앱은 이미 서명되어 있고, 여기서는 그 서명을 확인만 한다.
#
# 시험용 환경 변수(selftest-nook.sh). 하나라도 있으면 HOME · 셸 앱 자리 · 명령이 모두 실제가 아닐 때만 실행한다(require_isolation).
#   NOOK_SHELL_APP=<경로>   셸 앱 자리. 기본 /Applications/Nook.app
#   NOOK_TEST_BIN=<폴더>    launchctl · open · osascript 같은 시스템 명령을 이 폴더의 것으로 바꾼다
#   NOOK_RELEASES_URL=<주소>  install.sh 가 앱을 받을 릴리즈 자리(app.sh)
#   NOOK_TEST_ADHOC=1       셸과 모듈이 모두 애드혹일 때 같은 인증서 확인을 건너뛴다(애드혹은 인증서가 없다)

TEST_OVERRIDES="${NOOK_SHELL_APP:-}${NOOK_TEST_BIN:-}${NOOK_TEST_ADHOC:-}${NOOK_RELEASES_URL:-}"
SHELL_APP="${NOOK_SHELL_APP:-/Applications/Nook.app}"
SHELL_BUNDLE_ID="io.github.idean3885.nook.shell"
MODULES_JSON="$SHELL_APP/Contents/Resources/modules.json"
SUPPORT="$HOME/Library/Application Support/Nook"
AGENTS="$HOME/Library/LaunchAgents"
CLI_LINK="$HOME/.local/bin/nook"
MODULE_LOCK="$SUPPORT/modules.lock"
MODULE_WORK="$SUPPORT/.modules-work"
MODULE_TRIGGER="$SUPPORT/module-request"
MODULE_STATUS="$SUPPORT/module-status.json"
# 이전 버전(모듈 구조 이전의 Nook)에서 올라오는 중이라는 표식. install.sh 가 이전 앱을 바꾸기 전에 남기고, Secrets 를 설치하거나 제거하면 지운다.
# 금고 파일은 제거해도 남으므로 이전 설치의 근거로 쓰지 않는다.
SECRETS_ID="secrets"
SECRETS_PENDING="$SUPPORT/migrate-secrets"

LAUNCHCTL="${NOOK_TEST_BIN:-/bin}/launchctl"
OPEN="${NOOK_TEST_BIN:-/usr/bin}/open"
OSASCRIPT="${NOOK_TEST_BIN:-/usr/bin}/osascript"
PGREP="${NOOK_TEST_BIN:-/usr/bin}/pgrep"
PKILL="${NOOK_TEST_BIN:-/usr/bin}/pkill"
DEFAULTS="${NOOK_TEST_BIN:-/usr/bin}/defaults"
TCCUTIL="${NOOK_TEST_BIN:-/usr/bin}/tccutil"
SECURITY="${NOOK_TEST_BIN:-/usr/bin}/security"
MODULES_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REASON=""
SAY_NAME="modules.sh"
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { echo "$SAY_NAME $(now): $*"; }
# 업데이트 작업 안에서 지금 하는 일을 적는다. Nook 이 읽어 보인다. 사람이 직접 설치할 때는 아무것도 하지 않는다.
report_stage() { [ -z "${NOOK_UPDATE_STAGE:-}" ] || echo "$1" > "$NOOK_UPDATE_STAGE"; }

# 사람에게 묻거나 알린다. 화면이 없으면 묻지 못한 것이라 취소와 같다.
confirm() {  # confirm <물음> <설명>
  "$OSASCRIPT" -e 'on run argv' \
    -e 'display dialog (item 1 of argv) & return & return & (item 2 of argv) with title "Nook" buttons {"취소", "삭제"} default button "취소" cancel button "취소" with icon caution' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1
}
tell() { "$OSASCRIPT" -e 'on run argv' -e 'display dialog (item 1 of argv) with title "Nook" buttons {"확인"} default button "확인" giving up after 600' -e 'end run' "$1" >/dev/null 2>&1 || true; }

# --- 시험용 변수의 격리

real_path() {  # real_path <경로> → 있는 조상까지 심볼릭 링크를 푼 절대 경로
  local path="$1" rest=""
  while [ ! -d "$path" ] && [ "$path" != / ] && [ "$path" != . ]; do rest="/$(basename "$path")$rest"; path="$(dirname "$path")"; done
  printf '%s%s' "$(cd "$path" && pwd -P)" "$rest"
}
inside() {  # inside <경로> <폴더> → 폴더 자신이거나 그 아래면 0. 이름이 아니라 실제 폴더로 견준다(대소문자 · 링크).
  local path; path="$(real_path "$1")"
  while :; do
    [ "$path" -ef "$2" ] && return 0
    [ "$path" = / ] && return 1
    path="$(dirname "$path")"
  done
}
test_mode() { [ -n "$TEST_OVERRIDES" ]; }
# 시험용 변수로 실제 설치본 · 실제 launchd 를 건드리거나 같은 인증서 확인을 끌 수 없게 한다.
# 실제 홈은 HOME 이 아니라 계정 정보에서 읽는다.
require_isolation() {
  test_mode || return 0
  local home place
  home="$(eval "echo ~$(id -un)")"
  if [ -z "${NOOK_TEST_BIN:-}" ] || [ -z "${NOOK_SHELL_APP:-}" ] || [ ! -d "$HOME" ] || [ "$HOME" -ef "$home" ] \
    || inside "$SHELL_APP" /Applications || inside "$SHELL_APP" "$home/Applications"; then
    say "시험용 환경 변수는 가짜 HOME · 가짜 명령 · 가짜 앱 자리와 함께만 쓴다. 실행하지 않는다." >&2
    return 1
  fi
  for place in "$SUPPORT" "$AGENTS" "$(dirname "$CLI_LINK")"; do
    inside "$place" "$HOME" || { say "시험용 HOME 이 밖을 가리킨다. 실행하지 않는다: $place" >&2; return 1; }
  done
}

# --- 모듈 목록 (원천은 Sources/NookModules/Module.swift, 빌드가 modules.json 으로 만든다)

module_field() { plutil -extract "$2.$3" raw -o - "$1" 2>/dev/null; }  # module_field <목록 파일> <번호> <이름>
module_ids() {  # module_ids <목록 파일> → 한 줄에 하나
  local i=0 id
  while id="$(module_field "$1" "$i" id)"; do printf '%s\n' "$id"; i=$((i + 1)); done
  [ "$i" -gt 0 ]
}
# 목록에 있는 id 만 받아 M_* 를 채운다. 값이 경로 · 이름으로 쓰이므로 모양도 확인한다.
load_module() {  # load_module <목록 파일> <id>
  local i=0 id
  M_ID=""
  [[ "$2" =~ ^[a-z0-9-]+$ ]] || return 1
  while id="$(module_field "$1" "$i" id)"; do
    if [ "$id" = "$2" ]; then
      M_BUNDLE_ID="$(module_field "$1" "$i" bundleID)"
      M_EXECUTABLE="$(module_field "$1" "$i" executable)"
      M_APP_NAME="$(module_field "$1" "$i" appName)"
      M_BY_AGENT="$(module_field "$1" "$i" launchedByAgent)"
      M_ON_DEMAND="$(module_field "$1" "$i" onDemand)"
      [[ "$M_BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ && "$M_EXECUTABLE" =~ ^[A-Za-z0-9]+$ && "$M_APP_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9\ ]*\.app$ ]] || return 1
      M_ID="$id"
      M_APP="$SUPPORT/$M_APP_NAME"
      M_SOURCE="$SHELL_APP/Contents/Resources/Modules/$M_ID.nookmodule"
      M_AGENT_PLIST="$AGENTS/$M_BUNDLE_ID.plist"
      return 0
    fi
    i=$((i + 1))
  done
  return 1
}
module_installed() { [ -f "$M_APP/Contents/Info.plist" ]; }

# --- 서명 확인

signed_identifier() { codesign -d --verbose=2 "$1" 2>&1 | sed -n 's/^Identifier=//p'; }
is_adhoc() { codesign -d --verbose=2 "$1" 2>&1 | grep -x 'Signature=adhoc' >/dev/null; }
same_signer() {  # same_signer <앱> <앱> → 서명 인증서가 같으면 0. 인증서가 없는 서명(애드혹)은 같다고 보지 않는다.
  local dir result=1
  dir="$(mktemp -d)" || return 1
  codesign -d --extract-certificates="$dir/a" "$1" >/dev/null 2>&1 || true
  codesign -d --extract-certificates="$dir/b" "$2" >/dev/null 2>&1 || true
  if [ -s "$dir/a0" ] && [ -s "$dir/b0" ]; then
    if cmp -s "$dir/a0" "$dir/b0"; then result=0; fi
  elif [ "${NOOK_TEST_ADHOC:-}" = 1 ] && require_isolation && is_adhoc "$1" && is_adhoc "$2"; then
    result=0
  fi
  rm -rf "${dir:?}"
  return "$result"
}
verify_shell() {  # verify_shell [앱]
  local app="${1:-$SHELL_APP}"
  codesign --verify --deep --strict "$app" 2>&1 && [ "$(signed_identifier "$app")" = "$SHELL_BUNDLE_ID" ]
}
verify_module() {  # verify_module <앱> → 온전하고, 목록의 번들 ID 이고, 셸과 같은 인증서면 0
  codesign --verify --deep --strict "$1" 2>&1 && [ "$(signed_identifier "$1")" = "$M_BUNDLE_ID" ] && same_signer "$SHELL_APP" "$1"
}

# --- 실행 · 종료

running() { "$PGREP" -U "$UID" -xq "$1"; }
wait_stopped() {  # wait_stopped <실행 파일 이름> <초>
  local i
  for ((i = 0; i < $2 * 5; i++)); do running "$1" || return 0; sleep 0.2; done
  ! running "$1"
}
wait_running() {  # wait_running <실행 파일 이름> <초>
  local i
  for ((i = 0; i < $2 * 5; i++)); do running "$1" && return 0; sleep 0.2; done
  running "$1"
}
# 앱에 종료를 요청하고 기다린다. 끝나지 않을 때만 강제로 끝낸다.
quit_app() {  # quit_app <번들 ID> <실행 파일 이름>
  running "$2" || return 0
  "$OSASCRIPT" -l JavaScript -e 'ObjC.import("AppKit"); function run(argv) { $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]).js.forEach(app => app.terminate) }' "$1" >/dev/null 2>&1 || true
  wait_stopped "$2" 5 && return 0
  say "$2 가 종료 요청에 끝나지 않아 강제로 끝낸다."
  "$PKILL" -U "$UID" -x "$2" || true
  wait_stopped "$2" 5 && return 0
  "$PKILL" -KILL -U "$UID" -x "$2" || true
  wait_stopped "$2" 2
}
registered() { "$LAUNCHCTL" print "gui/$UID/$1" >/dev/null 2>&1; }
# 내린 뒤 정말 없어질 때까지 기다린다. 남아 있을 때 다시 등록하면 launchctl 이 실패한다.
unregister() {  # unregister <라벨>
  local i
  registered "$1" || return 0
  "$LAUNCHCTL" bootout "gui/$UID/$1" 2>/dev/null || true
  for ((i = 0; i < 50; i++)); do registered "$1" || return 0; sleep 0.2; done
  return 1
}
register() { unregister "$1" && "$LAUNCHCTL" bootstrap "gui/$UID" "$2"; }  # register <라벨> <plist>

write_module_agent() {
  mkdir -p "$AGENTS" || return 1
  cat > "$M_AGENT_PLIST.new" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$M_BUNDLE_ID</string>
	<key>ProgramArguments</key>
	<array>
		<string>$M_APP/Contents/MacOS/$M_EXECUTABLE</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>MachServices</key>
	<dict>
		<key>$M_BUNDLE_ID.agent</key>
		<true/>
	</dict>
</dict>
</plist>
PLIST
  plutil -lint "$M_AGENT_PLIST.new" >/dev/null && mv -f "$M_AGENT_PLIST.new" "$M_AGENT_PLIST"
}
launch_module() {
  # 셸이 필요한 동안만 띄운다. 여기서 열면 셸이 모르는 프로세스가 된다 (#1562).
  if [ "${M_ON_DEMAND:-}" = true ]; then return 0; fi
  if [ "$M_BY_AGENT" = true ]; then
    write_module_agent && register "$M_BUNDLE_ID" "$M_AGENT_PLIST" || return 1
  else
    "$OPEN" -g "$M_APP" --args --standby || return 1
  fi
  wait_running "$M_EXECUTABLE" 10
}
stop_module() {
  # 화면 코드가 없어 앱 종료 요청을 받지 못한다. 저장할 것도 없어 바로 끝낸다.
  if [ "${M_ON_DEMAND:-}" = true ] && running "$M_EXECUTABLE"; then "$PKILL" -U "$UID" -x "$M_EXECUTABLE" || true; fi
  quit_app "$M_BUNDLE_ID" "$M_EXECUTABLE" || true
  if [ "$M_BY_AGENT" = true ]; then unregister "$M_BUNDLE_ID" || return 1; fi
  wait_stopped "$M_EXECUTABLE" 5
}

# --- 명령줄 도구 링크. 앱에 Contents/Helpers/nook 이 있는 모듈만 쓴다.

link_is_ours() {
  local target
  [ -L "$CLI_LINK" ] || return 1
  target="$(readlink "$CLI_LINK")"
  [ "$target" = "$M_APP/Contents/Helpers/nook" ] && return 0
  # 모듈 구조 이전의 Nook 이 건 링크는 Secrets 가 물려받는다.
  [ "$M_ID" = "$SECRETS_ID" ] \
    && { [ "$target" = "$SHELL_APP/Contents/Helpers/nook" ] || [ "$target" = "$HOME/Applications/Nook.app/Contents/Helpers/nook" ]; }
}
link_cli() {
  [ -x "$M_APP/Contents/Helpers/nook" ] || return 0
  if { [ -e "$CLI_LINK" ] || [ -L "$CLI_LINK" ]; } && ! link_is_ours; then
    say "$CLI_LINK 에 Nook 이 만들지 않은 파일이 있어 두었다. 명령줄 도구는 $M_APP/Contents/Helpers/nook 이다."
    return 0
  fi
  if mkdir -p "$(dirname "$CLI_LINK")" && ln -sfn "$M_APP/Contents/Helpers/nook" "$CLI_LINK"; then
    say "명령줄 도구 링크: $CLI_LINK"
  else
    say "명령줄 도구 링크를 만들지 못했다: $CLI_LINK"
  fi
}

# --- 설치 · 삭제 · 동기화. 실패하면 REASON 에 사유 코드를 남기고 1 을 돌려준다. 잠금을 쥔 채 부른다.

install_module() {  # install_module <id>
  local stage
  REASON=""
  if ! load_module "$MODULES_JSON" "$1"; then REASON=bad-request; return 1; fi
  if ! verify_shell; then REASON=bad-signature; say "$SHELL_APP 의 서명이 맞지 않는다."; return 1; fi
  # 설치 자리와 같은 볼륨에 복사하고, 그 사본을 확인한다. 확인한 것이 그대로 설치된다.
  stage="$MODULE_WORK/$M_APP_NAME.staged"
  if ! mkdir -p "$MODULE_WORK" || ! ditto "$M_SOURCE" "$stage"; then REASON=copy-failed; say "$M_ID 을 복사하지 못했다."; return 1; fi
  if ! verify_module "$stage"; then REASON=bad-signature; say "$M_ID 의 서명이 Nook 과 맞지 않는다. 설치하지 않는다."; return 1; fi
  # 여기까지는 쓰던 앱을 건드리지 않는다.
  if ! stop_module || ! swap_in "$stage"; then
    REASON=copy-failed; say "$M_ID 을 바꾸지 못했다. 이전 앱을 둔다."
    if module_installed; then launch_module || say "이전 앱을 다시 띄우지 못했다."; fi
    return 1
  fi
  link_cli
  if ! launch_module; then REASON=launch-failed; say "$M_ID 을 놓았지만 띄우지 못했다: $M_APP"; return 1; fi
  if [ "$M_ID" = "$SECRETS_ID" ]; then rm -f "$SECRETS_PENDING"; fi
  say "설치했다: $M_APP"
}
swap_in() {  # swap_in <새 앱>
  local previous="$MODULE_WORK/$M_APP_NAME.previous"
  if [ -e "$M_APP" ]; then mv "$M_APP" "$previous" || return 1; fi
  if ! mv "$1" "$M_APP"; then restore_previous; return 1; fi
}
# 바꿔치기 도중에 멈췄으면 이전 앱을 제자리로 돌린다. 새 앱이 자리에 있으면 이전 앱은 작업 폴더와 함께 지워진다.
restore_previous() {
  local previous app
  for previous in "$MODULE_WORK"/*.previous; do
    [ -e "$previous" ] || continue
    app="$SUPPORT/$(basename "$previous" .previous)"
    [ -e "$app" ] || mv "$previous" "$app" || say "이전 앱을 돌려놓지 못했다: $previous"
  done
}
remove_module() {  # remove_module <id>
  REASON=""
  if ! load_module "$MODULES_JSON" "$1"; then REASON=bad-request; return 1; fi
  remove_loaded
}
# 사람이 켜 준 macOS 권한(손쉬운 사용 · 화면 녹화)을 회수한다. 남기면 다시 설치했을 때 묻지 않고 켜진 채로 시작한다.
# macOS 가 앱을 찾을 수 있어야 하므로 앱을 지우기 전에 부른다(지운 뒤에는 「No such bundle identifier」로 실패한다). 업데이트에서는 부르지 않는다.
revoke_permissions() {  # revoke_permissions <번들 ID>
  if "$TCCUTIL" reset All "$1" >/dev/null 2>&1; then say "macOS 권한을 회수했다: $1"; return 0; fi
  say "macOS 권한을 회수하지 못했다: $1. 시스템 설정 「개인정보 보호 및 보안」의 손쉬운 사용 · 화면 녹화 목록에 남아 있으면 「-」로 지운다."
}
# 앱이 자기 데이터를 지우는 약속(--remove-data, Sources/NookModules/ModuleRemoval.swift)을 아는 번들. 설치된 것이 없거나 이전 버전이면 Nook 안의 것을 쓴다.
# 약속을 모르는 앱에 부르면 지우지 않고 평소처럼 떠 버리므로, 번들 정보의 표시를 먼저 본다.
removal_app() {
  local app
  for app in "$M_APP" "$M_SOURCE"; do
    [ "$(plutil -extract NookRemovesData raw -o - "$app/Contents/Info.plist" 2>/dev/null)" = true ] || continue
    printf '%s' "$app"; return 0
  done
  return 1
}
can_remove() {
  if [ ! -e "$M_APP" ] || removal_app >/dev/null; then return 0; fi
  REASON=old-app; say "$M_APP_NAME 이 이전 버전이라 자기 데이터를 지우지 못한다. install.sh 로 업데이트한 뒤 다시 삭제한다."
  return 1
}
# macOS 가 번들 ID 로 만든 것(화면 설정 · 캐시)을 지운다.
forget_app() {  # forget_app <번들 ID>
  "$DEFAULTS" delete "$1" >/dev/null 2>&1 || true
  rm -f "${HOME:?}/Library/Preferences/${1:?}.plist"
  rm -rf "${HOME:?}/Library/Caches/${1:?}" "${HOME:?}/Library/HTTPStorages/${1:?}" "${HOME:?}/Library/Saved Application State/${1:?}.savedState"
}
# 모듈의 설정 중 Nook 이 가진 것: 바꾼 단축키(HotKeySettings), 메뉴 막대에 보일 Monitor 의 항목과 주기(ShellDelegate).
forget_in_shell() {
  local key
  if [ -f "$SUPPORT/hotkeys.json" ]; then plutil -remove "overrides.$M_ID" "$SUPPORT/hotkeys.json" >/dev/null 2>&1 || true; fi
  [ "$M_ID" = monitor ] || return 0
  for key in menuBarMetrics menuBarMetricsInterval; do "$DEFAULTS" delete "$SHELL_BUNDLE_ID" "$key" >/dev/null 2>&1 || true; done
}
remove_loaded() {  # M_* 에 채워진 모듈을 지운다. uninstall.sh 도 이것을 쓴다.
  local app
  can_remove || return 1
  if ! stop_module; then REASON=quit-failed; say "$M_ID 이 끝나지 않는다."; return 1; fi
  # 앱이 어디에도 없으면 남은 등록 · 링크만 지운다.
  if app="$(removal_app)" && ! "$app/Contents/MacOS/$M_EXECUTABLE" --remove-data </dev/null; then
    REASON=data-failed; say "$M_ID 이 자기 데이터를 지우지 못했다. 앱을 그대로 둔다."
    if module_installed; then launch_module || say "$M_ID 을 다시 띄우지 못했다."; fi
    return 1
  fi
  if [ -e "$M_APP" ]; then revoke_permissions "$M_BUNDLE_ID"; fi
  forget_app "$M_BUNDLE_ID"
  forget_in_shell
  if link_is_ours; then rm -f "$CLI_LINK"; fi
  if [ "$M_BY_AGENT" = true ]; then rm -f "$M_AGENT_PLIST"; fi
  if [ "$M_ID" = "$SECRETS_ID" ]; then rm -f "$SECRETS_PENDING"; fi
  # 이름을 바꿔 작업 폴더로 빼고, 작업 폴더를 지울 때 함께 지운다. 지우다 멈춰도 반만 남은 앱이 설치된 것으로 보이지 않는다.
  if [ -e "$M_APP" ]; then
    if ! mkdir -p "$MODULE_WORK" || ! mv "$M_APP" "$MODULE_WORK/$M_APP_NAME.removed.$(date +%s)"; then
      REASON=copy-failed; say "$M_APP 을 지우지 못했다."; return 1
    fi
  fi
  say "삭제했다: $M_APP"
}
sync_modules() {
  local ids id failed=0
  ids="$(module_ids "$MODULES_JSON")" || { REASON=bad-signature; say "모듈 목록이 없다: $MODULES_JSON"; return 1; }
  for id in $ids; do
    load_module "$MODULES_JSON" "$id" || { failed=1; say "모듈 목록의 모양이 다르다: $id"; continue; }
    module_installed || { [ "$id" = "$SECRETS_ID" ] && [ -f "$SECRETS_PENDING" ]; } || continue
    install_module "$id" || { failed=1; say "$id 실패: $REASON"; }
  done
  [ "$failed" -eq 0 ]
}

# --- 잠금

lock_holder() { local pid; pid="$(cat "$MODULE_LOCK/pid" 2>/dev/null)" && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; }
wait_unlocked() {  # wait_unlocked <초>
  local i
  for ((i = 0; i < $1; i++)); do lock_holder || return 0; sleep 1; done
  ! lock_holder
}
acquire_lock() {  # acquire_lock <기다릴 초>
  local i
  mkdir -p "$SUPPORT" || return 1
  for ((i = 0; i <= $1; i++)); do
    if mkdir "$MODULE_LOCK" 2>/dev/null; then echo $$ > "$MODULE_LOCK/pid"; return 0; fi
    sleep 1
    # 쥔 프로세스가 없으면(강제 종료로 남은 잠금) 치우고 다시 잡는다. 위의 1초가 방금 만든 잠금이 pid 를 적을 틈이다.
    lock_holder || rm -rf "${MODULE_LOCK:?}"
  done
  return 1
}
clean_work() { restore_previous; rm -rf "${MODULE_WORK:?}"; }
LOCK_HELD=0
# 잠금을 쥐고, 앞선 실행이 남긴 것을 정리한다.
hold_lock() {
  acquire_lock 60 || { say "다른 모듈 작업이 끝나지 않는다."; return 1; }
  LOCK_HELD=1
  clean_work
}
release_lock() {
  [ "$LOCK_HELD" = 1 ] || return 0
  clean_work
  rm -rf "${MODULE_LOCK:?}"
  LOCK_HELD=0
}
# 어떻게 끝나도 이전 앱을 되돌리고 결과를 남긴다.
on_exit() {
  if [ "$JOB_ACTIVE" = 1 ]; then write_status failed interrupted; fi
  release_lock
}

# --- launchd 작업

JOB_ACTIVE=0
write_status() {  # write_status <state> [사유]
  local tmp="$MODULE_STATUS.$$.tmp"
  {
    printf '{"request":"%s","state":"%s"' "${REQUEST:-unknown}" "$1"
    [ -n "$ACTION" ] && printf ',"action":"%s"' "$ACTION"
    [ -n "$MODULE" ] && printf ',"module":"%s"' "$MODULE"
    [ -n "${2:-}" ] && printf ',"reason":"%s"' "$2"
    printf '}\n'
  } > "$tmp" && mv -f "$tmp" "$MODULE_STATUS"
}
# 요청을 옮겨 읽는다(읽기와 지우기가 한 번에 일어난다). 요청이 없으면 launchd 가 지운 변경을 보고 다시 띄운 것이라 할 일이 없다.
take_request() {
  local work="$SUPPORT/.module-request.processing"
  mv -f "$MODULE_TRIGGER" "$work" 2>/dev/null || return 1
  REQUEST="$(plutil -extract request raw -o - "$work" 2>/dev/null)"
  ACTION="$(plutil -extract action raw -o - "$work" 2>/dev/null)"
  MODULE="$(plutil -extract module raw -o - "$work" 2>/dev/null)"
  rm -f "$work"
  # 상태 파일에 그대로 옮기는 값은 모양을 확인한 것만 쓴다.
  [[ "$REQUEST" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || REQUEST=""
  case "$ACTION" in install|remove|uninstall) ;; *) ACTION="" ;; esac
  load_module "$MODULES_JSON" "$MODULE" || MODULE=""
}
# Nook 전체 삭제 (#1565). 성공하면 상태를 적지 않고 끝난다. 읽을 Nook 이 없다.
uninstall_job() {
  # 지울 파일을 먼저 다 읽는다. 이 스크립트가 든 앱도 지운다.
  # shellcheck source=uninstall.sh
  . "$MODULES_HERE/uninstall.sh" || { REASON=interrupted; return 1; }
  if ! uninstall_apps; then MODULE="$M_ID"; return 1; fi
  remove_nook || return 1
  JOB_ACTIVE=0
  finish_uninstall
  exit 0
}
run_job() {
  local code=0
  # 일하는 동안 온 요청은 launchd 가 다시 띄우기를 기다리지 않고 이어서 처리한다.
  while take_request; do
    JOB_ACTIVE=1
    code=0
    # 잠금을 기다리기 전에 시작을 알린다. 셸은 시작 소식이 없으면 작업이 응답하지 않는 것으로 본다.
    write_status running
    say "요청 ${REQUEST:-unknown}: ${ACTION:--} ${MODULE:--}"
    if [ -z "$REQUEST" ] || [ -z "$ACTION" ] || { [ -z "$MODULE" ] && [ "$ACTION" != uninstall ]; }; then
      REASON=bad-request; code=65
    elif ! hold_lock; then
      REASON=interrupted; code=1
    elif [ "$ACTION" = uninstall ]; then
      uninstall_job || code=1
      release_lock
    else
      "${ACTION}_module" "$MODULE" || code=1
      release_lock
    fi
    if [ "$code" -eq 0 ]; then write_status succeeded; else write_status failed "$REASON"; say "실패: $REASON"; fi
    JOB_ACTIVE=0
  done
  return "$code"
}

main() {
  set -uo pipefail
  umask 077
  require_isolation || exit 64
  case "${1:-}:$#" in
    install:2|remove:2|sync:1|job:1) ;;
    *) echo "modules.sh install <id> | remove <id> | sync | job" >&2; exit 64 ;;
  esac
  # 목록에 없는 id 면 아무것도 만들지 않고 끝낸다.
  case "$1" in install|remove) load_module "$MODULES_JSON" "$2" || { say "모르는 모듈이다." >&2; exit 65; } ;; esac
  mkdir -p "$SUPPORT" || exit 1
  trap on_exit EXIT
  trap 'exit 143' TERM INT HUP
  local code=0
  if [ "$1" = remove ] && ! confirm "${M_APP_NAME%.app} 를 삭제하시겠습니까?" "저장한 내용과 설정도 함께 삭제합니다. 되살릴 수 없습니다."; then
    say "취소했다. 아무것도 지우지 않았다."; exit 1
  fi
  if [ "$1" = job ]; then run_job || code=$?; exit "$code"; fi
  hold_lock || exit 1
  case "$1" in
    install) install_module "$2" || code=1 ;;
    remove) remove_module "$2" || code=1 ;;
    sync) sync_modules || code=1 ;;
  esac
  if [ "$code" -ne 0 ]; then say "실패: $1 ${REASON}"; fi
  exit "$code"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
