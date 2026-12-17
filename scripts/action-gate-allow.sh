#!/usr/bin/env bash
# action-gate-allow.sh — ops-agent 한시 권한 세션 허용 마커 관리.
#
# pre-tool-use.mjs 의 "한시 권한" 는 되돌리기 어려운/외부 영향 행위(클러스터 mutation·
# PR 머지·릴리즈·force push·리소스 삭제)를 이 마커가 있을 때만 통과시킨다.
# 사용자 명시 승인 후에만 켤 것.
#
# 사용: action-gate-allow.sh on|off|status [scopes] [ttl_minutes] [session_id]
#   on      마커 생성 (기본 TTL 30분).
#           scopes 를 주면 그 갈래만 열린다. 생략하면 all 이고 모든 갈래가 열린다.
#           두 번째 인자가 숫자면 이전 형식(ttl)으로 읽어 all 로 연다.
#           **기존 마커를 대체한다.** 합집합으로 열지 않는다: 합치면 TTL 도 함께 연장되어
#           먼저 연 갈래의 개방 시간이 사람이 의도한 길이를 넘긴다. 두 갈래가 필요하면
#           `on a,b` 로 한 번에 연다. 차단 메시지가 이미 열린 갈래를 담은 명령을 제시한다.
#           살아 있는 마커를 덮어쓸 때 **잃는 갈래가 있으면** 알린다. 새 목록이 이전을
#           모두 포함하면 사라지는 것이 없으므로 알리지 않는다.
#   off     마커 삭제 (즉시 차단 복귀).
#   status  현재 허용 상태 출력. 갈래·잔여 시간·만료 여부를 사람이 읽는 형태로 낸다.
#           어시스턴트가 착수 전에 이 명령으로 판정한다 (docs/action-gate.md 개방 절차 0단계).
#           읽기만 하므로 어시스턴트가 직접 실행해도 자기 수정으로 차단되지 않는다.
#
# 갈래 목록 (차단 메시지가 해당 갈래를 담은 명령을 그대로 제시한다):
#   cluster-write         kubectl·argocd·helm mutation (kubectl exec·cp 포함, 호환)
#   cluster-exec          kubectl exec·cp 만 (쓰기 갈래를 열지 않고 진입만)
#   repo-merge            gh pr merge
#   repo-release          gh release create/edit/delete
#   repo-delete           gh repo delete/archive
#   git-force             force push · 원격 브랜치 삭제
#   git-default-push      기본 브랜치 직접 push
#   worktree-destructive  git reset --hard · clean · branch -D · restore
#   issue-create          이슈 생성 (gh-issue.sh create · issue-create.sh). all 에 포함되지 않음. 열지 않아도 직접 요청은 통과, 나머지는 승인 화면
#   access-emergency      접근 대상 허용 목록의 미등록 · 범위 밖 조회 (all 에 포함되지 않음, 이 갈래만 열면 기본 15분)
#   emergency             긴급 모드: 전문가 경유 게이트와 최종 점검의 필수 주장 검증을 건너뜀 (all 에 포함되지 않음, 대외비 · 인증 · 위 갈래는 그대로)
#   all                   전부 (access-emergency · emergency · issue-create 제외)
#
# 시간만으로 열면 열린 동안 승인 대상이 아니던 갈래까지 통과한다. 갈래를 함께 담는
# 이유가 그것이다. TTL 은 개방 시간만 정하고 범위는 정하지 않는다.
set -euo pipefail

MARKER="$HOME/.claude/ops-agent/.cache/action-gate-allow.json"

