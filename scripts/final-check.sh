#!/usr/bin/env bash
# final-check.sh: 머지 직전 최종 점검 (#612).
#
# 점검이 LLM 의 기억에 달려 있으면 게이트가 열린 순간 점검 없이 머지된다. 이 스크립트가
# 결정적 점검을 돌리고, 통과하면 **머지할 커밋(HEAD)에 묶인 통과 기록**을 남긴다.
# pre-tool-use.mjs 가 `gh pr merge` 직전에 이 통과 기록을 확인한다. 푸시로 HEAD 가 바뀌면
# 통과 기록은 무효가 되므로 다시 실행한다.
#
# 사용: final-check.sh <PR번호> --notes <파일>
#   notes  판단 점검 노트. 아래 세 절이 있고 각 본문이 비어 있지 않아야 한다.
#          ## 설계 반영 / ## 서브 에이전트 산출물 / ## 교정
#          ## 주장 검증 에는 주장 검증의 회차 기록(2회 이하)이나 생략 줄을 적는다 (항목 h, ADR-0056).
#          CodeRabbit 의 마지막 리뷰가 HEAD 가 아닐 때는 ## 자체 검증 도 채운다.
#          세 절에는 「해당 없음」 같은 한 줄도 본문으로 인정한다. 비워 두는 것만 막는다. ## 주장 검증 은 회차 줄 · 생략 줄 · 긴급 생략 줄 중 하나가 있어야 한다.
#
# 실패 조건 (하나라도 걸리면 목록을 출력하고 종료 코드 1). 미해결 리뷰 스레드(b)는 실패로 세지 않고
# 목록만 안내한다. 스레드 조회 실패만 실패 b 다. 스레드를 닫는 판단은 병합을 승인하는 사람이 한다 (#1130):
#   a. 실패 또는 대기 중인 체크
#   c. `.coderabbit.yaml` 이 있고 CodeRabbit 마지막 리뷰가 HEAD 가 아닌데 ## 자체 검증 이 비어 있음
#      (체크 상태 SUCCESS 는 리뷰 여부와 무관하다. 리뷰의 commit_id 로 판정한다)
#   d. 레포의 `.ops-agent/final-check.sh` 가 있고 종료 코드가 0 이 아님 (레포가 선언한 체크리스트)
#   e. PR 이 **추가한 줄**의 PN7(서술 문장 종결 부호) · PN8(물결표 취소선) · PN9(의도한 취소선) 검출. 기존 줄의 검출과 다른 규칙 검출은 출력만 하고 실패로 세지 않는다
#      녹음 정리본(같은 자리에 같은 이름의 `.speakers.txt` 가 있는 `.md`, transcribe 스킬 산출물)은 고치지 않는 기록이라 검출에서 제외한다 (#1287)
#   f. 노트의 세 절 중 없거나 비어 있는 것
#   g. merge-base 이후 커밋이 여럿인데 제목에 이슈 번호가 없는 커밋이 있거나, 한 이슈의 커밋이 둘 이상 (이슈마다 커밋 하나로 합친다, ADR-0039). 커밋 하나는 통과
#   h. 주장 검증 (ADR-0056). 필수는 둘 중 하나일 때다: PR 이 레포가 선언한 설계 원천 경로(`.ops-agent/design-sources`,
#      없으면 docs/adr/)를 바꿨거나, 연결 이슈의 What 이 「작업 시작」 댓글의 지문과 달라졌거나(지문이 없으면 필수로 읽는다).
#      그 밖은 권장이라 `- 생략: <사유>` 한 줄로 넘긴다. 필수인데 생략 줄만 있으면 실패다.
#      긴급 모드(한시 권한 emergency 갈래)가 열려 있으면 `- 긴급 생략: <사유>` 로 넘긴다. 머지 뒤 사후 검토는 PR 가이드 절차다.
#      회차 줄이 있으면 아래를 판정한다: 형식이 다른 회차 줄(그 절 또는 제목에 「주장」과 「검증」이 든 다른 절의,
#      줄 머리가 숫자 + 회 · 차 · 번째인 줄. 다른 절이면 형식이 맞아도)이 있거나,
#      회차가 1부터 이어지지 않거나, 2회를 넘거나, 직전 회차의 차단이 0건인데 회차를 더했거나,
#      마지막 회차의 차단 지적이 0건이 아니거나, 마지막 회차의 못 본 행 수가 없거나 0 이 아님.
#      회차 줄 형식은 `- <회차>회: 차단 <건수>건 · 미결 <건수>건 · 못 본 행 <수> (HEAD <sha 7자>)`.
#      마지막 두 회차의 차단이 줄지 않았으면 멈춤 조건이라 사람 판단으로 넘긴다는 안내를 낸다 (#803)
#      회차 줄이 있으면 같은 절에 `- 이슈 본문: <경로>` 가 있고 그 파일이 비어 있지 않아야 한다 (#928)
#   i. 로컬에서 PR head 브랜치를 보고 있는데 로컬 HEAD 가 PR 의 head 커밋과 다름 (푸시 반영 지연 · 미푸시, #1212)
#   k. 작성자가 아닌 사람 · 봇이 남긴 PR 댓글 · 리뷰 본문 중 노트의 ## 리뷰 · 댓글 대응 절에 식별자가 없는 것 (#1555).
#      코드 줄 코멘트만 보는 b 로는 PR 댓글로 달린 리뷰 · 스캔 결과가 빠진다. 건마다 대응(반영 · 불반영 사유 · 답글 불요)을 한 줄 적는다. 조회 실패도 실패다
#   j. PR 에 연결 이슈가 없음 (#1498). PR 은 이슈를 닫으려고 있다. 연결 이슈(닫는 키워드 · 이슈에서 만든 브랜치)가 0개이고
#      PR 본문에 이슈 · 태스크 링크(외부 트래커 레포. 경로에 issues · tasks · browse · tickets 자리가 있는 URL)도 없으면 실패다.
#      조직 PR 템플릿은 링크를 첫 줄이 아닌 절(「관련 태스크」 등)에 두므로 본문 전체에서 찾는다. 연결 이슈 조회에 실패해도 실패다
#
# 통과하면 통과 기록을 남기고 레포 유형별 끝 안내를 낸다. 기록의 원천은 이 로컬 기록 하나이고
# PR 댓글 · 커밋 상태 같은 공유 표면에는 올리지 않는다 (ADR-0029).
#   통과 기록: ~/.claude/ops-agent/.cache/final-check/<owner>__<repo>__<PR>.json (노트 본문 포함)
#   지표:   ~/.claude/ops-agent/metrics/final-check.jsonl (매 실행 한 줄)
set -uo pipefail

