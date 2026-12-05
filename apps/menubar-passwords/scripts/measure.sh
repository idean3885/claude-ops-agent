#!/usr/bin/env bash
# ADR-0051 「실측」 1~3 을 자동으로 판정하고 끝에 결과 표를 낸다. AI 가 실행한다.
# 이 스크립트에서 뜨는 확인 대화상자는 실측 1ⓑ 의 보정 1회만 「허용」(키체인 암호 입력)이고 나머지는 모두 거부한다.
# 실측 3 은 순서가 있다. AI 가 measure.sh --prepare(지금 설치본이 재설치용 더미 항목을 만든다) → install.sh(같은 인증서로 다시 빌드 · 설치)
# → measure.sh 순으로 실행한다. 실측 3 은 이전 빌드가 만든 그 항목을 새 빌드가 확인 없이 읽는지 보고 지운다. 이 스크립트는 설치하지 않는다.
# 서명 키 확인(실측 4)은 measure-signing.sh 가 따로 본다. measure.sh --signing 도 그 스크립트를 실행한다.
# 값은 더미("measure-dummy-value")이고 앱 하위 명령은 바이트 수 · 결과 코드만 낸다.
# 키체인 명령 비교군은 실행하지 않는다(에이전트 세션의 훅이 그 명령을 막는다). 사람이 별도 터미널에서 실행할 한 줄만 낸다.
#   bash measure.sh [--prepare | --signing | --only-1b]   --only-1b: 실측 1ⓑ(보정 1회 + 거부 3회)만 실행한다
#   MENUBAR_APP_APP=<.app 경로>   기본 ~/Applications/MenubarPasswords.app
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODE=run
case "${1:-}" in
  "") ;;
  --prepare) MODE=prepare ;;
  --only-1b) MODE=only1b ;;
  --signing) exec bash "$HERE/measure-signing.sh" ;;
  *) echo "measure.sh: 모르는 옵션: $1 (쓸 수 있는 것: --prepare, --signing, --only-1b)" >&2; exit 64 ;;
esac
APP="${MENUBAR_APP_APP:-$HOME/Applications/MenubarPasswords.app}"
BIN="$APP/Contents/MacOS/MenubarPasswords"
ENTITLEMENTS="$HERE/../support/MenubarPasswords.entitlements"
SERVICE="ops-agent.menubar-passwords"
HOST="measure.invalid"
# 재설치 전 빌드가 만들고 재설치 뒤 빌드가 읽는 항목. --prepare 가 만들고 실측 3 이 지운다.
PERSIST_HOST="measure-persist.invalid"
ROWS=()

# 시간 판정.
# - 확인 없이 읽는 호출은 키체인 조회 한 번이라 1초 안에 끝난다. 3초는 첫 실행의 코드 서명 검사 지연을 덮는 여유다.
# - 확인 대화상자를 거친 호출은 사람이 보고 누를 때까지 막힌다. 사람의 반응이 1초 안에 끝나는 일은 없다고 본다.
# 그래서 실패 결과는 경과 시간으로 둘로 나눈다. 1초 이상이면 대화상자에서 거부된 것, 1초 미만이면 대화상자 없이 막힌 것이다.
# 뒤의 경우는 「확인을 묻는다」를 보여 주지 못하므로 통과로 세지 않고 결과 코드와 함께 「판정 불가」로 남긴다.
# 값이 나온 경우도 둘로 나눈다. 1초 이상이면 대화상자에서 허용을 누른 것이라 그 실측은 무효(재실측)이고,
# 1초 미만이면 대화상자 없이 값이 나온 것이라 실패다.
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

