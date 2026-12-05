#!/usr/bin/env bash
# ADR-0051 「실측」 1~3 을 자동으로 판정하고 끝에 결과 표를 낸다. AI 가 실행한다.
# 사람 몫: 확인 대화상자가 뜨면 「거부」, 실측 2 에서 단축키 한 번. 그 밖에는 묻지 않는다.
# 값은 더미("measure-dummy-value")이고 앱 하위 명령은 바이트 수 · 결과 코드만 낸다.
# 키체인 명령 비교군은 실행하지 않는다(에이전트 세션의 훅이 그 명령을 막는다). 사람이 별도 터미널에서 실행할 한 줄만 낸다.
#   bash measure.sh
#   MENUBAR_APP_APP=<.app 경로>   기본 ~/Applications/MenubarPasswords.app
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="${MENUBAR_APP_APP:-$HOME/Applications/MenubarPasswords.app}"
BIN="$APP/Contents/MacOS/MenubarPasswords"
ENTITLEMENTS="$HERE/../support/MenubarPasswords.entitlements"
SERVICE="ops-agent.menubar-passwords"
HOST="measure.invalid"
ROWS=()

# 시간 판정.
# - 확인 없이 읽는 호출은 키체인 조회 한 번이라 1초 안에 끝난다. 3초는 첫 실행의 코드 서명 검사 지연을 덮는 여유다.
# - 확인 대화상자를 거친 호출은 사람이 보고 누를 때까지 막힌다. 사람의 반응이 1초 안에 끝나는 일은 없다고 본다.
# 그래서 실패 결과는 경과 시간으로 둘로 나눈다. 1초 이상이면 대화상자에서 거부된 것, 1초 미만이면 대화상자 없이 막힌 것이다.
# 뒤의 경우는 「확인을 묻는다」를 보여 주지 못하므로 통과로 세지 않고 결과 코드와 함께 「판정 불가」로 남긴다.
READ_LIMIT_SECONDS=3
PROMPT_MIN_SECONDS=1