START_MS=$(python3 -c 'import time; print(int(time.time()*1000))')
# 검증 실행이 실제 통과 기록 · 지표를 오염시키지 않도록 기록 위치만 바꿀 수 있다 (gh 인증은 HOME 그대로 쓴다).
HOME_DIR="${FINAL_CHECK_HOME:-${HOME:?}}"
CACHE_DIR="$HOME_DIR/.claude/ops-agent/.cache/final-check"
METRICS_FILE="$HOME_DIR/.claude/ops-agent/metrics/final-check.jsonl"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COUNTER="${CLAUDE_PLUGIN_ROOT:-$SCRIPT_DIR/..}/config/style-rules/metrics/readability_count.py"

# 통과 뒤 끝 안내. 레포 유형(ADR-0028)에 따라 병합 주체가 다르다.
#   storage          AI 가 반영한다. 훅이 통과 기록을 확인하는 gh pr merge 명령을 낸다.
#   work · principle 사람이 웹에서 병합한다. 상황 보고에 통과 기록 경로와 HEAD 를 첨부한다.
pass_guidance() {
  local type="$1" pr="$2" head="$3" record="$4"
  echo "최종 점검 통과 (PR $pr, HEAD ${head:0:7}). 통과 기록: $record"
  case "$type" in
    storage)
      # why: 훅은 로컬 추적 브랜치로만 비교하므로, 원격에 다른 푸시가 있으면 서버 쪽 대조로 막는다
      echo "머지: gh pr merge $pr --merge --match-head-commit $head" ;;
    *)
      echo "병합은 웹에서 사람이 한다 (ADR-0028). 상황 보고에 통과 기록 경로와 HEAD ${head:0:7} 를 첨부한다." ;;
  esac
  echo "이슈가 끝나면 세션 종료 또는 /clear"
}

# h. 노트의 ## 주장 검증 절에서 `- <라벨>: <값>` 줄의 값을 낸다. 줄이 없으면 아무것도 내지 않고, 값이 비면 「(빈 값)」을 낸다.
claim_label_value() {
  local notes="$1" label="$2"
  [ -f "$notes" ] || return 0
  LC_ALL=C awk -v want="$label" '
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t=="주장 검증"); next }
    on {
      h=$0
      if (!sub(/^[[:space:]]*[-*][[:space:]]*/, "", h)) next
      if (index(h, want ":") != 1) next
      v=substr(h, length(want) + 2); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v)
      print (v == "" ? "(빈 값)" : v); exit
    }
  ' "$notes"
}

# h. 노트의 ## 주장 검증 절에서 정해진 형식의 회차 줄 수를 낸다.
claim_round_count() {
  local notes="$1"
  [ -f "$notes" ] || { echo 0; return 0; }
  LC_ALL=C awk '
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t=="주장 검증"); next }
    on && /^[[:space:]]*[-*][[:space:]]*[0-9]+회:/ { n++ }
    END { print n+0 }
  ' "$notes"
}

# h. 주장 검증 판정 (ADR-0056). 통과면 아무것도 출력하지 않는다.
#   $1 노트  $2 필수 사유(비면 권장)  $3 긴급 모드가 열려 있으면 1
# why: 주장 검증은 설계 · 명세가 바뀐 변경에서만 필수다. 그 밖은 생략 사유 한 줄로 넘기되, 필수를 생략 줄로 넘기지 못하게 한다
claim_check_failure() {
  local notes="$1" required="${2:-}" emergency="${3:-0}" em sk rounds
  [ -f "$notes" ] || { echo "노트 파일이 없다"; return 0; }
  em=$(claim_label_value "$notes" "긴급 생략")
  if [ -n "$em" ]; then
    [ "$em" = "(빈 값)" ] && { echo "긴급 생략 줄에 사유가 없다 (- 긴급 생략: <사유>)"; return 0; }
    [ "$emergency" = 1 ] && return 0
    echo "긴급 생략은 긴급 모드(한시 권한 emergency 갈래)가 열려 있을 때만 쓴다. 사람이 갈래를 열거나 주장 검증을 실행한다"
    return 0
  fi
  rounds=$(claim_round_count "$notes")
  if [ "$rounds" -eq 0 ]; then
    sk=$(claim_label_value "$notes" "생략")
    if [ -n "$sk" ]; then
      [ "$sk" = "(빈 값)" ] && { echo "생략 줄에 사유가 없다 (- 생략: <사유>)"; return 0; }
      [ -n "$required" ] && echo "설계 · 명세 변경이라 주장 검증이 필수다($required). 생략 줄로 넘기지 않는다"
      return 0
    fi
    if [ -n "$required" ]; then
      echo "## 주장 검증 에 회차 줄(- <회차>회: 차단 <건수>건 · …)이 없다. 설계 · 명세 변경이라 필수다($required)"
    else
      echo "## 주장 검증 에 회차 줄(- <회차>회: 차단 <건수>건 · …)도 생략 줄(- 생략: <사유>)도 없다"
    fi
    return 0
  fi
  claim_round_failure "$notes"
}

