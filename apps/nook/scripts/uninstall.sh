#!/usr/bin/env bash
# Nook 을 지운다 (#1488). 여러 번 실행해도 되고, 설치가 반쯤 된 상태에서도 된다.
#   bash uninstall.sh                  셸 · 모든 모듈 · LaunchAgent · 명령줄 링크 · macOS 권한 · 작업 파일 · 로그 · 빌드 캐시를 지운다.
#                                      금고와 그 설정 · 백업 폴더 · 서명 인증서는 남기고 어디에 있는지 알린다. 다시 설치하면 이어서 쓴다.
#   bash uninstall.sh --delete-vault   금고와 그 설정까지 지운다. 사람이 터미널에서 확인 문구를 직접 넣어야 한다. 백업 폴더는 이때도 남긴다.
# 앱 종료 · 등록 내리기 · 모듈 제거는 modules.sh 의 함수를 쓴다. 지울 자리는 아래의 고정 목록뿐이다.
set -euo pipefail

: "${HOME:?HOME 이 비어 있다}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=modules.sh
. "$HERE/modules.sh"
SAY_NAME="uninstall.sh"

DELETE_VAULT=0
case "${1:-}:$#" in
  :0) ;;
  --delete-vault:1) DELETE_VAULT=1 ;;
  *) echo "uninstall.sh: 쓸 수 있는 옵션은 --delete-vault 하나다." >&2; exit 64 ;;
esac
require_isolation || exit 64

# 이름이 같은 다른 앱을 지우지 않게 번들 ID 로 확인한다. 번들 정보가 없으면 설치하다 멈춘 것이다.
PREVIOUS_BUNDLE_ID="io.github.idean3885.nook"
is_nook() {
  case "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null || true)" in
    "$SHELL_BUNDLE_ID"|"$PREVIOUS_BUNDLE_ID"|"") return 0 ;;
    *) return 1 ;;
  esac
}
OLD_HOME_APP="$HOME/Applications/Nook.app"
VAULT_FILES=(vault.nook settings.json password-rules.json remaining-originals.json)
# 앱 · 작업이 쓰는 파일. usage.log 는 이전 버전이 남긴 것이다.
WORK_FILES=(source-path update-stage update.sh update.sh.new update-request .update-request.processing update-status.json update-notified
  module-request .module-request.processing module-status.json migrate-secrets usage.log)
BACKUP_FOLDER="$(plutil -extract backupFolderPath raw -o - "$SUPPORT/settings.json" 2>/dev/null || true)"
[ -n "$BACKUP_FOLDER" ] || BACKUP_FOLDER="$HOME/Documents/Nook 백업"

# 1. 금고까지 지우는 것은 사람만 한다. 아무것도 지우기 전에 묻는다.
if [ "$DELETE_VAULT" = 1 ]; then
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "uninstall.sh: --delete-vault 는 사람이 터미널에서 직접 실행할 때만 된다. 아무것도 지우지 않았다." >&2
    exit 77
  fi
  echo "금고와 설정을 지운다: $SUPPORT"
  echo "지운 금고는 백업 사본과 복구 코드가 둘 다 있어야 되살린다. 백업 폴더($BACKUP_FOLDER)는 지우지 않는다."
  printf '지우려면 delete vault 를 그대로 입력한다: '
  ANSWER=""; read -r ANSWER || true
  if [ "$ANSWER" != "delete vault" ]; then echo "uninstall.sh: 확인 문구가 다르다. 아무것도 지우지 않았다."; exit 1; fi
fi

# 2. 작업 등록을 먼저 내린다. 지우는 동안 업데이트 · 모듈 설치가 새로 시작하지 않는다.
FAILED=""
for NAME in update modules; do unregister "$PREVIOUS_BUNDLE_ID.$NAME" || FAILED="$FAILED $NAME"; done
trap on_exit EXIT
trap 'exit 143' TERM INT HUP
hold_lock

# 3. 셸. 이전 버전의 Nook 은 실행 파일 이름이 다르다.
quit_app "$SHELL_BUNDLE_ID" NookShell || FAILED="$FAILED NookShell"
unregister "$SHELL_BUNDLE_ID" || FAILED="$FAILED $SHELL_BUNDLE_ID"
quit_app "$PREVIOUS_BUNDLE_ID" Nook || FAILED="$FAILED Nook"

