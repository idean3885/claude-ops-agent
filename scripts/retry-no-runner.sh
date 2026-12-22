#!/usr/bin/env bash
# GitHub 가 러너를 주지 못해 취소된 빌드만 다시 실행한다 (#1558). .github/workflows/retry-no-runner.yml 이 부른다.
#
#   retry-no-runner.sh watch <실행 id>   러너를 받지 못한 실행이면 최대 2회 다시 실행하고, 그때마다 끝날 때까지 기다린다
#   retry-no-runner.sh decide            표준 입력의 작업 목록(JSON)을 판정한다. 다시 실행할 것이면 retry, 아니면 leave
#
# GITHUB_TOKEN 으로 다시 실행한 것이 끝나도 새 워크플로가 뜨지 않을 수 있어(GitHub 문서 「GITHUB_TOKEN」),
# 한 작업이 끝까지 지켜본다.
set -euo pipefail
LIMIT=2
# 러너를 받지 못한 작업은 15분에 취소된다(실측 2026-12: 8건 모두 15분 1 ~ 2초). 그보다 일찍 취소된 것은 사람이 멈춘 것이다.
WAITED_SECONDS=870

# 성공 · 건너뜀이 아닌 작업이 모두 「러너 없음 · 단계 없음 · 15분 대기 뒤 취소」일 때만 다시 실행한다.
# 하나라도 실제로 실행하다 실패했으면 그대로 둔다. 다시 실행해도 같은 오류이고 원인을 가린다.
decide() {
  jq -r --argjson waited "$WAITED_SECONDS" '
    [.jobs[] | select(.conclusion != "success" and .conclusion != "skipped")] as $bad
    | if ($bad | length) > 0 and ($bad | all(
        .conclusion == "cancelled" and ((.runner_name // "") == "") and ((.steps // []) | length) == 0
        and ((.completed_at | fromdate) - (.created_at | fromdate)) >= $waited))
      then "retry" else "leave" end'
}

watch() {
  local run="$1" base="repos/$GITHUB_REPOSITORY/actions/runs/$1" attempt count=0
  while :; do
    attempt="$(gh api "$base" --jq .run_attempt)"
    if [ "$(gh api "$base/attempts/$attempt/jobs?per_page=100" | decide)" != retry ]; then
      echo "실행 $run 의 시도 $attempt: 다시 실행하지 않는다"
      return 0
    fi
    if [ "$count" -ge "$LIMIT" ]; then
      echo "::error::실행 $run 이 다시 $LIMIT회 실행한 뒤에도 러너를 받지 못했다. 직접 다시 실행한다"
      return 1
    fi
    count=$((count + 1))
    echo "실행 $run 의 시도 $attempt: 러너를 받지 못했다. 다시 실행한다($count/$LIMIT)"
    gh api -X POST "$base/rerun-failed-jobs" >/dev/null
    # 새 시도가 보일 때까지 기다린 뒤, 끝날 때까지 기다린다.
    until [ "$(gh api "$base" --jq .run_attempt)" -gt "$attempt" ]; do sleep 5; done
    until [ "$(gh api "$base" --jq .status)" = completed ]; do sleep 30; done
  done
}

case "${1:-}" in
  watch) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "실행 id 가 숫자가 아니다" >&2; exit 2; }; watch "$2" ;;
  decide) decide ;;
  *) echo "retry-no-runner.sh: watch <실행 id> · decide" >&2; exit 2 ;;
esac