# 회차마다 종료 코드 · 바이트 수 · 경과 시간을 기록한다.
judge_get() {  # judge_get <번호> <비교군> <회차> <실행 파일> <호스트> <기대: read|deny>
  local started out code seconds bytes result verdict
  started="$(now)"
  out="$("$4" --measure-get "$5" 2>&1)"; code=$?
  seconds="$(elapsed_since "$started")"
  bytes="$(field bytes "$out")"; bytes="${bytes:-0}"
  result="$(field result "$out")"
  if [ "$6" = "read" ]; then
    verdict="실패"
    if [ "$code" -eq 0 ] && [ "$bytes" -gt 0 ] && seconds_below "$seconds" "$READ_LIMIT_SECONDS"; then verdict="통과"; fi
  elif [ "$code" -eq 0 ] || [ "$bytes" -gt 0 ]; then
    if seconds_below "$seconds" "$PROMPT_MIN_SECONDS"; then
      verdict="실패(확인 없이 값이 나왔다)"
    else
      verdict="무효(허용을 누름 · 재실측)"
    fi
  elif seconds_below "$seconds" "$PROMPT_MIN_SECONDS"; then
    verdict="판정 불가(대화상자 없이 막혔다)"
  else
    verdict="통과"
  fi
  echo "    $2 · $3 회차: 종료 $code · ${bytes}바이트 · ${seconds}초 · $result → $verdict"
  ROWS+=("| $1 | $2 | $3 | 종료 $code · ${bytes}바이트 · ${seconds}초 · $result | $verdict |")
}

get_rounds() {  # get_rounds <번호> <비교군> <실행 파일> : 앱이 만든 더미 항목(HOST)을 확인 없이 3회 읽는다
  local round
  for round in 1 2 3; do judge_get "$1" "$2" "$round" "$3" "$HOST" read; done
}

# 실측 1ⓑ 는 경과 시간으로 누른 버튼을 추정하지 않는다. 회차마다 세 기록으로 판정한다.
# - 대화상자: 사본이 도는 동안 키체인 확인 대화상자(SecurityAgent 윈도우)가 화면에 있었는가 (앱의 --measure-watch-dialog)
# - 결과: 사본의 종료 코드 · 바이트 수 · 결과 코드
# - 신뢰 앱 수: 회차 뒤 그 항목의 복호화 신뢰 앱 수. 1 그대로면 「허용」 1회, 늘면 「항상 허용」 (앱의 --measure-acl)
#   대화상자 있음 + 값 없음        → 거부 → 통과
#   대화상자 있음 + 값 + 신뢰 앱 1  → 허용 → 무효(재실측)
#   대화상자 있음 + 값 + 신뢰 앱 2+ → 항상 허용 → 무효(재실측)
#   대화상자 없음 + 값              → 확인 없이 읽힘 → 실패 (1회라도 실패면 ADR-0051 을 다시 연다)
#   대화상자 없음 + 값 없음          → 판정 불가
# 보정 회차는 사람이 일부러 「허용」을 누른다. 대화상자 기록이 잡히는지(계측의 검출력) 본다.
record_round() {  # record_round <번호> <비교군> <회차 이름> <사본 실행 파일> <기대: allow|deny>
  local host="measure-$3.invalid" out code started seconds bytes result dialog acl verdict cpid
  if ! "$BIN" --measure-put "$host" >/dev/null; then
    ROWS+=("| $1 | $2 | $3 | 더미 항목 생성 실패 | 판정 불가 |"); return
  fi
  out="$WORK/get-$3.out"
  started="$(now)"
  ( "$4" --measure-get "$host" >"$out" 2>&1; echo $? >"$out.code" ) &
  cpid=$!
  dialog="$("$BIN" --measure-watch-dialog "$cpid")"
  wait "$cpid"
  seconds="$(elapsed_since "$started")"
  code="$(cat "$out.code")"
  bytes="$(field bytes "$(cat "$out")")"; bytes="${bytes:-0}"
  result="$(field result "$(cat "$out")")"
  acl="$(field decrypt-apps "$("$BIN" --measure-acl "$host")")"
  local seen; seen="$(field seen "$dialog")"
  if [ "$seen" = "true" ]; then
    if [ "$code" -ne 0 ] && [ "$bytes" -eq 0 ]; then
      verdict="거부"
    elif [ "${acl:-0}" -ge 2 ] 2>/dev/null; then
      verdict="항상 허용"
    else
      verdict="허용"
    fi
  elif [ "$code" -eq 0 ] || [ "$bytes" -gt 0 ]; then
    verdict="실패(대화상자 없이 값을 받았다)"
  else
    verdict="판정 불가(대화상자 없이 막혔다)"
  fi
  case "$5:$verdict" in
    deny:거부) verdict="통과(거부)" ;;
    deny:허용|deny:"항상 허용") verdict="무효($verdict · 재실측)" ;;
    allow:허용) verdict="보정 통과(대화상자 기록됨)" ;;
    allow:"항상 허용") verdict="보정 통과(항상 허용을 누름)" ;;
    allow:거부) verdict="보정 통과(거부를 누름 · 대화상자 기록됨)" ;;
  esac
  "$BIN" --measure-delete "$host" >/dev/null 2>&1 || echo "    더미 항목 $host 를 지우지 못했다. 키체인 접근에서 $SERVICE · $host 항목을 지운다."
  echo "    $2 · $3: 종료 $code · ${bytes}바이트 · ${seconds}초 · $result · 대화상자 $dialog · 신뢰 앱 ${acl:-?} → $verdict"
  ROWS+=("| $1 | $2 | $3 | 종료 $code · ${bytes}바이트 · ${seconds}초 · $result · 대화상자 $(field seen "$dialog")(최대 높이 $(field max-height "$dialog")) · 신뢰 앱 ${acl:-?} | $verdict |")
}

