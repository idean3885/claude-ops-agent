#!/usr/bin/env bash
# post-merge-sync.sh — ops-agent 플러그인 머지 후 로컬 동기
# PR 머지로 origin/main 에 반영된 새 버전을 로컬 캐시에 반영한다.
# 워킹 카피 실행이면 워킹 카피를 머지 결과로 맞춘다. 원격 마켓플레이스 설치면
# 마켓플레이스 업데이트 → 로컬 캐시 git 복원 → 활성 세션 경로 복원 → 검증
#
# 버전 범프·커밋·직접 push 는 하지 않는다. 버전은 머지 직후 자동 릴리즈 워크플로가
# 끊는다 (ADR-0040). 이 스크립트는 그 잡이 끝나기를 기다린 뒤 받는다.
#
# Usage: ./scripts/post-merge-sync.sh
# 선행 조건: 대상 PR 이 origin/main 에 이미 머지되어 있어야 한다.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PLUGIN_NAME="ops-agent@ops-agent"
REMOTE_URL="${OPS_AGENT_REMOTE_URL:-https://github.com/idean3885/claude-ops-agent.git}"

# --- Step 0: 자동 릴리즈 잡 대기 ---
# 머지 직후 바로 받으면 잡이 버전을 끊기 전이라 받을 것이 없다. 가장 최근 main 잡을 기다린다.
# gh 가 없거나 잡을 찾지 못하면 기다리지 않고 지나간다 (Step 3 이 받은 것 없음을 알린다).
# 머지 직후에는 새 잡이 아직 등록되지 않았을 수 있다. 끝난 이전 잡을 고르지 않도록 머지 커밋으로 찾는다.
if command -v gh >/dev/null 2>&1; then
  REPO="${OPS_AGENT_REPO:-idean3885/claude-ops-agent}"
  git -C "$ROOT_DIR" fetch origin --quiet 2>/dev/null || true
  MERGE_SHA=$(git -C "$ROOT_DIR" rev-parse origin/main 2>/dev/null || true)
  RUN_ID=""
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    RUN_ID=$(gh run list -R "$REPO" -w release.yml -b main -L 5 --json databaseId,headSha \
      --jq ".[] | select(.headSha == \"$MERGE_SHA\") | .databaseId" 2>/dev/null | head -1 || true)
    [ -n "$RUN_ID" ] && break
    # 릴리즈 커밋 자체는 잡을 띄우지 않는다. 이미 릴리즈 커밋이면 기다릴 잡이 없다.
    git -C "$ROOT_DIR" log -1 --format=%s origin/main 2>/dev/null | grep -q '^chore: release ' && break
    sleep 5
  done
  if [ -n "$RUN_ID" ]; then
    echo "⏳ 자동 릴리즈 잡 대기: $RUN_ID"
    gh run watch "$RUN_ID" -R "$REPO" --exit-status >/dev/null 2>&1 \
      || { echo "✘ 자동 릴리즈 잡 실패: gh run view $RUN_ID 로 원인을 보고 롤포워드로 고칩니다" >&2; exit 1; }
  fi
fi

# --- 머지된 버전 확인 (origin/main 기준) ---
# 로컬 체크아웃 상태와 무관하게 원격 main 의 VERSION 을 동기 기준으로 삼는다. 잡이 끊은 릴리즈 커밋을 받으려 다시 받는다.
git -C "$ROOT_DIR" fetch origin --quiet 2>/dev/null || true
NEW_VERSION=$(git -C "$ROOT_DIR" show origin/main:VERSION 2>/dev/null || cat "$ROOT_DIR/VERSION")
echo "📦 동기 대상 버전: $NEW_VERSION"