# h. 회차 기록을 판정한다. 통과면 아무것도 출력하지 않는다.
# why: 주장 검증을 맡겼다는 문장만으로는 건너뛰기를 막지 못한다. 회차와 마지막 회차의 차단 수를 읽어 판정한다
claim_round_failure() {
  local notes="$1"
  [ -f "$notes" ] || { echo "노트 파일이 없다"; return 0; }
  # why: UTF-8 로케일의 BSD awk 는 글자 수가 같은 한글 문자열을 == 로 같다고 본다. 바이트 비교로 고정한다
  LC_ALL=C awk '
    # why: 제목에 「주장」과 「검증」이 든 절(띄어쓰기 · 수준 무관)은 회차를 적는 자리로 읽힌다. 「## 주장 검증」 밖이면 형식이 맞아도 세지 않고 실패로 적는다
    function claimish(t) { return index(t, "주장") > 0 && index(t, "검증") > 0 }
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t=="주장 검증"); top=(!on && claimish(t)); near=top; next }
    /^####?#?#?[[:space:]]/ { t=$0; sub(/^#+[[:space:]]+/, "", t); near=(top || claimish(t)); next }
    # why: 정해진 형식 밖의 회차 줄을 세지 않고 넘기면 상한 · 차단 판정을 비껴간다. 세지 않고 실패로 적는다 (#1169)
    #      줄 머리의 장식(공백 · 인용 · 표 · 글머리 · 번호 · 체크박스 · 강조)을 걷고 숫자(전각 포함) + 회 · 차 · 번째로 시작하면 회차로 읽히는 줄이다.
    #      줄 머리가 회차가 아닌 줄(「- 미결: 4회째가 …」 · 경로 · 설명 문장)은 검사 밖이다
    on || near {
      h=$0
      sub(/^([[:space:]]|>|\||[-*+]|[0-9]+[.)]|\[[ xX]\]|[*_`])+/, "", h)
      roundish=match(h, /^([0-9]|０|１|２|３|４|５|６|７|８|９)+[[:space:]]*(회|차|번째)/)
      if (roundish && (near || !match($0, /^[[:space:]]*[-*][[:space:]]*[0-9]+회:/))) {
        if (odd == "") { odd=$0; sub(/^[[:space:]]+/, "", odd); sub(/[[:space:]]+$/, "", odd) }
        next
      }
    }
    on && !near && match($0, /^[[:space:]]*[-*][[:space:]]*[0-9]+회:/) {
      head=substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", head); round=head+0
      n++
      if (round != n && bad == "") bad="회차가 1부터 이어지지 않는다 (" n "번째 줄이 " round "회)"
      # why: 차단이 없던 회차 뒤에 회차를 더하면 권장 수준 수정 · 못 본 행을 다시 보는 회차가 된다 (ADR-0056)
      if (n >= 2 && last == 0 && extra == "") extra="직전 회차(" (n-1) "회)의 차단이 0건인데 " n "회를 더했다. 회차는 차단을 고친 뒤에만 더한다. 못 본 행 · 머지 준비의 동작 변경은 상황 보고로 넘긴다 (ADR-0056)"
      prev=last
      if (match($0, /차단[[:space:]]*[0-9]+건/)) { c=substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", c); last=c+0; seen=1 }
      else { last=-1; seen=0 }
      if (match($0, /못 본 행[[:space:]]*[0-9]+/)) { u=substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", u); unseen=u+0; useen=1 }
      else { unseen=-1; useen=0 }
    }
    END {
      if (odd != "") { print "형식이 다른 회차 줄이 있다(「" odd "」). 회차 줄은 `## 주장 검증` 절 안에 `- <회차>회: 차단 <건수>건 · 미결 <건수>건 · 못 본 행 <수>` 형식으로 적는다 (#1169)"; exit }
      if (n == 0) { print "## 주장 검증 에 회차 줄(- <회차>회: 차단 <건수>건 · …)이 없다"; exit }
      if (bad != "") { print bad; exit }
      if (n > 2) { print "주장 검증이 " n "회다. 상한 2회를 넘는 기록은 통과로 적지 않는다. 회차를 더하지 않고 그 주장을 떼거나 PR 을 쪼갠다 (#1184)"; exit }
      if (extra != "") { print extra; exit }
      if (!seen) { print "마지막 회차(" n "회) 줄에 차단 건수가 없다"; exit }
      if (last != 0 && n >= 2 && prev > 0 && last >= prev) { print "마지막 두 회차의 차단이 줄지 않았다(" prev "건 → " last "건). 0건이 아니면 통과로 적지 않는다. 회차를 더하지 않고 사람 판단으로 넘긴다"; exit }
      if (last != 0) { print "마지막 회차(" n "회)의 차단 지적이 " last "건이다. 0건이 아니면 통과로 적지 않는다"; exit }
      # why: 시간 상한 안의 대조라 검증자가 보지 못한 행이 남을 수 있다. 보지 못한 행의 차단 0건은 통과가 아니다 (#1184)
      if (!useen) { print "마지막 회차(" n "회) 줄에 못 본 행 수가 없다. 회차 줄에 「못 본 행 <수>」를 적는다 (#1184)"; exit }
      if (unseen != 0) { print "마지막 회차(" n "회)의 못 본 행이 " unseen "개다. 못 본 행이 남은 회차는 통과로 적지 않는다. 회차를 더하지 않고 그 행을 떼거나 통과 기록 없이 상황 보고로 넘긴다 (ADR-0056)" }
    }
  ' "$notes"
}

# 지표: 노트의 ## 주장 검증 절에서 회차 수와 마지막 회차의 지적 수를 JSON 한 줄로 낸다 (#1334).
# why: 판정만 남기면 주장 검증이 PR 마다 몇 회 돌았고 무엇을 찾았는지 세어 볼 수 없다. 판정이 읽는 같은 회차 줄을 지표에 함께 남긴다
#      판정(claim_check_failure)과 독립이다. 형식이 다른 줄은 세지 않고, 판정 실패 여부와 무관하게 값을 낸다
claim_round_summary() {
  local notes="$1"
  [ -f "$notes" ] || { echo '{"rounds":0,"blocking":null,"undecided":null,"unseen":null}'; return 0; }
  LC_ALL=C awk '
    function num(label,   v) { if (match(line, label "[[:space:]]*[0-9]+")) { v=substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", v); return v+0 } return "null" }
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t=="주장 검증"); next }
    /^###[[:space:]]/ { if (on) sub_on=1; next }
    on && !sub_on && /^[[:space:]]*[-*][[:space:]]*[0-9]+회:/ { n++; line=$0 }
    /^##[[:space:]]/ { sub_on=0 }
    END {
      if (n == 0) { print "{\"rounds\":0,\"blocking\":null,\"undecided\":null,\"unseen\":null}"; exit }
      printf "{\"rounds\":%d,\"blocking\":%s,\"undecided\":%s,\"unseen\":%s}\n", n, num("차단"), num("미결"), num("못 본 행")
    }
  ' "$notes"
}

# h. 노트의 ## 주장 검증 절에서 주장 검증 입력(이슈 본문 원문 파일)을 판정한다. 통과면 아무것도 출력하지 않는다.
# why: 「빠진 행」은 이슈 완료 조건 · Todo 를 원문으로 받아야 검출력이 있다. 요약을 넘기면 차단 0건으로 통과해 누락을 가린다 (#928)
claim_input_failure() {
  local notes="$1" value path
  [ -f "$notes" ] || { echo "노트 파일이 없다"; return 0; }
  value=$(LC_ALL=C awk '
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t=="주장 검증"); next }
    on && match($0, /^[[:space:]]*[-*][[:space:]]*이슈 본문:/) { v=substr($0, RSTART+RLENGTH); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); print v; exit }
  ' "$notes")
  if [ -z "$value" ]; then
    echo "## 주장 검증 에 이슈 본문 원문 경로 줄(- 이슈 본문: <경로>)이 없다. 트래커 원문을 파일로 저장해 검증에 넘긴다"
    return 0
  fi
  case "$value" in
    # why: 이슈는 원칙이라 이슈 없는 PR 은 항목 j 가 막는다. 「없음」으로 입력을 비우는 길을 두지 않는다 (#1498)
    없음*) echo "이슈 본문 「없음」은 쓰지 않는다. PR 은 연결 이슈가 있어야 하고(항목 j), 검증에는 그 이슈 원문을 넘긴다"; return 0 ;;
  esac
  path="${value/#\~/$HOME}"
  if [ ! -f "$path" ]; then echo "이슈 본문 파일이 없다 ($value)"; return 0; fi
  [ -s "$path" ] || echo "이슈 본문 파일이 비어 있다 ($value)"
}