measure_1b() {
  echo "-- ⓑ 애드혹 서명한 같은 이름의 사본. 보정 1회(허용) + 본 측정 3회(거부)"
  ADHOC_APP="$WORK/adhoc/MenubarPasswords.app"
  mkdir -p "$WORK/adhoc"
  if ! { ditto "$APP" "$ADHOC_APP" \
    && codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign - "$ADHOC_APP" >/dev/null 2>&1; }; then
    echo "    애드혹 사본을 만들지 못했다."
    ROWS+=("| 1 | 애드혹 사본 | - | 사본 서명 실패 | 판정 불가 |"); return
  fi
  local copy="$ADHOC_APP/Contents/MacOS/MenubarPasswords" signature started out code seconds
  signature="$(codesign -dv "$ADHOC_APP" 2>&1 | grep -E '^(Signature|CDHash)=' | tr '\n' ' ')"
  echo "    사본 서명: $signature"
  ROWS+=("| 1 | 애드혹 사본 서명 | - | $signature | 기록 |")
  # 대조군: 사본으로 없는 항목을 조회한다. 키체인 접근 목록을 거치지 않는 호출이 걸리는 시간(첫 실행 비용)이다.
  started="$(now)"
  out="$("$copy" --measure-get measure-absent.invalid 2>&1)"; code=$?
  seconds="$(elapsed_since "$started")"
  echo "    대조군(없는 항목 조회): 종료 $code · ${seconds}초 · $(field result "$out")"
  ROWS+=("| 1 | 애드혹 사본 · 없는 항목(실행 비용 대조군) | - | 종료 $code · ${seconds}초 · $(field result "$out") | 기록 |")
  echo "    [사람] 보정: 지금 뜨는 확인 대화상자에서 「허용」을 누른다(「항상 허용」 아님)."
  record_round 1 "애드혹 사본" calibrate "$copy" allow
  local round
  for round in 1 2 3; do
    echo "    [사람] $round/3: 지금 뜨는 확인 대화상자에서 「거부」를 누른다. 암호를 물어도 넣지 말고 거부한다."
    record_round 1 "애드혹 사본" "$round" "$copy" deny
  done
}

cleanup() {
  if [ -x "$BIN" ]; then
    for host in "$HOST" "$PERSIST_HOST" measure-calibrate.invalid measure-1.invalid measure-2.invalid measure-3.invalid; do
      "$BIN" --measure-delete "$host" >/dev/null 2>&1 || true
    done
  fi
  rm -rf "$WORK"
}

if [ ! -x "$BIN" ]; then
  echo "measure.sh: $APP 이 없다. 먼저 install.sh 로 설치한다." >&2
  exit 1
fi