# 살아 있는 마커를 덮어쓸 때 **잃는 갈래만** 알린다. 조용히 대체하면 앞서 연 갈래가
# 사라진 것을 아무도 모르고, 그 갈래가 필요한 명령이 다시 차단된다 (#353).
#
# 새 목록이 이전을 모두 포함하면 사라지는 것이 없으므로 알릴 것이 없다. 그때도 알리면
# 신호가 아니라 소음이고, 제시하는 명령에 같은 갈래가 두 번 들어간다 (#388).
#
# 사용: warn_lost_scopes <이전 갈래 csv> <새 갈래 csv>
warn_lost_scopes() {
  prev_scopes=$(printf '%s' "$1" | tr -d ' ')
  new_scopes="$2"
  [ -n "$prev_scopes" ] || return 0
  new_csv=",$(printf '%s' "$new_scopes" | tr -d ' '),"
  if [ "${new_csv#*,all,}" != "$new_csv" ]; then
    # all 은 긴급 조회 갈래를 담지 않는다 (#1327). 그 갈래만 잃는다
    if [ "${new_csv#*,access-emergency,}" = "$new_csv" ] && [ "${prev_scopes/access-emergency/}" != "$prev_scopes" ]; then
      echo "[action-gate-allow] 긴급 조회 갈래 access-emergency 는 all 에 포함되지 않아 닫힙니다. 함께 열려면 on all,access-emergency 형태로 실행하세요." >&2
    fi
    prev_items=",${prev_scopes},"
    if [ "${new_csv#*,emergency,}" = "$new_csv" ] && [ "${prev_items#*,emergency,}" != "$prev_items" ]; then
      echo "[action-gate-allow] 긴급 모드 갈래 emergency 는 all 에 포함되지 않아 닫힙니다. 함께 열려면 on all,emergency 형태로 실행하세요." >&2
    fi
    return 0
  fi
  # 부분 문자열이 아니라 항목으로 본다. 이름에 all 을 담은 갈래가 생기면 오판한다.
  prev_csv=",$prev_scopes,"
  if [ "${prev_csv#*,all,}" != "$prev_csv" ]; then
    echo "[action-gate-allow] 전체 개방(all)이 닫히고 갈래 ${new_scopes} 만 열립니다. 전부 열려면 on all 로 실행하세요." >&2
    return 0
  fi
  # 새 목록에 없는 이전 갈래만 고른다.
  lost=$(printf '%s\n' "$prev_scopes" | tr ',' '\n' | while IFS= read -r ps; do
    [ -z "$ps" ] && continue
    if [ "${new_csv#*,$ps,}" = "$new_csv" ]; then printf '%s,' "$ps"; fi
  done)
  lost="${lost%,}"
  [ -n "$lost" ] || return 0
  echo "[action-gate-allow] 이전 갈래 ${lost} 가 닫힙니다. 함께 열려면 on ${new_scopes},${lost} 형태로 실행하세요." >&2
}

# 머리 주석의 「갈래 목록」 이 유효한 갈래 이름의 원천이다. 이름 목록을 코드에 따로 두면
# 주석과 어긋난다. 오타 갈래는 아무것도 열지 않은 채 열린 것처럼 보이므로 여기서 거른다 (#439).
valid_scopes() {
  sed -n '/^# 갈래 목록/,/^#$/p' "${BASH_SOURCE[0]}" | sed -n 's/^#   \([a-z][a-z-]*\)  .*/\1/p'
}

# 현재 디렉토리 레포의 유형 (ADR-0028). 선언이 없거나 읽지 못하거나 모르는 값이면 work.
repo_type() {
  root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo work; return 0; }
  t=$(sed -n 's/.*"type"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$root/.ops-agent/repo-type.json" 2>/dev/null | head -1)
  case "$t" in
    storage|principle|work) echo "$t" ;;
    *) echo work ;;
  esac
}

# 테스트가 함수만 불러 쓸 때는 여기서 멈춘다. 마커를 만들지 않는다.
[ "${OPS_AGENT_GATE_LIB:-}" = "1" ] && return 0

cmd="${1:-status}"

