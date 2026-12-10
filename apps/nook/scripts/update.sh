#!/usr/bin/env bash
# 업데이트 작업 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470).
# install.sh 가 이 파일을 ~/Library/Application Support/Nook/update.sh 로 복사하고 launchd 작업으로 등록한다.
# 앱은 원본 대조를 통과한 뒤 트리거 파일(update-request)에 요청을 쓰기만 하고, launchd 가 그 변경을 보고 이것을 띄운다.
# 그래서 앱의 자식이 아니고 앱의 손쉬운 사용 권한을 물려받지 않는다. 터미널 창도 없다. 출력은 launchd 가 로그 파일로 보낸다.
#   잠금 → 트리거를 읽고 지움 → 상태 running → 소스 경로 검사 → install.sh → 상태 succeeded · failed → 끝남
#   NOOK_UPDATE_INSTALL=<명령>  install.sh 대신 실행할 명령(셀프테스트용). 소스 경로를 첫 인자로 받는다.
set -uo pipefail
umask 077

SUPPORT="$HOME/Library/Application Support/Nook"
TRIGGER="$SUPPORT/update-request"
WORK="$SUPPORT/.update-request.processing"
STATUS="$SUPPORT/update-status.json"
LOCK="$SUPPORT/update.lock"
LOG="$HOME/Library/Logs/Nook/update.log"
CACHE="$HOME/.claude/plugins/cache"

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { echo "update.sh $(now): $*"; }

mkdir -p "$SUPPORT"

# 1. 실행 중 중복 실행 방지. 잠금을 쥔 프로세스가 없으면(강제 종료로 남은 잠금) 넘겨받는다.
if ! mkdir "$LOCK" 2>/dev/null; then
  holder="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    say "이미 실행 중이다(pid $holder). 이 요청은 그 작업이 끝난 뒤 다시 누른다."
    exit 0
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" || { say "잠금을 만들지 못했다."; exit 1; }
fi
echo $$ > "$LOCK/pid"

# 2. 트리거를 옮겨 읽는다(읽기와 지우기가 한 번에 일어나 같은 요청이 두 번 돌지 않는다).
#    트리거가 없으면 launchd 가 트리거를 지운 변경을 보고 다시 띄운 것이다. 상태를 건드리지 않고 끝난다.
if ! mv -f "$TRIGGER" "$WORK" 2>/dev/null; then
  rm -rf "$LOCK"
  exit 0
fi
field() { plutil -extract "$1" raw -o - "$WORK" 2>/dev/null; }
REQUEST="$(field requestedAt)"
SOURCE="$(field source)"
VERSION="$(field version)"
rm -f "$WORK"

# 상태 파일에 그대로 옮기는 값은 모양을 확인한 것만 쓴다.
[[ "$REQUEST" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || REQUEST=""
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || VERSION=""
LOG_JSON="${LOG//\\/\\\\}"; LOG_JSON="${LOG_JSON//\"/\\\"}"
FINISHED=0

write_status() {  # write_status <state> [종료 코드] [사유]
  local tmp="$STATUS.$$.tmp"
  {
    printf '{"at":"%s","log":"%s","request":"%s","state":"%s"' "$(now)" "$LOG_JSON" "${REQUEST:-unknown}" "$1"
    [ -n "$VERSION" ] && printf ',"version":"%s"' "$VERSION"
    [ -n "${2:-}" ] && printf ',"exitCode":%d' "$2"
    [ -n "${3:-}" ] && printf ',"reason":"%s"' "$3"
    printf '}\n'
  } > "$tmp" && mv -f "$tmp" "$STATUS"
}
finish() {  # finish <종료 코드> [사유]
  FINISHED=1
  if [ "$1" -eq 0 ]; then write_status succeeded 0; else write_status failed "$1" "${2:-install-failed}"; fi
}
on_exit() {
  [ "$FINISHED" = 1 ] || write_status failed "" interrupted
  rm -rf "$LOCK"
}
trap on_exit EXIT
trap 'exit 143' TERM INT HUP

write_status running
say "업데이트를 시작한다: 요청 ${REQUEST:-unknown} · 버전 ${VERSION:--} · 소스 $SOURCE"

if [ -z "$REQUEST" ] || [ -z "$VERSION" ] || [ -z "$SOURCE" ]; then
  say "요청의 모양이 다르다. 실행하지 않는다."
  finish 65 bad-request
  exit 65
fi

# 3. 소스 경로 검사. 앱의 PluginSource.isInside 와 같은 규칙이다: 심볼릭 링크를 푼 경로가 플러그인 캐시 아래여야 한다.
#    앱이 쓴 경로는 이미 푼 경로라 다시 풀어도 같아야 한다. 다르면 그 사이에 링크가 끼어든 것이다.
normalize() { local p; p="$(printf '%s' "$1" | tr -s /)"; printf '%s' "${p%/}"; }
inside_cache() {  # inside_cache <푼 경로> <푼 캐시> → 캐시 아래면 0
  local path root
  path="$(normalize "$1")"; root="$(normalize "$2")"
  case "$path" in /*) ;; *) return 1 ;; esac
  [ -n "$root" ] || return 1
  case "$root" in /*) ;; *) return 1 ;; esac
  case "$path/" in */./*|*/../*) return 1 ;; esac
  case "$path" in "$root"/?*) return 0 ;; *) return 1 ;; esac
}
SOURCE_REAL="$(cd "$SOURCE" 2>/dev/null && pwd -P)"
CACHE_REAL="$(cd "$CACHE" 2>/dev/null && pwd -P)"
if [ -z "$SOURCE_REAL" ] || [ -z "$CACHE_REAL" ] || [ "$SOURCE_REAL" != "$(normalize "$SOURCE")" ] \
  || ! inside_cache "$SOURCE_REAL" "$CACHE_REAL"; then
  say "소스가 플러그인 캐시 아래가 아니다. 실행하지 않는다: $SOURCE"
  finish 77 outside-plugin-cache
  exit 77
fi

# 4. 설치 명령. install.sh 는 이 작업 안이면(NOOK_UPDATE_JOB=1) 이 작업의 등록을 내리지 않는다.
export NOOK_UPDATE_JOB=1
if [ -n "${NOOK_UPDATE_INSTALL:-}" ]; then
  "$NOOK_UPDATE_INSTALL" "$SOURCE_REAL"
else
  bash "$SOURCE_REAL/scripts/install.sh"
fi
code=$?
finish "$code"
if [ "$code" -eq 0 ]; then
  say "업데이트를 마쳤다."
else
  say "업데이트가 실패했다(종료 $code). 위 출력을 확인한다."
fi
exit "$code"