if [ "$MODE" = prepare ]; then
  if "$BIN" --measure-put "$PERSIST_HOST"; then
    echo "measure.sh --prepare: 지금 설치본으로 $PERSIST_HOST 더미 항목을 만들었다. 이어서 install.sh → measure.sh 를 실행한다."
    exit 0
  fi
  echo "measure.sh --prepare: 더미 항목을 만들지 못했다." >&2
  exit 1
fi
WORK="$(mktemp -d)"
trap cleanup EXIT

print_rows() {
  echo
  echo "== 결과 (macOS $(sw_vers -productVersion) $(sw_vers -buildVersion), $(date +%Y-%m-%d)) =="
  echo
  echo "| 번호 | 비교군 | 회차 | 결과 | 판정 |"
  echo "|------|--------|------|------|------|"
  for row in "${ROWS[@]+"${ROWS[@]}"}"; do echo "$row"; done
}

if [ "$MODE" = only1b ]; then
  echo "ADR-0051 실측 1ⓑ 만 실행한다. 서비스 $SERVICE, 값은 더미다."
  measure_1b
  print_rows
  exit 0
fi

echo "ADR-0051 실측. 서비스 $SERVICE, 호스트 $HOST, 값은 더미다."
echo "이 스크립트에서 뜨는 확인 대화상자는 실측 1ⓑ 보정 1회만 허용하고 나머지는 모두 거부한다."
echo
echo "== 준비: 앱 자신으로 더미 항목을 만든다 =="
if ! "$BIN" --measure-put "$HOST"; then
  echo "measure.sh: 더미 항목을 만들지 못했다." >&2
  exit 1
fi

echo
echo "== 실측 1: 앱이 만든 항목을 다른 프로그램이 확인 없이 읽는가 =="
echo "-- ⓐ 앱 자신 3회(확인 없이 ${READ_LIMIT_SECONDS}초 안에 읽혀야 한다)"
get_rounds 1 "앱 자신" "$BIN"

measure_1b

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
echo "== 실측 3: 같은 인증서로 다시 빌드 · 설치한 앱이 접근 허용과 손쉬운 사용 권한을 유지하는가 =="
echo "    전제: measure.sh --prepare → install.sh 순으로 실행해 두었다."
echo "-- ⓐ 이전 빌드가 만든 항목을 새 빌드로 3회(확인 없이 읽혀야 한다)"
# 이전 빌드가 만든 항목이 없으면 이 판정은 새 빌드가 만든 항목을 읽는 실측 1ⓐ 와 같아져 아무것도 보이지 못한다.
# 앱 하위 명령은 항목이 없으면 종료 2(result=not-found), 읽지 못하면 종료 1 이다. 읽지 못한 것은 실측 3 의 실패다.
probe="$("$BIN" --measure-get "$PERSIST_HOST" 2>&1)"; probe_code=$?
if [ "$probe_code" -eq 0 ]; then
  for round in 1 2 3; do judge_get 3 "같은 인증서 재빌드" "$round" "$BIN" "$PERSIST_HOST" read; done
elif [ "$probe_code" -eq 2 ]; then
  echo "    $PERSIST_HOST 항목이 없다. measure.sh --prepare → install.sh → measure.sh 순으로 다시 실행한다."
  ROWS+=("| 3 | 같은 인증서 재빌드 | - | 이전 빌드 항목 없음 | 판정 불가 |")
else
  echo "    재빌드한 앱이 이전 빌드 항목을 읽지 못했다: 종료 $probe_code · $(field result "$probe") → 실패"
  ROWS+=("| 3 | 같은 인증서 재빌드 | 1 | 종료 $probe_code · $(field result "$probe") | 실패 |")
fi
trusted="$(field accessibility "$(run_as_app "$APP" --check-accessibility)")"
verdict="실패"; [ "$trusted" = "true" ] && verdict="통과"
echo "    손쉬운 사용 권한 유지: ${trusted:-?} → $verdict"
ROWS+=("| 3 | 같은 인증서 재빌드 · 손쉬운 사용 | 1 | accessibility=${trusted:-?} | $verdict |")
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