# h. 필수 판정 1: 바뀐 파일(표준 입력, 한 줄에 하나) 중 설계 원천 경로에 든 것을 낸다.
#   $1 레포 루트. 선언은 `.ops-agent/design-sources` 한 줄에 하나(`/` 로 끝나면 그 아래 전부, 아니면 셸 글롭. case 글롭이라 * 는 / 도 일치한다). `#` 은 주석.
#   선언 파일이 없으면 docs/adr/ 만 본다.
design_source_hits() {
  local root="$1" decl="$1/.ops-agent/design-sources" pats=() p f
  if [ -f "$decl" ]; then
    while IFS= read -r p; do
      p="${p%%#*}"; p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
      [ -n "$p" ] && pats+=("$p")
    done <"$decl"
  else
    pats=("docs/adr/")
  fi
  [ "${#pats[@]}" -gt 0 ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    for p in "${pats[@]}"; do
      case "$p" in
        */) [ "${f#"$p"}" != "$f" ] && { printf '%s\n' "$f"; break; } ;;
        *) # shellcheck disable=SC2254
           case "$f" in $p) printf '%s\n' "$f"; break ;; esac ;;
      esac
    done
  done
}

# h. 필수 판정 2: 이슈 What 이 「작업 시작」 댓글의 지문과 다르면 사유를 낸다. 같으면 아무것도 내지 않는다.
#   $1 이슈 번호  $2 지금 본문 파일  $3 댓글 본문 파일. 지문은 what-fingerprint.sh 하나로 계산한다 (시작 어댑터와 같은 계산).
# why: 작성자 신고로 두면 명세를 빠뜨리는 쪽이 판정도 한다. 시작 시점 지문과 대조한다. 지문이 없으면 판정하지 못해 필수로 읽는다
what_change_reason() {
  local n="$1" body="$2" comments="$3" started now
  started=$(LC_ALL=C grep -oE '작업 시작:.*What 지문: [0-9a-f]{12}' "$comments" 2>/dev/null | tail -1 | grep -oE '[0-9a-f]{12}$')
  if [ -z "$started" ]; then echo "#$n 시작 지문 없음"; return 0; fi
  now=$(bash "$SCRIPT_DIR/what-fingerprint.sh" <"$body" 2>/dev/null) || now=""
  [ "$now" = "$started" ] || echo "#$n What 이 작업 시작 뒤 바뀜"
}