# --- 워킹 카피 실행이면 워킹 카피를 맞추고 끝낸다 (ADR-0055) ---
# 로컬 디렉토리 마켓플레이스로 설치하면 플러그인이 그 폴더를 그대로 읽는다. 캐시를 받을 것이 없고,
# 아래 캐시 단계는 실행 경로를 다시 캐시로 돌릴 수 있다. 워킹 카피의 main 을 머지 결과로 맞춘다.
# 아직 올리지 않은 로컬 커밋(다음 일과 마무리 몫)은 그 위로 다시 쌓는다.
FOLDER=$(claude plugin list --json 2>/dev/null | python3 -c "
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
for p in (d if isinstance(d,list) else d.get('plugins',[])):
    if p.get('id')=='$PLUGIN_NAME' and p.get('readFromFolder'): print(p['readFromFolder'])
" 2>/dev/null || true)
if [ -n "$FOLDER" ]; then
  BRANCH=$(git -C "$FOLDER" branch --show-current)
  [ "$BRANCH" = "main" ] || { echo "✘ 워킹 카피가 main 이 아닙니다 ($BRANCH): $FOLDER" >&2; exit 1; }
  if ! git -C "$FOLDER" diff --quiet || ! git -C "$FOLDER" diff --cached --quiet; then
    echo "✘ 워킹 카피에 커밋하지 않은 변경이 있습니다. 로컬 커밋한 뒤 다시 실행합니다: $FOLDER" >&2; exit 1
  fi
  if git -C "$FOLDER" merge --ff-only --quiet origin/main 2>/dev/null; then
    echo "✔ 워킹 카피를 origin/main 으로 맞춤"
  elif git -C "$FOLDER" rebase --quiet origin/main; then
    echo "✔ 올리지 않은 로컬 커밋을 origin/main 위로 다시 쌓음"
    # 다시 쌓으면 로컬 커밋의 체인지로그 항목이 방금 끊긴 릴리즈 절 아래로 갈 수 있다. Unreleased 로 되돌린다
    ENTRIES=$(git -C "$FOLDER" diff origin/main..HEAD -- CHANGELOG.md | sed -n 's/^+\(\* .*\)$/\1/p')
    if [ -n "$ENTRIES" ]; then
      MOVED=$(ROOT_DIR="$FOLDER" ENTRIES="$ENTRIES" python3 "$FOLDER/scripts/changelog.py" requeue)
      if [ "${MOVED:-0}" -gt 0 ]; then
        git -C "$FOLDER" commit --quiet -m "chore: 다시 쌓은 체인지로그 항목을 Unreleased 로 되돌린다" -- CHANGELOG.md
        echo "✔ 체인지로그 항목 ${MOVED}건을 Unreleased 로 되돌림"
      fi
    fi
  else
    git -C "$FOLDER" rebase --abort 2>/dev/null || true
    echo "✘ 로컬 커밋이 머지 결과와 부딪힙니다. 워킹 카피는 그대로 두었습니다: $FOLDER" >&2; exit 1
  fi
  LOCAL_VERSION=$(cat "$FOLDER/VERSION")
  [ "$LOCAL_VERSION" = "$NEW_VERSION" ] || { echo "✘ 버전 불일치 — 워킹 카피: $LOCAL_VERSION, 기대: $NEW_VERSION" >&2; exit 1; }
  echo "✅ 동기 완료: ops-agent $NEW_VERSION (워킹 카피 실행. 실행 중인 세션은 /reload-plugins)"
  exit 0
fi

# --- 캐시 경로 + update 전 기존 버전 캡처 ---
# PLUGIN_NAME = "{plugin}@{marketplace}" → ~/.claude/plugins/cache/{marketplace}/{plugin}/{version}/
PLUGIN_PART="${PLUGIN_NAME%%@*}"
MARKETPLACE_PART="${PLUGIN_NAME##*@}"
CACHE_BASE="$HOME/.claude/plugins/cache/$MARKETPLACE_PART/$PLUGIN_PART"
# `claude plugins update` 는 이전 버전 캐시 디렉토리를 제거한다. update 후에 "남은 디렉토리"를 순회하면
# 복원 대상이 이미 사라진 뒤다. 활성 세션 hook 경로를 복원하려면 update 직전의 버전 목록을 먼저 기록한다.
BEFORE_VERSIONS=""
[ -d "$CACHE_BASE" ] && BEFORE_VERSIONS=$(ls -1 "$CACHE_BASE" 2>/dev/null || true)

# --- Step 1: 마켓플레이스 업데이트 ---
# `claude plugins update` 는 대상을 찾지 못해 실패해도 exit 0 을 반환한다(실측).
# 종료 코드만 검사하면 실패가 성공으로 통과해 Step 2·3 까지 흘러간 뒤에야 드러난다.
# 실패 문구를 직접 검사해 이 지점에서 끊는다.
UPDATE_OUT=$(claude plugins update "$PLUGIN_NAME" 2>&1) || true
echo "$UPDATE_OUT"
if printf '%s' "$UPDATE_OUT" | grep -qE 'Failed to update|not found'; then
  echo "✘ 마켓플레이스 업데이트 실패 — 플러그인 식별자($PLUGIN_NAME) 를 확인하세요"
  exit 1
fi
echo "✔ 마켓플레이스 업데이트 완료"

# --- Step 2: 새 캐시 디렉토리 git 복원 ---
NEW_CACHE="$CACHE_BASE/$NEW_VERSION"

if [ -d "$NEW_CACHE" ] && [ ! -d "$NEW_CACHE/.git" ]; then
  cd "$NEW_CACHE"
  git init --quiet
  git remote add origin "$REMOTE_URL" 2>/dev/null || true
  git add -A
  git commit -m "init: sync from marketplace $NEW_VERSION" --quiet
  echo "✔ 캐시 git 복원 ($NEW_VERSION)"
fi

# --- Step 2b: 신버전보다 낮은 버전 경로를 신버전 심볼릭으로 맞춘다 ---
# 활성 세션의 PreToolUse / SessionStart hook 은 시작 시점에 결정된 plugin root 경로(이전 버전)를
# 계속 호출한다. 그 경로가 사라지면 hook 이 ENOENT 로 실패하고, 이전 실디렉토리로 남아 있으면
# 세션이 끝날 때까지 이전 코드가 실행된다.
#
# 이 스크립트는 안전장치(대외비 가드·한시 권한) 코드를 배치한다. 이전 경로 잔존은 곧 이전 가드
# 잔존이다. 실제로 가드를 두 번 고친 뒤에도 이전 경로에는 첫 결함이 남아 있었다. 버전 표시는
# 최신인데 검사는 고쳐지기 전 코드가 수행하고 있었다.
#
# 그래서 판정 기준은 존재 형태(심볼릭인가)가 아니라 버전 비교다. session-start.mjs 의
# cleanupStaleVersions() 가 같은 기준을 쓰지만 다음 세션에만 적용된다. 이 단계는 머지 직후
# 그 자리에서 맞춘다.

# "1.2.3" → 비교 가능한 정수 키. 각 자리 1000 미만 전제 (VERSION 컨벤션).
# macOS 기본 sort 에 -V 가 없어 자리별로 직접 만든다.
semver_key() {
  local major minor patch
  IFS=. read -r major minor patch <<< "$1"
  printf '%d%03d%03d\n' "$((10#${major:-0}))" "$((10#${minor:-0}))" "$((10#${patch:-0}))"
}

NEW_KEY=$(semver_key "$NEW_VERSION")
# update 가 제거한 이름(BEFORE)과 남긴 이름(현재 목록)이 모두 대상이다. 한쪽만 보면 누락된다.
CANDIDATES=$(printf '%s\n%s\n' "$BEFORE_VERSIONS" "$(ls -1 "$CACHE_BASE" 2>/dev/null || true)" \
  | grep -v '^$' | sort -u || true)

RESTORED=0
for OLD_NAME in $CANDIDATES; do
  [ "$OLD_NAME" = "$NEW_VERSION" ] && continue
  # 버전 디렉토리가 아니면(워크트리·개발 경로) 비교 기준이 없다. 건드리지 않는다.
  [[ "$OLD_NAME" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  # 신버전보다 높으면 보존한다. 다른 세션이 상위 버전을 쓰는 중일 수 있다.
  [ "$(semver_key "$OLD_NAME")" -gt "$NEW_KEY" ] && continue

  TARGET="$CACHE_BASE/$OLD_NAME"
  if [ -L "$TARGET" ]; then
    ln -sfn "$NEW_VERSION" "$TARGET"
  elif [ -d "$TARGET" ]; then
    # 디렉토리를 심볼릭으로 원자 교체하는 수단은 없다 — rename 은 디렉토리 위에 심볼릭을 덮지 못한다.
    # 대신 실패 구간을 줄인다. mv 로 비켜두고 즉시 심볼릭을 만든 뒤, 오래 걸리는 삭제를 마지막에 한다.
    # 반대 순서(rm -rf 먼저)면 트리 삭제에 걸리는 시간 전체가 hook 실패 구간이 된다.
    STALE="$TARGET.stale.$$"
    mv "$TARGET" "$STALE"
    ln -sfn "$NEW_VERSION" "$TARGET"
    rm -rf "$STALE"
  else
    ln -sfn "$NEW_VERSION" "$TARGET"
  fi
  echo "✔ 이전 버전 경로 정렬: $OLD_NAME → $NEW_VERSION (활성 세션 hook 유지)"
  RESTORED=$((RESTORED + 1))
done
[ "$RESTORED" -eq 0 ] && echo "ℹ 정렬할 이전 버전 경로 없음"

# --- Step 3: 검증 ---
# 판정 기준은 캐시의 VERSION 과 origin/main 의 VERSION 이 같은가다. 이 비교는 버전이
# 올라갔을 때만 무언가를 말한다. 버전을 끊지 않은 머지는 캐시에 반영되지 않는데도 두 값이
# 같아서 통과한다. 그래서 이번 실행이 무언가를 받았는지 함께 적는다. 받은 것이 없으면
# 통과 표시를 반영으로 읽게 된다.
INSTALLED_VERSION=$(cat "$NEW_CACHE/VERSION" 2>/dev/null || echo "MISSING")
if [ "$INSTALLED_VERSION" = "$NEW_VERSION" ]; then
  if printf '%s\n' "$BEFORE_VERSIONS" | grep -qx "$NEW_VERSION"; then
    echo "ℹ 받은 것 없음 — 캐시가 이미 $NEW_VERSION 이었습니다"
    echo "  자동 릴리즈 잡이 버전을 끊지 않은 머지입니다 (Unreleased 가 비었거나 잡이 아직 뜨지 않음). 잡을 확인한 뒤 다시 실행하세요"
  fi
  echo "✅ 동기 완료: ops-agent $NEW_VERSION (origin/main VERSION 기준)"
else
  echo "✘ 버전 불일치 — 설치: $INSTALLED_VERSION, 기대: $NEW_VERSION"
  exit 1
fi
