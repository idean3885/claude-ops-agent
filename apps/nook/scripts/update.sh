#!/usr/bin/env bash
# 업데이트 작업 (ADR-0053 「업데이트는 launchd 작업으로 실행한다」, #1470, #1525).
# install.sh 가 이 파일을 ~/Library/Application Support/Nook/update.sh 로 복사하고 launchd 작업으로 등록한다.
# 앱은 트리거 파일(update-request)에 릴리즈 번호를 쓰기만 하고, launchd 가 그 변경을 보고 이것을 띄운다.
# 그래서 앱의 자식이 아니고 앱의 손쉬운 사용 권한을 물려받지 않는다. 터미널도 없다. 출력은 launchd 가 로그 파일로 보낸다.
#   잠금 → 트리거를 읽고 지움 → 상태 running → 릴리즈의 설치 스크립트를 임시 폴더에 받음 → 버전 확인 → install.sh → 상태 succeeded · failed → 받은 것을 지움
# 받을 곳은 여기에 고정한다. 같은 사용자의 다른 프로그램이 트리거를 바꿔 써도 공개된 릴리즈만, 지금보다 높은 버전만 설치된다.
# 사람이 받아 둔 레포와 플러그인 설치본은 읽지도 고치지도 않는다. 다른 프로그램이 미리 고쳐 둔 소스에 서명하지 않기 위해서다.
#   셀프테스트용: NOOK_UPDATE_REPOSITORY=<레포>  NOOK_UPDATE_APP=<설치된 앱>  NOOK_UPDATE_INSTALL=<install.sh 대신 실행할 명령. 소스 경로를 첫 인자로 받는다>
set -uo pipefail
umask 077

SUPPORT="$HOME/Library/Application Support/Nook"
TRIGGER="$SUPPORT/update-request"
WORK="$SUPPORT/.update-request.processing"
STATUS="$SUPPORT/update-status.json"
LOCK="$SUPPORT/update.lock"
LOG="$HOME/Library/Logs/Nook/update.log"
REPOSITORY="${NOOK_UPDATE_REPOSITORY:-https://github.com/idean3885/claude-ops-agent}"
INSTALLED_APP="${NOOK_UPDATE_APP:-/Applications/Nook.app}"
FETCHED=""
# 지금 하는 일(downloading · signing · installing). 앱이 읽어 보인다. 뒤의 둘은 받은 릴리즈의 install.sh 가 쓴다.
export NOOK_UPDATE_STAGE="$SUPPORT/update-stage"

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
TAG="$(field tag)"
VERSION="$(field version)"
rm -f "$WORK"

# 상태 파일에 그대로 옮기는 값은 모양을 확인한 것만 쓴다.
[[ "$REQUEST" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || REQUEST=""
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || VERSION=""
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || TAG=""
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
  [ -z "$FETCHED" ] || rm -rf "${FETCHED:?}"
  rm -f "$NOOK_UPDATE_STAGE"
  rm -rf "$LOCK"
}
trap on_exit EXIT
trap 'exit 143' TERM INT HUP

write_status running
say "업데이트를 시작한다: 요청 ${REQUEST:-unknown} · 버전 ${VERSION:--} · 릴리즈 ${TAG:--}"

if [ -z "$REQUEST" ] || [ -z "$VERSION" ] || [ -z "$TAG" ]; then
  say "요청의 모양이 다르다. 실행하지 않는다."
  finish 65 bad-request
  exit 65
fi

# 3. 릴리즈의 설치 스크립트를 받는다. 주소에 refs/tags 를 넣어 같은 이름의 브랜치를 받지 않는다.
#    앱은 install.sh 가 같은 릴리즈에서 받아 원본과 대조한다. 개발 도구(git)를 쓰지 않고 사람의 curl 설정도 쓰지 않는다 (ADR-0057, #1533).
FETCHED="$(mktemp -d "${TMPDIR:-/tmp}/nook-update.XXXXXX")" || { finish 73 download-failed; exit 73; }
fetch_release() {
  curl -q --fail --silent --show-error --location --proto-redir '=https' --connect-timeout 15 --speed-limit 1000 --speed-time 60 \
    -o "$FETCHED/source.tar.gz" "$REPOSITORY/archive/refs/tags/$TAG.tar.gz" \
    && mkdir "$FETCHED/source" && tar -xzf "$FETCHED/source.tar.gz" -C "$FETCHED/source" --strip-components 1
}
echo downloading > "$NOOK_UPDATE_STAGE"
if ! fetch_release; then
  say "릴리즈를 받지 못했다: $TAG"
  finish 69 download-failed
  exit 69
fi
SOURCE="$FETCHED/source/apps/nook"

# 4. 받은 소스의 버전이 요청과 같고 설치된 앱보다 높을 때만 설치한다. 낮은 릴리즈로 내려가 고친 결함이 되살아나지 않게 한다.
higher() { awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, "."); for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 > y[i] + 0); exit 1 }'; }
if [ "$(tr -d '[:space:]' < "$SOURCE/VERSION" 2>/dev/null)" != "$VERSION" ] || [ ! -f "$SOURCE/scripts/install.sh" ]; then
  say "받은 릴리즈의 버전이 요청과 다르다. 설치하지 않는다: $TAG"
  finish 65 version-mismatch
  exit 65
fi
INSTALLED="$(plutil -extract CFBundleShortVersionString raw -o - "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null)"
if ! higher "$VERSION" "$INSTALLED"; then
  say "설치된 버전(${INSTALLED:--})보다 높지 않다. 설치하지 않는다: $VERSION"
  finish 77 not-newer
  exit 77
fi

# 5. 설치 명령. install.sh 는 새 앱의 서명을 확인한 뒤에만 쓰던 앱과 바꾸고, 바꾸다 실패하면 쓰던 앱을 다시 띄운다.
#    install.sh 는 이 작업 안이면(NOOK_UPDATE_JOB=1) 이 작업의 등록을 내리지 않는다.
#    받은 앱도 받은 폴더 안에 두어 끝나면 함께 지운다.
export NOOK_UPDATE_JOB=1 NOOK_DIST="$FETCHED/app"
if [ -n "${NOOK_UPDATE_INSTALL:-}" ]; then
  "$NOOK_UPDATE_INSTALL" "$SOURCE"
else
  bash "$SOURCE/scripts/install.sh"
fi
code=$?
# Nook 이 새 버전이 된 뒤의 실패는 업데이트를 다시 눌러 풀 수 없으므로 사유를 나눈다. 75 는 안의 앱만 실패한 것이다(install.sh APPS_FAILED).
REPLACED="$(plutil -extract CFBundleShortVersionString raw -o - "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null)"
if [ "$code" -ne 0 ] && [ "$REPLACED" = "$VERSION" ]; then
  if [ "$code" -eq 75 ]; then finish "$code" apps-failed; else finish "$code" setup-failed; fi
else
  # install.sh 가 앱을 받지 못했거나(76) 받은 앱이 원본과 다르다(78). app.sh 와 같은 값이다.
  case "$code" in 76) finish "$code" download-failed ;; 78) finish "$code" app-mismatch ;; *) finish "$code" ;; esac
fi
if [ "$code" -eq 0 ]; then
  say "업데이트를 마쳤다."
else
  say "업데이트가 실패했다(종료 $code). 위 출력을 확인한다."
fi
exit "$code"
