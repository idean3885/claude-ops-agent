#!/usr/bin/env bash
# 러너를 받지 못한 빌드의 판정과 재실행 횟수를 점검한다 (#1558). GitHub 는 부르지 않는다(가짜 gh).
# 판정이 넓어지면 실제 빌드 실패가 되풀이 실행되고, 좁아지면 릴리즈가 신호 없이 멈춘다.
set -uo pipefail
cd "$(dirname "$0")"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAIL=0
check() { if [ "$2" = "$3" ]; then echo "OK   $1"; else echo "FAIL $1: $2 (기대 $3)"; FAIL=1; fi; }
job() { printf '{"name":"%s","conclusion":%s,"runner_name":"%s","steps":%s,"created_at":"2026-12-22T09:12:08Z","completed_at":"%s"}' "$@"; }
OK_JOB="$(job decide '"success"' r1 '[{}]' 2026-12-22T09:12:20Z)"
SKIPPED="$(job release '"skipped"' '' '[]' 2026-12-22T09:27:10Z)"
NO_RUNNER="$(job 'app / build' '"cancelled"' '' '[]' 2026-12-22T09:27:10Z)"   # 실행 51019095743 시도 1 의 모양
decide() { printf '{"jobs":[%s]}' "$(IFS=,; echo "$*")" | bash retry-no-runner.sh decide; }

check "러너를 받지 못한 릴리즈 빌드" "$(decide "$OK_JOB" "$NO_RUNNER" "$SKIPPED")" retry
check "실행하다 실패한 빌드" "$(decide "$OK_JOB" "$(job build '"failure"' r2 '[{}]' 2026-12-22T09:30:00Z)")" leave
check "러너 대기와 실제 실패가 함께" "$(decide "$NO_RUNNER" "$(job t '"failure"' r2 '[{}]' 2026-12-22T09:30:00Z)")" leave
check "기다리는 중에 사람이 취소" "$(decide "$(job build '"cancelled"' '' '[]' 2026-12-22T09:14:00Z)")" leave
check "실행 중에 사람이 취소" "$(decide "$(job build '"cancelled"' r2 '[{}]' 2026-12-22T09:40:00Z)")" leave
check "모두 성공" "$(decide "$OK_JOB")" leave

# 가짜 gh: 시도 수를 파일에 두고, FIXED_AT 번째 시도부터 성공한다.
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
N="$(cat "$STATE")"
case "$*" in
  *rerun-failed-jobs*) echo $((N + 1)) > "$STATE" ;;
  *run_attempt*) echo "$N" ;;
  *.status*) echo completed ;;
  *jobs*) if [ "$N" -ge "$FIXED_AT" ]; then echo "{\"jobs\":[$OK_JOB]}"; else echo "{\"jobs\":[$NO_RUNNER]}"; fi ;;
esac
GH
chmod +x "$TMP/bin/gh"
run() { echo 1 > "$TMP/n"; STATE="$TMP/n" FIXED_AT="$1" OK_JOB="$OK_JOB" NO_RUNNER="$NO_RUNNER" GITHUB_REPOSITORY=o/r PATH="$TMP/bin:$PATH" \
  bash retry-no-runner.sh watch 1 >/dev/null; echo "$? $(cat "$TMP/n")"; }
check "두 번째 시도에서 성공하면 멈춘다" "$(run 2)" "0 2"
check "계속 받지 못하면 두 번 다시 실행하고 실패로 알린다" "$(run 99)" "1 3"
# 지켜보는 워크플로 이름이 릴리즈 워크플로의 이름과 같아야 뜬다. 어긋나면 신호 없이 재실행이 사라진다 (#1560).
check "릴리즈 워크플로만 지켜본다" "$(sed -n 's/^    workflows: \[\(.*\)\]$/\1/p' ../.github/workflows/retry-no-runner.yml)" "$(sed -n 's/^name: //p' ../.github/workflows/release.yml)"
exit $FAIL
