#!/usr/bin/env bash
# open.sh <판 이름> [포트] — 판을 연다. Orca 터미널이면 오른쪽 분할 탭, 아니면 DevTools 브라우저 몫으로 넘긴다.
#   출력 한 줄: 「orca <page id>」 면 그 탭에서 `orca eval --page <id> --expression …` 로 판을 읽고 쓴다.
#              「devtools <URL>」 이면 DevTools 브라우저로 그 URL 을 연다(Claude 가 MCP 로 연다).
# open.sh --close [포트] — Orca 의 판 탭을 닫는다. 출력: 「closed」 · 「none」(열린 판 탭 없음) · 「devtools」(Orca 가 아님).
# 같은 판을 두 브라우저에 열지 않는다. 양쪽 자동 저장이 서로를 덮어쓴다. 흐름은 dbgate 의 탭 열기와 같다.
set -euo pipefail

in_orca() { [ -n "${ORCA_TERMINAL_HANDLE-}" ] && command -v orca >/dev/null; }

# 판 탭의 「page id 순번」 한 줄. 없으면 빈 줄. 탭 식별자는 바뀔 수 있어 기억하지 않고 매번 목록에서 찾는다.
find_tab() {
  orca tab list --json 2>/dev/null | python3 -I -c 'import json,sys
base=sys.argv[1]
tabs=json.load(sys.stdin).get("result",{}).get("tabs",[])
hit=next(((t.get("browserPageId",""), t.get("index",i)) for i,t in enumerate(tabs) if t.get("url","").startswith(base)),None)
print(f"{hit[0]} {hit[1]}" if hit else "")' "$1"
}

if [ "${1-}" = "--close" ]; then
  BASE="http://127.0.0.1:${2:-8765}/"
  if ! in_orca; then echo devtools; exit 0; fi
  tab=$(find_tab "$BASE")
  if [ -z "$tab" ]; then echo none; exit 0; fi
  orca tab close --index "${tab#* }" >/dev/null
  echo closed
  exit 0
fi

NAME="${1:?판 이름}"
PORT="${2:-8765}"
BASE="http://127.0.0.1:$PORT/"
URL="$BASE#$NAME"

if ! in_orca; then echo "devtools $URL"; exit 0; fi

tab=$(find_tab "$BASE")
if [ -n "$tab" ]; then
  page="${tab%% *}"
  # 이미 열린 판 탭이 있으면 그 탭을 앞으로 가져와 판만 바꾼다. 해시만 바뀌면 새로 읽지 않으므로 다시 읽는다.
  orca tab switch --page "$page" --focus >/dev/null
  orca eval --page "$page" --expression "location.hash='#$NAME'; location.reload(); 'ok'" >/dev/null
else
  orca tab create --url "$URL" --split right >/dev/null
  # 만든 직후 목록에 아직 없을 수 있어 잠깐 기다리며 다시 찾는다.
  page=""
  for _ in 1 2 3 4 5; do
    tab=$(find_tab "$BASE")
    if [ -n "$tab" ]; then page="${tab%% *}"; break; fi
    sleep 1
  done
  if [ -z "$page" ]; then echo "탭을 만들었지만 목록에서 찾지 못했다. open.sh 를 다시 실행한다" >&2; exit 1; fi
fi
echo "orca $page"