case "$cmd" in
  on)
    arg2="${2:-}"
    if [[ "$arg2" =~ ^[0-9]+$ ]]; then
      # 이전 형식: on [ttl] [session_id]
      scopes="all"
      ttl="$arg2"
      sid="${3:-}"
    else
      scopes="${arg2:-all}"
      # 긴급 조회 갈래만 열면 기본 개방 시간이 짧다 (#1327). 다른 갈래와 함께 열면 30분이다
      default_ttl=30
      [ "$(printf '%s' "$scopes" | tr -d ' ')" = "access-emergency" ] && default_ttl=15
      ttl="${3:-$default_ttl}"
      sid="${4:-}"
    fi

    # 갈래를 공백으로 나열하면 둘째 갈래가 ttl 자리로 들어온다. 그대로 두면 아래
    # 산술식이 하이픈을 뺄셈으로 읽고 set -u 가 정의되지 않은 이름에서 죽는다.
    # 죽은 자리의 문구는 원인을 가리키지 못하고, 마커에는 첫 갈래만 열린 채 남는다.
    # 사용자는 둘 다 열렸다고 여긴다 (#414).
    if ! [[ "$ttl" =~ ^[0-9]+$ ]]; then
      echo "[action-gate-allow] ttl 은 숫자여야 합니다: ${ttl}" >&2
      echo "[action-gate-allow] 갈래를 여러 개 열려면 쉼표로 나열하세요 — on ${scopes},${ttl}" >&2
      exit 1
    fi

    # 쉼표 목록을 JSON 배열로. 공백은 제거하고 빈 항목은 넣지 않는다.
    # 마지막 항목에 개행이 없으면 read 가 거짓을 돌려주고 그 항목이 사라진다. %s\n 로 닫는다.
    scopes_json=$(printf '%s\n' "$scopes" | tr ',' '\n' | while IFS= read -r s; do
      s="${s// /}"
      [ -n "$s" ] && printf '"%s",' "$s"
    done)
    scopes_json="[${scopes_json%,}]"
    [ "$scopes_json" = "[]" ] && scopes_json='["all"]'

    valid=$(valid_scopes)
    bad=$(printf '%s\n' "$scopes" | tr ',' '\n' | while IFS= read -r s; do
      s="${s// /}"
      [ -z "$s" ] && continue
      printf '%s\n' "$valid" | grep -qx -- "$s" || printf '%s,' "$s"
    done)
    if [ -n "$bad" ]; then
      echo "[action-gate-allow] 없는 갈래입니다: ${bad%,}" >&2
      echo "[action-gate-allow] 유효한 갈래: $(printf '%s' "$valid" | tr '\n' ' ')" >&2
      exit 1
    fi

    # 살아 있는 마커만 대상이다. 만료된 마커는 이미 아무것도 열고 있지 않다.
    if [ -f "$MARKER" ]; then
      prev_exp=$(sed -n 's/.*"expiresAt":\([0-9]*\).*/\1/p' "$MARKER")
      prev_scopes=$(sed -n 's/.*"scopes":\[\([^]]*\)\].*/\1/p' "$MARKER" | tr -d '"' | tr -d ' ')
      if [ -n "$prev_exp" ] && [ "$prev_exp" -gt "$(( $(date +%s) * 1000 ))" ] 2>/dev/null; then
        warn_lost_scopes "$prev_scopes" "$scopes"
      fi
    fi

    # 업무 · 사상 유형 레포에서는 훅이 병합을 거부한다 (ADR-0028). 개방은 막지 않는다:
    # 실행 위치가 대상 레포가 아닐 수 있고, 실제 보장은 훅이 한다. 경고만 낸다.
    case ",$(printf '%s' "$scopes" | tr -d ' ')," in
      *,repo-merge,*|*,all,*)
        rt=$(repo_type)
        if [ "$rt" != "storage" ]; then
          echo "[action-gate-allow] 이 레포(유형: ${rt})에서는 병합이 거부된다. 웹에서 병합 (ADR-0028)." >&2
        fi
        ;;
    esac

    mkdir -p "$(dirname "$MARKER")"
    now_ms=$(( $(date +%s) * 1000 ))
    exp=$(( now_ms + ttl * 60000 ))
    if [ -n "$sid" ]; then
      printf '{"expiresAt":%s,"scopes":%s,"sessionId":"%s"}\n' "$exp" "$scopes_json" "$sid" > "$MARKER"
    else
      printf '{"expiresAt":%s,"scopes":%s}\n' "$exp" "$scopes_json" > "$MARKER"
    fi
    echo "[action-gate-allow] ON (갈래 ${scopes}, TTL ${ttl}m${sid:+, session ${sid}})"
    ;;
  off)
    rm -f "$MARKER"
    # 레거시 마커도 함께 정리
    rm -f "$HOME/.claude/ops-agent/.cache/cluster-write-allow.json"
    echo "[action-gate-allow] OFF"
    ;;
  status)
    # 마커 원문만 찍으면 만료 시각이 epoch 밀리초라 읽는 쪽이 계산해야 한다. 계산을
    # 넘기면 판정이 흔들리므로 여기서 끝낸다 (#406).
    if [ ! -f "$MARKER" ]; then
      echo "[action-gate-allow] CLOSED (마커 없음)"
      exit 0
    fi
    marker=$(cat "$MARKER")
    exp_ms=$(printf '%s' "$marker" | sed -n 's/.*"expiresAt":\([0-9]*\).*/\1/p')
    scopes=$(printf '%s' "$marker" | sed -n 's/.*"scopes":\[\([^]]*\)\].*/\1/p' | tr -d '"')
    now_ms=$(( $(date +%s) * 1000 ))
    if [ -z "$exp_ms" ] || [ "$now_ms" -ge "$exp_ms" ]; then
      echo "[action-gate-allow] EXPIRED (갈래 ${scopes:-?})"
      exit 0
    fi
    echo "[action-gate-allow] OPEN  갈래: ${scopes:-?}  잔여: $(( (exp_ms - now_ms + 59000) / 60000 ))분"
    ;;
  *)
    echo "usage: $0 on|off|status [scopes] [ttl_minutes] [session_id]" >&2
    exit 1
    ;;
esac
