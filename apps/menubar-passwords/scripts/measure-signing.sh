#!/usr/bin/env bash
# ADR-0051 「실측」 4: 코드 서명 도구(codesign)가 서명 키를 쓰려 하면 macOS 가 확인을 묻는가. AI 가 실행한다.
# 이 스크립트에서 뜨는 확인 대화상자는 모두 거부한다.
# 임시 디렉토리의 빈 실행 파일을 그 신원으로 서명하고 종료 코드 · 경과 시간을 기록한다. 앱 · 키체인 항목은 건드리지 않고,
# 키 내보내기 같은 키체인 명령은 실행하지 않는다.
#   bash measure-signing.sh
#   MENUBAR_APP_SIGN_ID=<신원>  기본 "ops-agent local code signing"
set -uo pipefail

SIGN_ID="${MENUBAR_APP_SIGN_ID:-ops-agent local code signing}"

# 시간 판정은 measure.sh 와 같다. 확인 대화상자를 거친 호출은 사람이 보고 누를 때까지 막혀 1초 안에 끝나지 않는다.
# - 1초 이상 걸리고 실패 종료: 확인을 물었고 거부됐다 → 통과
# - 1초 안에 성공: 확인 없이 서명했다 → 실패
# - 1초 이상 걸리고 성공: 대화상자에서 허용을 누른 것이다 → 무효(재실측)
# - 1초 안에 실패: 대화상자 없이 막혔다(신원 없음 등) → 판정 불가
PROMPT_MIN_SECONDS=1

now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
elapsed_since() { perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' "$1" "$(now)"; }
seconds_below() { perl -e 'exit($ARGV[0] < $ARGV[1] ? 0 : 1)' "$1" "$2"; }

IDENTITIES="$(security find-identity -v -p codesigning)"
if ! grep -qF "\"$SIGN_ID\"" <<<"$IDENTITIES"; then
  echo "measure-signing.sh: 유효한 서명 신원 \"$SIGN_ID\" 이 없다. 먼저 install.sh 로 설치한다." >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TARGET="$WORK/measure-signing-target"
: > "$TARGET"
chmod 755 "$TARGET"

echo "ADR-0051 실측 4. 신원 \"$SIGN_ID\" 으로 임시 파일을 서명한다."
echo "이 스크립트에서 뜨는 확인 대화상자는 모두 거부한다."
started="$(now)"
codesign --force --timestamp=none --sign "$SIGN_ID" "$TARGET" >/dev/null 2>&1; code=$?
seconds="$(elapsed_since "$started")"

if [ "$code" -ne 0 ]; then
  if seconds_below "$seconds" "$PROMPT_MIN_SECONDS"; then verdict="판정 불가(대화상자 없이 실패)"; else verdict="통과"; fi
else
  if seconds_below "$seconds" "$PROMPT_MIN_SECONDS"; then verdict="실패(확인 없이 서명)"; else verdict="무효(허용을 누름 · 재실측)"; fi
fi
echo "    종료 $code · ${seconds}초 → $verdict"

cat <<OUTRO

== 결과 (macOS $(sw_vers -productVersion) $(sw_vers -buildVersion), $(date +%Y-%m-%d)) ==

| 번호 | 비교군 | 회차 | 결과 | 판정 |
|------|--------|------|------|------|
| 4 | codesign 이 서명 키 사용 | 1 | 종료 $code · ${seconds}초 | $verdict |
OUTRO