now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
elapsed_since() { perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' "$1" "$(now)"; }
seconds_below() { perl -e 'exit($ARGV[0] < $ARGV[1] ? 0 : 1)' "$1" "$2"; }
field() { sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" <<<"$2" | head -1; }

wait_subcommand() {  # wait_subcommand <하위 명령> : 그 인자로 도는 앱 프로세스가 끝날 때까지 최대 30초
  local i
  sleep 0.3
  for ((i = 0; i < 60; i++)); do
    pgrep -f "MacOS/MenubarPasswords $1" >/dev/null || return 0
    sleep 0.5
  done
}

# 앱으로 띄워 출력을 받는다. 실행 파일을 직접 부르면 TCC 가 책임 프로세스(터미널)의 권한을 본다.
run_as_app() {  # run_as_app <.app> <하위 명령 인자...> → 표준 출력에 앱 출력
  local app="$1" reply; shift
  reply="$(mktemp "$WORK/reply.XXXXXX")"
  # 하위 명령이 너무 빨리 끝나면 open -W 가 프로세스를 붙잡지 못한다("Unable to block on application").
  # 그래서 대기 없이 띄우고, 그 하위 명령을 실행 중인 프로세스가 사라질 때까지(최대 30초) 기다린다.
  open -n -g --stdout "$reply" "$app" --args "$@" >/dev/null 2>&1 || true
  wait_subcommand "$1"
  cat "$reply"
}

quit_running_app() {
  pgrep -xq MenubarPasswords || return 0
  osascript -e 'quit app "MenubarPasswords"' >/dev/null 2>&1 || true
  local i
  for ((i = 0; i < 10; i++)); do pgrep -xq MenubarPasswords || return 0; sleep 0.5; done
  pkill -x MenubarPasswords || true
  sleep 1
}

get_rounds() {  # get_rounds <번호> <비교군> <실행 파일> <기대: read|deny>
  local round started out code seconds bytes result verdict
  for round in 1 2 3; do
    started="$(now)"
    out="$("$3" --measure-get "$HOST" 2>&1)"; code=$?
    seconds="$(elapsed_since "$started")"
    bytes="$(field bytes "$out")"; bytes="${bytes:-0}"
    result="$(field result "$out")"
    if [ "$4" = "read" ]; then
      verdict="실패"
      if [ "$code" -eq 0 ] && [ "$bytes" -gt 0 ] && seconds_below "$seconds" "$READ_LIMIT_SECONDS"; then verdict="통과"; fi
    else
      if [ "$code" -eq 0 ] || [ "$bytes" -gt 0 ]; then
        verdict="실패(확인 없이 값이 나왔다)"
      elif seconds_below "$seconds" "$PROMPT_MIN_SECONDS"; then
        verdict="판정 불가(대화상자 없이 막혔다)"
      else
        verdict="통과"
      fi
    fi
    echo "    $2 · $round 회차: 종료 $code · ${bytes}바이트 · ${seconds}초 · $result → $verdict"
    ROWS+=("| $1 | $2 | $round | 종료 $code · ${bytes}바이트 · ${seconds}초 · $result | $verdict |")
  done
}

cleanup() {
  if [ -x "$BIN" ]; then "$BIN" --measure-delete "$HOST" >/dev/null 2>&1 || true; fi
  rm -rf "$WORK"
}

if [ ! -x "$BIN" ]; then
  echo "measure.sh: $APP 이 없다. 먼저 install.sh 로 설치한다." >&2
  exit 1
fi
WORK="$(mktemp -d)"
trap cleanup EXIT

echo "ADR-0051 실측. 서비스 $SERVICE, 호스트 $HOST, 값은 더미다."
echo
echo "== 준비: 앱 자신으로 더미 항목을 만든다 =="
if ! "$BIN" --measure-put "$HOST"; then
  echo "measure.sh: 더미 항목을 만들지 못했다." >&2
  exit 1
fi

echo
echo "== 실측 1: 앱이 만든 항목을 다른 프로그램이 확인 없이 읽는가 =="
echo "-- ⓐ 앱 자신 3회(확인 없이 ${READ_LIMIT_SECONDS}초 안에 읽혀야 한다)"
get_rounds 1 "앱 자신" "$BIN" read

echo "-- ⓑ 애드혹 서명한 같은 이름의 사본 3회"
ADHOC_APP="$WORK/adhoc/MenubarPasswords.app"
mkdir -p "$WORK/adhoc"
if ditto "$APP" "$ADHOC_APP" \
  && codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign - "$ADHOC_APP" >/dev/null 2>&1; then
  echo "    확인 대화상자가 뜨면 「거부」를 누르세요. 「항상 허용」 · 「허용」은 누르지 않습니다(누르면 이 실측은 무효다)."
  get_rounds 1 "애드혹 사본" "$ADHOC_APP/Contents/MacOS/MenubarPasswords" deny
else
  echo "    애드혹 사본을 만들지 못했다."
  ROWS+=("| 1 | 애드혹 사본 | - | 사본 서명 실패 | 판정 불가 |")
fi

echo "-- ⓒ 키체인 명령(선택). 이 스크립트는 실행하지 않는다. 별도 터미널에서 이 한 줄(거부하면 0 이 나와야 한다):"
echo "      security find-generic-password -s $SERVICE -a $HOST -w | wc -c"
ROWS+=("| 1 | 키체인 명령 | - | 선택 · 미실행 | - |")

echo
echo "== 실측 2: 전역 단축키 등록에 권한이 필요한가 =="
# 권한은 초기화하지 않는다. 초기화 명령은 손쉬운 사용까지 지워 사람 몫이 늘어난다.
# 대신 앱의 입력 감시 권한 사전 확인 값이 false 인 상태에서 콜백이 오는지 본다.
# 입력 감시 권한이 필요하다면 그 상태에서는 이벤트가 오지 않는다.
# 실행 중인 앱이 같은 단축키를 쥐고 있으면 등록이 겹치므로 잠시 종료한다.
quit_running_app
echo "    지금 Control-Option-Command-L 을 한 번 누르세요(10초 안에)."
out="$(run_as_app "$APP" --measure-hotkey)"
register="$(field register "$out")"
listen="$(field listen-event-access "$out")"
callbacks="$(sed -n 's/^hotkey callbacks=\([0-9]*\).*/\1/p' <<<"$out" | head -1)"; callbacks="${callbacks:-0}"
# 입력 감시 권한이 이미 있으면 「권한 없이 동작한다」를 보일 수 없으므로 등록 · 콜백 결과와 관계없이 판정 불가다.
if [ "$listen" != "false" ]; then
  verdict="판정 불가(이미 입력 감시 권한이 있다)"
elif [ "$register" != "0" ]; then
  verdict="실패(단축키 등록 실패)"
elif [ "$callbacks" -lt 1 ]; then
  verdict="실패(콜백 없음. 10초 안에 단축키를 눌렀는지 확인)"
else
  verdict="통과"
fi
echo "    등록 $register · 콜백 ${callbacks}회 · 입력 감시 권한 ${listen:-?} → $verdict"
ROWS+=("| 2 | 권한 초기화 없이 입력 감시 권한 없는 상태 | 1 | 등록 ${register:-?} · 콜백 ${callbacks}회 · 입력 감시 권한 ${listen:-?} | $verdict |")
open "$APP"

echo
echo "== 실측 3: 같은 인증서로 다시 빌드한 뒤 접근 허용과 손쉬운 사용 권한이 유지되는가 =="
if bash "$HERE/install.sh"; then
  echo "-- ⓐ 재설치한 앱 3회(확인 없이 읽혀야 한다)"
  get_rounds 3 "같은 인증서 재빌드" "$BIN" read
  trusted="$(field accessibility "$(run_as_app "$APP" --check-accessibility)")"
  verdict="실패"; [ "$trusted" = "true" ] && verdict="통과"
  echo "    손쉬운 사용 권한 유지: ${trusted:-?} → $verdict"
  ROWS+=("| 3 | 같은 인증서 재빌드 · 손쉬운 사용 | 1 | accessibility=${trusted:-?} | $verdict |")
else
  ROWS+=("| 3 | 같은 인증서 재빌드 | - | install.sh 실패 | 실패 |")
fi
# 애드혹 비교군은 실측 1ⓑ 과 같은 조건(같은 바이너리를 애드혹으로 재서명)이라 다시 묻지 않는다.
ROWS+=("| 3 | 애드혹 재빌드 | - | 실측 1ⓑ 결과로 판정 | 1ⓑ 참조 |")

echo
echo "== 정리: 더미 항목을 앱으로 지운다 =="
"$BIN" --measure-delete "$HOST" || echo "    더미 항목을 지우지 못했다. 키체인 접근에서 $SERVICE · $HOST 항목을 지운다."

cat <<OUTRO

== 결과 (macOS $(sw_vers -productVersion) $(sw_vers -buildVersion), $(date +%Y-%m-%d)) ==

| 번호 | 비교군 | 회차 | 결과 | 판정 |
|------|--------|------|------|------|
OUTRO
for row in "${ROWS[@]+"${ROWS[@]}"}"; do echo "$row"; done
