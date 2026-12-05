#!/usr/bin/env bash
# ADR-0051 「실측」 1~3 을 사람이 따라 하게 단계별로 안내하고, 끝에 결과 기록 표를 낸다.
# 앱의 실측 하위 명령(더미 값)만 이 스크립트가 실행한다. 키체인 명령으로 읽는 단계는
# 별도 터미널에서 실행할 명령으로 출력만 한다.
#   bash measure.sh
#   MENUBAR_APP_APP=<.app 경로>          기본 ~/Applications/MenubarPasswords.app
#   MEASURE_OTHER_SIGN_ID=<다른 인증서 이름>   기본 "ops-agent measure other signer"
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="${MENUBAR_APP_APP:-$HOME/Applications/MenubarPasswords.app}"
BIN="$APP/Contents/MacOS/MenubarPasswords"
SERVICE="ops-agent.menubar-passwords"
HOST="measure.invalid"
OTHER_SIGN_ID="${MEASURE_OTHER_SIGN_ID:-ops-agent measure other signer}"
ROWS=()

ask() {  # ask <질문> → y 면 0
  local answer; read -r -p "$1 [y/N] " answer || answer=""
  [ "$answer" = "y" ] || [ "$answer" = "Y" ]
}
bytes_of() { sed -n 's/.* bytes=\([0-9]*\).*/\1/p' <<<"$1" | head -1; }

record() {  # record <번호> <비교군> <회차> <확인 물음 y/n> <바이트> <기대: read|deny>
  local verdict="실패" count="${5:-0}"
  if [ "$6" = "read" ]; then
    if [ "$4" = "n" ] && [ "$count" -gt 0 ]; then verdict="통과"; fi
  else
    if [ "$4" = "y" ] && [ "$count" = "0" ]; then verdict="통과"; fi
  fi
  ROWS+=("| $1 | $2 | $3 | $4 | $count | $verdict |")
}

prompted() { if ask "    확인 윈도우가 떴는가?"; then echo y; else echo n; fi; }

app_get_rounds() {  # app_get_rounds <번호> <비교군> <실행 파일> <기대: read|deny>
  local round out
  for round in 1 2 3; do
    echo "--- $2 · $round 회차: $3 --measure-get $HOST"
    if [ "$4" = "deny" ]; then
      echo "    확인 윈도우가 뜨면 「거부」를 누른다. 「항상 허용」은 누르지 않는다(누르면 이 실측은 무효다)."
    fi
    out="$("$3" --measure-get "$HOST" 2>&1)"
    echo "    $out"
    record "$1" "$2" "$round" "$(prompted)" "$(bytes_of "$out")" "$4"
  done
}

keychain_command_rounds() {
  local round count
  for round in 1 2 3; do
    cat <<STEP
--- 키체인 명령 · $round 회차
    별도 터미널에서 실행할 명령(이 스크립트는 실행하지 않는다):

      security find-generic-password -s $SERVICE -a $HOST -w | wc -c

    확인 윈도우가 뜨면 「거부」를 누른다. 출력된 바이트 수를 적는다.
STEP
    read -r -p "    출력된 바이트 수: " count || count=0
    count="${count//[^0-9]/}"
    record 1 "키체인 명령" "$round" "$(prompted)" "${count:-0}" deny
  done
}

build_copy() {  # build_copy <서명 신원> <디렉토리> → 표준 출력에 .app 경로
  MENUBAR_APP_SIGN_ID="$1" MENUBAR_APP_DIST="$2" bash "$HERE/build.sh" >&2 \
    && echo "$2/MenubarPasswords.app"
}

if [ ! -x "$BIN" ]; then
  echo "measure.sh: $APP 이 없다. 먼저 install.sh 로 설치한다." >&2
  exit 1
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat <<INTRO
ADR-0051 실측. 서비스 $SERVICE, 호스트 $HOST, 값은 더미("measure-dummy-value")다.
각 단계는 실행 전에 묻는다. 건너뛴 단계는 표에 남지 않는다.

== 준비: 앱 자신으로 캐시 항목을 만든다 ==
INTRO
if ask "$BIN --measure-put $HOST 를 실행할까?"; then "$BIN" --measure-put "$HOST"; fi