# h. 긴급 모드: 한시 권한 마커에 emergency 갈래가 열려 있고 만료 전이면 0. 마커의 세션은 대조하지 않는다(스크립트는 세션을 모른다).
emergency_open() {
  local marker="$HOME_DIR/.claude/ops-agent/.cache/action-gate-allow.json"
  [ -f "$marker" ] || return 1
  python3 - "$marker" <<'PY' 2>/dev/null
import json, sys, time
m = json.load(open(sys.argv[1]))
ok = "emergency" in (m.get("scopes") or []) and (not m.get("expiresAt") or time.time() * 1000 < m["expiresAt"])
sys.exit(0 if ok else 1)
PY
}

# j. 이슈 연결 (#1498). $1 연결 이슈 수  $2 PR 본문 파일. 통과면 아무것도 출력하지 않는다.
# why: PR 은 이슈를 닫으려고 있다. 외부 트래커 레포는 GitHub 연결 이슈가 없어 본문의 이슈 · 태스크 링크로 잇는다.
#      아무 링크나 인정하면 문서 링크 하나로 통과하므로 경로에 이슈 · 태스크 자리가 있는 링크만 본다
issue_link_failure() {
  local count="$1" body="$2"
  [ "${count:-0}" -gt 0 ] 2>/dev/null && return 0
  if grep -qiE 'https?://[^[:space:]]+/(issues?|tasks?|browse|tickets?)/[A-Za-z0-9_-]+' "$body" 2>/dev/null; then return 0; fi
  echo "PR 에 연결 이슈가 없다. 닫는 키워드(Closes #N)로 잇거나, 외부 트래커 레포면 본문에 이슈 · 태스크 링크를 둔다. 급할 때도 긴급 모드 · 간소화로 이슈를 먼저 만든다"
}

# g. 커밋 정리: 커밋이 하나면 통과. 여럿이면 커밋마다 제목 줄에 이슈 번호(#N)가 있고, 한 이슈의 커밋은 하나다. 통과면 아무것도 출력하지 않는다.
# 입력은 표준 입력의 커밋 메시지들이고, 메시지 사이는 레코드 구분 문자(0x1e)다.
# why: 한 세션의 이슈를 PR 하나로 묶으므로(ADR-0039) 추적성은 이슈 ↔ 커밋 연결이 지킨다.
#      교정 커밋이 이슈마다 쌓이면 그 연결이 흐려져, 이슈 하나에 커밋 하나로 합친다.
commit_issue_failure() {
  python3 -c '
import re, sys
msgs = [m.strip() for m in sys.stdin.read().split("\x1e") if m.strip()]
if not msgs:
    print("커밋이 없다"); sys.exit(0)
if len(msgs) == 1:
    sys.exit(0)  # 커밋 하나는 이슈 번호 표기와 관계없이 통과 (트래커 링크를 본문에 두는 레포 호환)
seen = {}
for i, m in enumerate(msgs, 1):
    title = m.splitlines()[0]
    nums = sorted(set(re.findall(r"#(\d+)", title)))
    if not nums:
        print(f"커밋 제목에 이슈 번호가 없다: {title}"); sys.exit(0)
    for n in nums:
        if n in seen:
            print(f"이슈 #{n} 의 커밋이 둘 이상이다 ({seen[n]} / {title}). 이슈마다 커밋 하나로 합친다"); sys.exit(0)
        seen[n] = title
'
}

# 미해결 리뷰 스레드 안내 (#1130). $1 조회 종료 코드, $2 스레드 목록(한 줄에 하나).
# 조회에 실패하면 1 을 돌려준다. 미해결 스레드는 실패로 세지 않고 목록만 출력한다.
thread_notice() {
  local rc="$1" threads="$2"
  [ "$rc" -ne 0 ] && return 1
  [ -z "$threads" ] && return 0
  printf '안내 b: 미해결 리뷰 스레드 %s건. 실패로 세지 않는다. 상황 보고에 아래 목록을 싣는다\n' "$(printf '%s\n' "$threads" | wc -l | tr -d ' ')"
  while IFS= read -r thread; do printf '  - %s\n' "$thread"; done <<<"$threads"
}

# k. 리뷰 · 댓글 대응 (#1555). $1 노트 파일  $2 대상 목록(한 줄에 「식별자 작성자」). 통과면 아무것도 출력하지 않는다.
# why: 최종 점검이 코드 줄 코멘트만 보면 PR 댓글로 달린 리뷰 · 스캔 지적이 남은 채 「머지 가능」으로 보고된다
feedback_failure() {
  local notes="$1" items="$2" body missing=""
  [ -z "$items" ] && return 0
  body=""
  if [ -f "$notes" ]; then
    body=$(LC_ALL=C awk -v want="리뷰 · 댓글 대응" '
      /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t==want); next }
      on && NF { print }
    ' "$notes")
  fi
  while IFS=' ' read -r id author; do
    [ -z "$id" ] && continue
    # why: comment:1 이 comment:11 에 부분 일치하지 않게 숫자 경계로 찾는다
    grep -qE -- "(^|[^0-9])${id}([^0-9]|$)" <<<"$body" || missing+="  - $id ($author)"$'\n'
  done <<<"$items"
  [ -z "$missing" ] && return 0
  printf '노트의 ## 리뷰 · 댓글 대응 절에 대응이 없는 리뷰 · 댓글이 있다. 건마다 식별자와 대응 한 줄을 적는다\n%s' "$missing"
}

