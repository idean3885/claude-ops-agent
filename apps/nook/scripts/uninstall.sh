#!/usr/bin/env bash
# Nook 을 잔재 없이 삭제한다 (docs/removal-policy.md, #1488, #1565). 여러 번 실행해도 되고, Nook 이 열리지 않거나 이미 없어도 된다.
#   bash uninstall.sh   한 번 확인받고 안의 앱 → Nook 순서로 삭제한다.
# 앱의 데이터는 그 앱이 지우고(--remove-data), 여기서는 순서와 Nook 자신의 것만 맡는다. 앱 하나라도 실패하면 Nook 을 남기고 멈춘다.
# Nook 의 「Nook 삭제」도 이 파일을 쓴다. modules.sh 의 작업이 함수만 읽어 간다. 빌드가 modules.sh 옆에 넣는다.
if [ "$(type -t load_module)" != function ]; then
  : "${HOME:?HOME 이 비어 있다}"
  # shellcheck source=modules.sh
  . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/modules.sh"
  SAY_NAME="uninstall.sh"
fi

# 이전 버전의 Nook 은 지금 Secrets 가 쓰는 번들 ID 였다.
PREVIOUS_BUNDLE_ID="io.github.idean3885.nook"
OLD_HOME_APP="$HOME/Applications/Nook.app"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
SIGNING_KEYS="$SUPPORT/signing-key-acl-v2"
# Nook 과 그 작업이 쓰는 파일. usage.log · source-path 는 이전 버전이 남긴 것이다.
WORK_FILES=(source-path update-stage update.sh update.sh.new update-request .update-request.processing update-status.json update-notified
  module-request .module-request.processing module-status.json migrate-secrets hotkeys.json usage.log)
# 지우지 못해 사람이 할 일. 한 줄에 하나.
LEFT=""
left() { LEFT="$LEFT- $1"$'\n'; say "남았다: $1"; }

# --- 안의 앱