# 4. 모듈. 셸이 없거나 깨졌어도 지울 수 있게 모듈 목록이 아니라 설치된 앱의 번들 정보를 본다.
#    Secrets 는 앱이 없어도 부른다. LaunchAgent · 명령줄 링크만 남았을 수 있고, 이전 버전의 Nook 이 같은 이름을 썼다.
set_module() {  # set_module <id> <번들 ID> <실행 파일 이름> <앱 이름>
  M_ID="$1"; M_BUNDLE_ID="$2"; M_EXECUTABLE="$3"; M_APP_NAME="$4"
  M_APP="$SUPPORT/$4"; M_AGENT_PLIST="$AGENTS/$2.plist"; M_BY_AGENT=true
}
set_module "$SECRETS_ID" "$PREVIOUS_BUNDLE_ID" NookSecrets "Nook Secrets.app"
remove_loaded || FAILED="$FAILED Secrets"
for APP_AT in "$SUPPORT"/*.app; do
  BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw -o - "$APP_AT/Contents/Info.plist" 2>/dev/null || true)"
  EXECUTABLE="$(plutil -extract CFBundleExecutable raw -o - "$APP_AT/Contents/Info.plist" 2>/dev/null || true)"
  case "$BUNDLE_ID" in "$PREVIOUS_BUNDLE_ID".*) ;; *) continue ;; esac
  set_module "${BUNDLE_ID##*.}" "$BUNDLE_ID" "$EXECUTABLE" "$(basename "$APP_AT")"
  remove_loaded || FAILED="$FAILED $M_ID"
done
release_lock

if [ -n "$FAILED" ]; then
  echo "uninstall.sh: 끝내지 못한 것이 있어 멈춘다:$FAILED. 앱을 종료하고 다시 실행한다." >&2
  exit 1
fi

# 5. 남은 파일
for APP_AT in "$SHELL_APP" "$OLD_HOME_APP"; do
  [ -e "$APP_AT" ] || continue
  # 이전 버전의 Nook 은 이 앱이 권한을 받았다. 지우기 전에 회수한다.
  if is_nook "$APP_AT"; then
    APP_ID="$(plutil -extract CFBundleIdentifier raw -o - "$APP_AT/Contents/Info.plist" 2>/dev/null || true)"
    if [ -n "$APP_ID" ]; then revoke_permissions "$APP_ID"; fi
    rm -rf "${APP_AT:?}"; say "지웠다: $APP_AT"
  else say "Nook 이 아니어서 두었다: $APP_AT"
  fi
done
for NAME in shell modules update; do rm -f "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.$NAME.plist" "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.$NAME.plist.new"; done
rm -f "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.plist.new"
for NAME in "${WORK_FILES[@]}"; do rm -f "${SUPPORT:?}/$NAME"; done
rm -rf "${SUPPORT:?}/update.lock" "${HOME:?}/Library/Logs/Nook" "${HOME:?}/Library/Caches/Nook"
# 창 위치 · 마지막 탭 · 캡처 도구 설정. 비밀 값은 없다.
for BUNDLE_ID in "$PREVIOUS_BUNDLE_ID" "$SHELL_BUNDLE_ID" "$PREVIOUS_BUNDLE_ID.capture" "$PREVIOUS_BUNDLE_ID.monitor"; do
  "$DEFAULTS" delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "${HOME:?}/Library/Preferences/$BUNDLE_ID.plist"
done
# 실행 중에 앱이 강제로 끝났으면 꺼내 둔 파일 키가 남을 수 있다.
if [ -n "${TMPDIR:-}" ]; then rm -rf "${TMPDIR:?}/nook-run"; fi
if [ "$DELETE_VAULT" = 1 ]; then
  for NAME in "${VAULT_FILES[@]}"; do rm -f "${SUPPORT:?}/$NAME"; done
  # 금고를 쓰다 멈춘 임시 파일.
  rm -f "${SUPPORT:?}"/.vault.nook.*.tmp
fi
rmdir "$SUPPORT" 2>/dev/null || true

# 6. 남긴 것
echo "uninstall.sh: Nook 을 지웠다. 남긴 것:"
KEPT=""; for NAME in "${VAULT_FILES[@]}"; do if [ -e "$SUPPORT/$NAME" ]; then KEPT="$KEPT $NAME"; fi; done
if [ -n "$KEPT" ]; then echo "  - 금고와 설정: $SUPPORT ($(echo $KEPT)). 다시 설치하면 이어서 쓴다. 지우려면 터미널에서 bash $HERE/uninstall.sh --delete-vault"; fi
if [ -d "$BACKUP_FOLDER" ]; then echo "  - 백업 폴더: $BACKUP_FOLDER. 복구 코드로 다시 열린다. 필요 없으면 직접 지운다."; fi
echo "  - 서명 인증서: 키체인 접근에서 「ops-agent local code signing」 인증서와 개인키를 지운다. 다시 설치할 생각이면 둔다."
