#!/usr/bin/env bash
# selftest-whiteboard-open.sh — 화이트보드 판 열기 · 닫기 자체 점검 (#1374).
#
# `skills/whiteboard/open.sh` 를 고쳤으면 이것을 돌린다. Orca 분기는 Orca 안에서만 돌아,
# 무너지면 판이 두 브라우저에 열리거나 탭이 쌓여도 신호가 없다.
# 가짜 orca 실행 파일이 호출 인자를 기록하고 탭 목록을 흉내 낸다. 실제 Orca 를 건드리지 않는다.
#
# 사용: bash scripts/selftest-whiteboard-open.sh
# 종료 코드: 실패 1, 전부 통과 0
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
open="$here/../skills/whiteboard/open.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

# 가짜 orca: TABS 파일 내용을 탭 목록으로 내고, create 는 TABS 에 탭을 더하고, 모든 호출을 LOG 에 적는다.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/orca" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$1 $2" in
  "tab list") printf '{"result":{"tabs":[%s]}}' "$(cat "$TABS")" ;;
  "tab create") printf '{"browserPageId":"new1","index":0,"url":"%s"}' "$4" > "$TABS" ;;
esac
EOF
chmod +x "$tmp/bin/orca"

check() { # 이름 기대출력 실제출력 [로그에 있어야 할 글자]
  local ok=1
  [ "$3" = "$2" ] || ok=0
  if [ -n "${4-}" ] && ! grep -q -- "$4" "$LOG"; then ok=0; fi
  if [ $ok = 1 ]; then echo "통과 $1"; else echo "실패 $1: 기대 「$2」 실제 「$3」"; cat "$LOG"; fail=$((fail+1)); fi
}

export LOG="$tmp/log" TABS="$tmp/tabs"
run() { : > "$LOG"; PATH="$tmp/bin:$PATH" ORCA_TERMINAL_HANDLE=h bash "$open" "$@" 2>&1; }

: > "$TABS"
out=$(run metering); check "탭이 없으면 오른쪽 분할로 만든다" "orca new1" "$out" "tab create --url http://127.0.0.1:8765/#metering --split right"

printf '{"browserPageId":"p9","index":2,"url":"http://127.0.0.1:8765/#old"}' > "$TABS"
out=$(run metering); check "열린 판 탭이 있으면 그 탭의 판을 바꾼다" "orca p9" "$out" "location.hash='#metering'"
if grep -q "tab create" "$LOG"; then echo "실패 열린 탭이 있는데 새 탭을 만들었다"; fail=$((fail+1)); fi

out=$(run --close); check "닫기는 판 탭의 순번으로 닫는다" "closed" "$out" "tab close --index 2"

: > "$TABS"
out=$(run --close); check "열린 판 탭이 없으면 닫지 않는다" "none" "$out"

# 만든 탭이 목록에 끝내 잡히지 않는 Orca: create 가 TABS 를 쓰지 않는다. 다섯 번 다시 찾고 실패로 끝나야 한다.
cp "$tmp/bin/orca" "$tmp/orca.ok"
sed -i.bak 's/  "tab create").*/  "tab create") : ;;/' "$tmp/bin/orca"
: > "$TABS"
out=$(run metering); code=$?
lists=$(grep -c "^tab list" "$LOG")
if [ "$code" != 0 ] && [ "$lists" = 6 ] && printf '%s' "$out" | grep -q "찾지 못했다"; then echo "통과 만든 탭을 못 찾으면 다섯 번 다시 찾고 실패로 끝난다"
else echo "실패 만든 탭을 못 찾으면 다섯 번 다시 찾고 실패로 끝난다: 종료 $code · 목록 조회 $lists 회 · 출력 「$out」"; fail=$((fail+1)); fi
cp "$tmp/orca.ok" "$tmp/bin/orca"

out=$(: > "$LOG"; PATH="$tmp/bin:$PATH" env -u ORCA_TERMINAL_HANDLE bash "$open" metering); check "Orca 가 아니면 DevTools 몫으로 넘긴다" "devtools http://127.0.0.1:8765/#metering" "$out"

[ $fail = 0 ] && echo "전부 통과" || echo "실패 ${fail}건"
exit $(( fail > 0 ))