# 모듈 목록이 없어도(Nook 이 없거나 깨짐) 설치된 앱의 번들 정보로 지운다.
set_module() {  # set_module <id> <번들 ID> <실행 파일 이름> <앱 이름>
  M_ID="$1"; M_BUNDLE_ID="$2"; M_EXECUTABLE="$3"; M_APP_NAME="$4"
  M_APP="$SUPPORT/$4"; M_AGENT_PLIST="$AGENTS/$2.plist"; M_SOURCE="$SHELL_APP/Contents/Resources/Modules/$1.nookmodule"
  M_BY_AGENT=false; M_ON_DEMAND=false
  if [ "$1" = "$SECRETS_ID" ]; then M_BY_AGENT=true; fi
}
# 설치된 앱마다 M_* 를 채워 명령을 부른다. Secrets 는 마지막이고, 앱이 없어도 부른다:
# 자동 실행 등록 · 명령줄 링크 · 금고만 남았을 수 있고, 이전 버전의 Nook 이 같은 이름을 썼다.
each_app() {  # each_app <명령>
  local app bundle_id executable
  for app in "$SUPPORT"/*.app; do
    bundle_id="$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)"
    executable="$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist" 2>/dev/null)"
    case "$bundle_id" in "$PREVIOUS_BUNDLE_ID".*) ;; *) continue ;; esac
    load_module "$MODULES_JSON" "${bundle_id##*.}" || set_module "${bundle_id##*.}" "$bundle_id" "$executable" "$(basename "$app")"
    "$1" || return 1
  done
  load_module "$MODULES_JSON" "$SECRETS_ID" || set_module "$SECRETS_ID" "$PREVIOUS_BUNDLE_ID" NookSecrets "Nook Secrets.app"
  "$1"
}
# 스스로 지우지 못하는 앱이 하나라도 있으면 아무것도 지우기 전에 안다.
uninstall_apps() { each_app can_remove && each_app remove_loaded; }

# --- Nook 자신

# 이름이 같은 다른 앱을 지우지 않게 번들 ID 로 확인한다. 번들 정보가 없으면 설치하다 멈춘 것이다.
is_nook() {
  case "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" in
    "$SHELL_BUNDLE_ID"|"$PREVIOUS_BUNDLE_ID"|"") return 0 ;;
    *) return 1 ;;
  esac
}
has_certificate() { "$SECURITY" find-certificate -c "$1" "$LOGIN_KEYCHAIN" >/dev/null 2>&1 </dev/null; }
# 설치할 때 Nook 이 만든 서명 인증서와 그 신뢰 설정. 표식 파일에 적힌 이름만 지운다.
delete_signing_keys() {
  local name try
  [ -f "$SIGNING_KEYS" ] || return 0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    for try in 1 2 3; do
      has_certificate "$name" || break
      "$SECURITY" delete-identity -t -c "$name" "$LOGIN_KEYCHAIN" >/dev/null 2>&1 </dev/null \
        || "$SECURITY" delete-certificate -t -c "$name" "$LOGIN_KEYCHAIN" >/dev/null 2>&1 </dev/null || break
    done
    if has_certificate "$name"; then
      # 인증서가 남았으면 표식도 둔다. 표식 없이 남은 인증서는 다음 설치가 이전 방식의 키로 보고 멈춘다.
      left "서명 인증서: 키체인 접근에서 「$name」 인증서와 개인키를 지우세요."
      return 0
    fi
  done < "$SIGNING_KEYS"
  rm -f "$SIGNING_KEYS"
}
remove_nook() {
  local app id name
  # 이전 버전의 Nook 은 실행 파일 이름이 다르다.
  if ! quit_app "$SHELL_BUNDLE_ID" NookShell || ! quit_app "$PREVIOUS_BUNDLE_ID" Nook \
    || ! unregister "$SHELL_BUNDLE_ID" || ! unregister "$PREVIOUS_BUNDLE_ID.update"; then
    REASON=quit-failed; say "Nook 을 끝내지 못했다."; return 1
  fi
  for app in "$SHELL_APP" "$OLD_HOME_APP"; do
    [ -e "$app" ] || continue
    if ! is_nook "$app"; then say "Nook 이 아니어서 두었다: $app"; continue; fi
    # 이전 버전의 Nook 은 이 앱이 권한을 받았다. 지우기 전에 회수한다.
    id="$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)"
    if [ -n "$id" ]; then revoke_permissions "$id"; fi
    if rm -rf "${app:?}"; then say "지웠다: $app"; else left "앱: 휴지통에 버리세요: $app"; fi
  done
  for name in shell update modules; do rm -f "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.$name.plist" "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.$name.plist.new"; done
  rm -f "${AGENTS:?}/$PREVIOUS_BUNDLE_ID.plist.new"
  forget_app "$SHELL_BUNDLE_ID"
  delete_signing_keys
  for name in "${WORK_FILES[@]}"; do rm -f "${SUPPORT:?}/$name"; done
  rm -rf "${SUPPORT:?}/update.lock" "${HOME:?}/Library/Logs/Nook" "${HOME:?}/Library/Caches/Nook"
  # 금고를 지울 수 있는 것은 Secrets 뿐이다. 그 앱이 어디에도 없으면 남는다.
  if [ -e "$SUPPORT/vault.nook" ]; then left "금고: Secrets 앱이 없어 지우지 못했습니다. 필요 없으면 이 폴더를 지우세요: $SUPPORT"; fi
}
# 삭제를 마친다. 설치 · 삭제 작업의 등록은 맨 끝에 내린다. 그 작업 안에서 돌고 있으면 내리는 순간 이 스크립트도 끝난다.
finish_uninstall() {
  release_lock
  rmdir "$SUPPORT" 2>/dev/null || true
  if [ -n "$LEFT" ]; then say "Nook 을 삭제했다. 직접 지울 것:"$'\n'"$LEFT"; else say "Nook 을 삭제했다."; fi
  # 화면에서 삭제했으면 알려 줄 Nook 이 이미 없다.
  if [ -n "$LEFT" ] && [ "${ACTION:-}" = uninstall ]; then
    tell "Nook 을 삭제했습니다. 직접 지울 것이 남았습니다."$'\n\n'"$LEFT"
  fi
  unregister "$PREVIOUS_BUNDLE_ID.modules" || say "작업 등록을 내리지 못했다. 다시 로그인하면 사라진다."
}

uninstall_main() {
  set -uo pipefail
  umask 077
  if [ $# -ne 0 ]; then echo "uninstall.sh: 옵션 없이 실행한다." >&2; exit 64; fi
  require_isolation || exit 64
  if ! confirm "Nook 을 삭제하시겠습니까?" "안의 앱과 저장한 암호 · 설정도 함께 삭제합니다. 되살릴 수 없습니다."; then
    say "취소했다. 아무것도 지우지 않았다."
    exit 1
  fi
  trap on_exit EXIT
  trap 'exit 143' TERM INT HUP
  hold_lock || exit 1
  if ! uninstall_apps; then say "$M_APP_NAME 을 삭제하지 못해 멈춘다($REASON). Nook 은 그대로다." >&2; exit 1; fi
  remove_nook || exit 1
  finish_uninstall
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then uninstall_main "$@"; exit; fi