echo
echo "== 실측 1: 앱이 만든 항목을 다른 프로그램이 확인 없이 읽는가 =="
if ask "1-a 앱 자신으로 3회 읽기(확인 없이 읽혀야 한다)"; then
  app_get_rounds 1 "앱 자신" "$BIN" read
fi
if ask "1-b 키체인 명령으로 3회 읽기(확인을 묻고, 거부하면 0바이트여야 한다)"; then
  keychain_command_rounds
fi
if ask "1-c 다른 인증서($OTHER_SIGN_ID)로 서명한 같은 이름의 바이너리로 3회 읽기"; then
  if security find-identity -v -p codesigning | grep -qF "\"$OTHER_SIGN_ID\""; then
    if OTHER_APP="$(build_copy "$OTHER_SIGN_ID" "$WORK/other")"; then
      app_get_rounds 1 "다른 인증서 바이너리" "$OTHER_APP/Contents/MacOS/MenubarPasswords" deny
    fi
  else
    echo "    신원 \"$OTHER_SIGN_ID\" 이 없다. 아래로 만든 뒤(출력된 명령은 직접 실행) 다시 실행한다:"
    echo "      bash \"$HERE/make-cert.sh\" \"$OTHER_SIGN_ID\""
  fi
fi

echo
echo "== 실측 2: 전역 단축키 등록에 권한이 필요한가 =="
cat <<STEP
    먼저 권한을 초기화한다. 별도 터미널에서 실행할 명령:

      tccutil reset Accessibility io.github.idean3885.menubar-passwords
      tccutil reset ListenEvent io.github.idean3885.menubar-passwords

    실행하면 10초 동안 기다린다. 그 안에 Control-Option-Command-L 을 한 번 누른다.
STEP
if ask "2 단축키 실측을 실행할까?"; then
  out="$("$BIN" --measure-hotkey 2>&1)"
  echo "$out"
  callbacks="$(sed -n 's/^hotkey callbacks=\([0-9]*\).*/\1/p' <<<"$out")"
  if ask "    권한 요청 윈도우가 떴는가?"; then asked=y; else asked=n; fi
  verdict="실패"
  if [ "$asked" = "n" ] && [ "${callbacks:-0}" -ge 1 ]; then verdict="통과"; fi
  ROWS+=("| 2 | 권한 초기화 상태 | 1 | $asked | 콜백 ${callbacks:-0}회 | $verdict |")
fi

echo
echo "== 실측 3: 같은 인증서로 다시 빌드한 뒤 접근 허용과 손쉬운 사용 권한이 유지되는가 =="
if ask "3-a 같은 인증서로 다시 빌드 · 설치한 뒤 3회 읽기(실행 중인 앱은 먼저 종료한다)"; then
  if bash "$HERE/install.sh"; then
    app_get_rounds 3 "같은 인증서 재빌드" "$BIN" read
    echo "    손쉬운 사용 권한 유지: 아래 줄의 accessibility=true 를 본다(10초 대기, 단축키는 누르지 않아도 된다)."
    "$BIN" --measure-hotkey 2>&1 | grep -m1 accessibility
  fi
fi
if ask "3-b 애드혹으로 다시 빌드한 사본으로 3회 읽기(확인을 물어야 한다)"; then
  if ADHOC_APP="$(build_copy - "$WORK/adhoc")"; then
    app_get_rounds 3 "애드혹 재빌드" "$ADHOC_APP/Contents/MacOS/MenubarPasswords" deny
  fi
fi

cat <<OUTRO

== 정리 ==
    실측 항목을 지운다. 별도 터미널에서 실행할 명령:

      security delete-generic-password -s $SERVICE -a $HOST

== 결과 기록 (macOS $(sw_vers -productVersion) $(sw_vers -buildVersion), $(date +%Y-%m-%d)) ==

| 번호 | 비교군 | 회차 | 확인 물음 | 바이트 | 판정 |
|------|--------|------|-----------|--------|------|
OUTRO
for row in "${ROWS[@]+"${ROWS[@]}"}"; do echo "$row"; done