# k. 대상 목록. $1 PR 작성자  $2 PR 댓글 JSON(--slurp)  $3 리뷰 JSON(--slurp). 작성자 본인의 것과 본문이 빈 리뷰는 대상이 아니다.
feedback_items() {
  local me="$1" comments="$2" reviews="$3"
  {
    jq -r --arg me "$me" '.[][] | select(.user.login != $me) | "comment:\(.id) \(.user.login)"' <<<"$comments"
    jq -r --arg me "$me" '.[][] | select(.user.login != $me and (.body // "") != "") | "review:\(.id) \(.user.login)"' <<<"$reviews"
  } | sed '/^$/d'
}

# k. 조회 실패 판정. $1 PR 작성자  $2 댓글 조회 종료 코드  $3 리뷰 조회 종료 코드. 실패면 0 을 돌려준다.
feedback_query_failed() {
  [ -z "$1" ] || [ "$2" -ne 0 ] || [ "$3" -ne 0 ]
}

# 테스트가 함수만 불러 쓸 때는 여기서 멈춘다. gh 를 부르지 않는다.
[ "${FINAL_CHECK_LIB:-}" = "1" ] && return 0

PR=""
NOTES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --notes) NOTES="${2:-}"; shift 2 ;;
    -*) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
    *) PR="$1"; shift ;;
  esac
done
if ! [[ "$PR" =~ ^[0-9]+$ ]]; then
  echo "사용: final-check.sh <PR번호> --notes <파일>" >&2
  exit 2
fi

# merge-base 이후 커밋 메시지(0x1e 구분). 머지할 커밋이 로컬에 없으면 실패를 돌려 PR 의 커밋 목록으로 넘긴다.
commit_messages_since_merge_base() {
  local base="$1" head="$2" mb
  if git cat-file -e "$head^{commit}" 2>/dev/null && mb=$(git merge-base "$base" "$head" 2>/dev/null); then
    git log --format='%B%x1e' "$mb..$head"
  else
    return 1
  fi
}

meta=$(gh pr view "$PR" --json number,headRefOid,headRefName,baseRefName,url) || { echo "PR $PR 을 읽지 못했다" >&2; exit 2; }
HEAD_SHA=$(jq -r .headRefOid <<<"$meta")
BRANCH=$(jq -r .headRefName <<<"$meta")
BASE_BRANCH=$(jq -r .baseRefName <<<"$meta")
# why: gh pr · gh repo 는 원격에서 호스트를 찾지만 gh api 는 기본 호스트로 간다. PR 주소의 호스트로 맞춘다
PR_HOST=$(jq -r .url <<<"$meta" | awk -F/ '{print $3}')
[ -z "${GH_HOST:-}" ] && [ -n "$PR_HOST" ] && export GH_HOST="$PR_HOST"
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner) || { echo "레포를 읽지 못했다" >&2; exit 2; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)

failed=()
fail() { failed+=("$1"); printf '실패 %s: %s\n' "$1" "$2"; }
pr_names=$(gh pr diff "$PR" --name-only 2>/dev/null); pr_names_rc=$?

# i. 원격 head 와 로컬 HEAD. 강제 푸시 직후 API 가 이전 커밋을 돌려주면 통과 기록이 병합할 커밋과 어긋난다 (#1212)
if head_msg=$(bash "$(dirname "${BASH_SOURCE[0]}")/final-check-head.sh" "$BRANCH" "$HEAD_SHA"); then :; else fail i "$head_msg"; fi

# 노트에서 `## <제목>` 절의 본문(다음 `##` 전까지)을 돌려준다. 공백 줄은 본문이 아니다.
section_body() {
  [ -f "$NOTES" ] || return 0
  # why: 절 제목 비교는 바이트로 한다 (claim_check_failure 와 같은 이유)
  LC_ALL=C awk -v want="$1" '
    /^##[[:space:]]/ { t=$0; sub(/^##[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); on=(t==want); next }
    on && NF { print }
  ' "$NOTES"
}

# a. 체크: 실패 · 취소 · 대기. 체크가 없는 PR 은 대상이 없으므로 통과로 둔다.
checks=$(gh pr checks "$PR" --json name,bucket 2>/dev/null || true)
if [ -n "$checks" ]; then
  bad=$(jq -r '.[] | select(.bucket != "pass" and .bucket != "skipping") | "\(.name)(\(.bucket))"' <<<"$checks" | paste -sd, -)
  [ -n "$bad" ] && fail a "실패 또는 대기 중인 체크: $bad"
fi

# b. 미해결 리뷰 스레드
# why: 스레드 닫기를 기다리면 머지 준비가 사람 한 번을 더 왕복한다. 닫을지는 병합을 승인하는 사람이 판단한다 (#1130)
owner="${REPO%/*}"; name="${REPO#*/}"
threads=$(gh api graphql -F owner="$owner" -F name="$name" -F pr="$PR" -f query='
  query($owner:String!,$name:String!,$pr:Int!){
    repository(owner:$owner,name:$name){ pullRequest(number:$pr){
      reviewThreads(first:100){ nodes{ isResolved path line comments(first:1){ nodes{ author{ login } } } } }
    } }
  }' --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved|not)
    | "\(.path):\(.line // "-") (\(.comments.nodes[0].author.login // "?"))"' 2>/dev/null)
rc=$?
if ! thread_notice "$rc" "$threads"; then
  fail b "리뷰 스레드를 조회하지 못했다. 조회를 고친 뒤 다시 실행한다"
fi

# k. 작성자가 아닌 사람 · 봇의 PR 댓글 · 리뷰 본문 (#1555)
pr_author=$(gh pr view "$PR" --json author -q .author.login 2>/dev/null)
fb_comments=$(gh api "repos/$REPO/issues/$PR/comments" --paginate --slurp 2>/dev/null); fb_c_rc=$?
fb_reviews=$(gh api "repos/$REPO/pulls/$PR/reviews" --paginate --slurp 2>/dev/null); fb_r_rc=$?
if feedback_query_failed "$pr_author" "$fb_c_rc" "$fb_r_rc"; then
  fail k "PR 댓글 · 리뷰를 조회하지 못했다. 조회를 고친 뒤 다시 실행한다"
else
  fb_failure=$(feedback_failure "$NOTES" "$(feedback_items "$pr_author" "$fb_comments" "$fb_reviews")")
  [ -n "$fb_failure" ] && { fail k "${fb_failure%%$'\n'*}"; sed -n '2,$p' <<<"$fb_failure"; }
fi

# c. CodeRabbit: 마지막 리뷰가 HEAD 에 달렸는가. 아니면 바뀐 부분을 자체 검증했다는 기록이 있어야 한다.
if [ -f "$ROOT/.coderabbit.yaml" ]; then
  last=$(gh api "repos/$REPO/pulls/$PR/reviews" --paginate --slurp 2>/dev/null \
    | jq -r '[.[][] | select(.user.login | test("coderabbitai"))] | last | .commit_id // ""' 2>/dev/null || true)
  if [ "$last" != "$HEAD_SHA" ] && [ -z "$(section_body '자체 검증')" ]; then
    fail c "CodeRabbit 마지막 리뷰(${last:0:7}${last:+ })가 HEAD(${HEAD_SHA:0:7})가 아니고 노트의 ## 자체 검증 이 비어 있다"
  fi
fi

# d. 레포가 선언한 체크리스트
if [ -f "$ROOT/.ops-agent/final-check.sh" ]; then
  if ! (cd "$ROOT" && FINAL_CHECK_PR="$PR" FINAL_CHECK_HEAD="$HEAD_SHA" bash .ops-agent/final-check.sh "$PR"); then
    fail d ".ops-agent/final-check.sh 종료 코드가 0 이 아니다"
  fi
fi

# e. 변경 문서의 구조 검출. 로컬 작업 트리가 아니라 HEAD 의 내용을 받아 집계한다.
if [ -f "$COUNTER" ]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  files=()
  # 녹음 정리본은 고치지 않는 받아쓰기 기록이라 항목 e 에서 제외한다 (#1287). HEAD 트리 한 번으로 판별한다.
  transcripts=$(gh api "repos/$REPO/git/trees/$HEAD_SHA?recursive=1" -q '.tree[].path' 2>/dev/null \
    | bash "$SCRIPT_DIR/final-check-transcripts.sh" $pr_names)
  [ -n "$transcripts" ] && printf '참고 (실패 아님): 녹음 정리본은 항목 e 에서 제외한다:\n%s\n' "$transcripts"
  while IFS= read -r f; do
    case "$f" in *.md) ;; *) continue ;; esac
    grep -qxF -- "$f" <<<"$transcripts" && continue
    mkdir -p "$tmp/$(dirname "$f")"
    if gh api "repos/$REPO/contents/$f?ref=$HEAD_SHA" -H 'Accept: application/vnd.github.raw' >"$tmp/$f" 2>/dev/null; then
      files+=("$f")
    fi
  done <<<"$pr_names"
  if [ "${#files[@]}" -gt 0 ]; then
    hits=$(cd "$tmp" && python3 "$COUNTER" "${files[@]}" 2>&1 || true)
    # PR 이 추가한 줄(+ 줄의 새 파일 기준 줄 번호)을 `파일:줄` 로 모은다. 기존 줄의 PN7 · PN8 · PN9 는 이 PR 의 몫이 아니다.
    added=$(gh pr diff "$PR" 2>/dev/null | awk '
      /^\+\+\+ b\// { f=substr($0, 7); next }
      /^\+\+\+ / { f=""; next }
      /^@@/ { match($0, /\+[0-9]+/); n=substr($0, RSTART+1, RLENGTH-1)+0; next }
      f=="" || /^---/ { next }
      /^\+/ { print f ":" n; n++; next }
      /^-/ { next }
      { n++ }
    ')
    doc_all=$(grep -E '\[PN[789]\]' <<<"$hits" || true)
    doc_new=$(while IFS= read -r l; do
      [ -n "$l" ] && grep -qxF -- "${l%% *}" <<<"$added" && printf '%s\n' "$l"
    done <<<"$doc_all")
    total=$(grep -c . <<<"$doc_all" || true)
    new=$(grep -c . <<<"$doc_new" || true)
    other=$(grep -vE '\[PN[789]\]' <<<"$hits" | sed '/^$/d' || true)
    [ -n "$other" ] && printf '참고 (실패 아님):\n%s\n' "$other"
    [ "${total:-0}" -gt 0 ] && echo "참고 (실패 아님): 기존 줄의 PN7 · PN8 · PN9 $((total - new))건"
    [ "${new:-0}" -gt 0 ] && { fail e "PR 이 추가한 줄의 PN7 · PN8 · PN9 ${new}건"; head -20 <<<"$doc_new"; }
  fi
else
  echo "참고: 카운터를 찾지 못해 문서 검출을 건너뛴다 ($COUNTER)"
fi

# j. 이슈 연결. 연결 이슈 목록은 h 의 필수 판정도 함께 쓴다
if issues=$(gh pr view "$PR" --json closingIssuesReferences -q '.closingIssuesReferences[].number' 2>/dev/null); then issues_rc=0; else issues_rc=1; issues=""; fi
if [ "$issues_rc" -ne 0 ]; then
  fail j "연결 이슈를 조회하지 못했다. 조회를 고친 뒤 다시 실행한다"
else
  jtmp=$(mktemp)
  gh pr view "$PR" --json body -q .body >"$jtmp" 2>/dev/null || :
  link_failure=$(issue_link_failure "$(printf '%s\n' "$issues" | grep -c .)" "$jtmp")
  rm -f "$jtmp"
  [ -n "$link_failure" ] && fail j "$link_failure"
fi

# f. 판단 점검 노트
if [ ! -f "$NOTES" ]; then
  fail f "노트 파일이 없다 (--notes <파일>). 절: ## 설계 반영 / ## 서브 에이전트 산출물 / ## 교정"
  fail h "주장 검증: 노트 파일이 없다"
else
  for sec in "설계 반영" "서브 에이전트 산출물" "교정"; do
    [ -z "$(section_body "$sec")" ] && fail f "노트의 ## $sec 절이 없거나 비어 있다"
  done
  # 필수 판정 (ADR-0056): 설계 원천 경로 변경 · 연결 이슈의 What 변경. 판정하지 못하면 필수로 읽는다
  claim_required=()
  [ "$pr_names_rc" -ne 0 ] && claim_required+=("변경 파일 조회 실패")
  design_hits=$(printf '%s\n' "$pr_names" | design_source_hits "$ROOT")
  [ -n "$design_hits" ] && claim_required+=("설계 원천 $(printf '%s\n' "$design_hits" | head -3 | paste -sd, -)")
  if [ "$issues_rc" -eq 0 ]; then
    wtmp=$(mktemp -d)
    for n in $issues; do
      if gh issue view "$n" --json body -q .body >"$wtmp/body" 2>/dev/null \
        && gh issue view "$n" --json comments -q '.comments[].body' >"$wtmp/comments" 2>/dev/null; then
        reason=$(what_change_reason "$n" "$wtmp/body" "$wtmp/comments")
        [ -n "$reason" ] && claim_required+=("$reason")
      else
        claim_required+=("#$n 조회 실패")
      fi
    done
    rm -rf "$wtmp"
  else
    claim_required+=("연결 이슈 조회 실패")
  fi
  required_reason=$(printf '%s\n' "${claim_required[@]:-}" | sed '/^$/d' | paste -sd';' - | sed 's/;/ · /g')
  emergency=0; emergency_open && emergency=1
  if [ -n "$required_reason" ]; then echo "주장 검증: 필수 ($required_reason)"; else echo "주장 검증: 권장"; fi
  review_failure=$(claim_check_failure "$NOTES" "$required_reason" "$emergency")
  [ -n "$review_failure" ] && fail h "주장 검증: $review_failure"
  if [ "$(claim_round_count "$NOTES")" -gt 0 ]; then
    input_failure=$(claim_input_failure "$NOTES")
    [ -n "$input_failure" ] && fail h "주장 검증 입력: $input_failure"
  fi
fi

# g. 커밋 정리: 이슈마다 커밋 하나 (ADR-0039). 머지할 커밋이 로컬에 없으면 PR 의 커밋 목록으로 판정한다.
commit_msgs=$(commit_messages_since_merge_base "origin/$BASE_BRANCH" "$HEAD_SHA" 2>/dev/null \
  || gh pr view "$PR" --json commits -q '.commits[] | (.messageHeadline + "\n" + .messageBody + "\u001e")' 2>/dev/null || true)
commit_failure=$(printf '%s' "$commit_msgs" | commit_issue_failure)
[ -n "$commit_failure" ] && fail g "$commit_failure (합친 뒤 푸시는 git push --force-with-lease=<브랜치>:<원격 현재 sha>)"

record() {
  local result="$1" end_ms
  end_ms=$(python3 -c 'import time; print(int(time.time()*1000))')
  mkdir -p "$(dirname "$METRICS_FILE")"
  jq -nc --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg repo "$REPO" --argjson pr "$PR" --arg result "$result" \
    --argjson failed "$(printf '%s\n' "${failed[@]:-}" | sed '/^$/d' | sort -u | jq -R . | jq -sc .)" \
    --argjson d "$((end_ms - START_MS))" \
    --argjson claim "$(claim_round_summary "${NOTES:-}" 2>/dev/null || echo null)" \
    '{ts:$ts,repo:$repo,pr:$pr,result:$result,failed:$failed,duration_ms:$d,claim_check:$claim}' >>"$METRICS_FILE"
}

if [ "${#failed[@]}" -gt 0 ]; then
  record fail
  echo "최종 점검 실패 (PR $PR, HEAD ${HEAD_SHA:0:7}). 고친 뒤 다시 실행한다." >&2
  exit 1
fi

mkdir -p "$CACHE_DIR"
RECORD="$CACHE_DIR/${REPO/\//__}__${PR}.json"
jq -nc --argjson pr "$PR" --arg head "$HEAD_SHA" --arg branch "$BRANCH" --arg repo "$REPO" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --rawfile notes "$NOTES" \
  '{pr:$pr,head:$head,branch:$branch,repo:$repo,at:$at,notes:$notes}' >"$RECORD"
record pass
# 레포 유형 판독은 개방 스크립트의 함수 하나를 같이 쓴다. 판독기가 둘이면 언젠가 다르게 읽는다.
OPS_AGENT_GATE_LIB=1 . "$SCRIPT_DIR/action-gate-allow.sh"
pass_guidance "$(repo_type)" "$PR" "$HEAD_SHA" "$RECORD"
exit 0
