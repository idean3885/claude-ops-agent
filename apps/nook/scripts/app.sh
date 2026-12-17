#!/usr/bin/env bash
# 앱 번들의 서명 · 포장 · 받기 · 원본 대조 (ADR-0057, #1533). 함수만 있고 직접 실행하지 않는다. modules.sh 를 먼저 읽어 둔다.
# build.sh · package.sh(GitHub 와 로컬이 같이 쓴다) · install.sh 가 같은 함수를 쓴다. 로컬 시험이 릴리즈와 다른 길을 지나면 시험이 아니다.
# 여기 있는 명령은 모두 macOS 에 들어 있다. 개발 도구(git · swift · xcrun)를 부르지 않는다.

APP_ZIP="Nook.zip"
APP_SUM="$APP_ZIP.sha256"
# 릴리즈 자리. NOOK_RELEASES_URL 은 시험용 변수라 실제 설치에서는 바꿀 수 없다(modules.sh require_isolation).
RELEASES_URL="${NOOK_RELEASES_URL:-https://github.com/idean3885/claude-ops-agent/releases/download}"
# install.sh 의 종료 코드. update.sh 가 같은 값으로 사유를 나눈다.
APP_FETCH_FAILED=76
APP_MISMATCH=78

# 성공하면 조용히, 실패하면 전부 보인다. 컴파일러의 사용 중단 경고와 서명 확인 줄은 설치하는 사람에게 오류로 보인다.
quiet() {
  local code=0 output
  output="$("$@" 2>&1)" || code=$?
  [ "$code" -eq 0 ] || { printf '%s\n' "$output" >&2; echo "$SAY_NAME: 실패했다($code): $*" >&2; }
  return "$code"
}

sign_code() {  # sign_code <신원> <앱 또는 실행 파일> [codesign 인자...]
  local id="$1" code="$2" details; shift 2
  quiet codesign --force --options runtime --timestamp=none "$@" --sign "$id" "$code" || return 1
  quiet codesign --verify --deep --strict --verbose=2 "$code" || return 1
  details="$(codesign -d --verbose=4 "$code" 2>&1)"
  if ! printf '%s\n' "$details" | grep -E '^CodeDirectory .*flags=.*runtime' >/dev/null; then
    echo "$SAY_NAME: $code 서명에 runtime(하드닝 런타임) 플래그가 없다." >&2
    return 1
  fi
}

# 안쪽 코드부터 서명한다. 셸 서명이 모듈까지 봉인한다. 이미 서명된 앱이면 새 신원의 서명으로 바꾼다.
sign_app() {  # sign_app <신원> <Nook.app> <엔타이틀먼트 파일>
  local app="$2" list="$2/Contents/Resources/modules.json" id ids module
  ids="$(module_ids "$list")" || { echo "$SAY_NAME: 모듈 목록이 비어 있다: $list" >&2; return 1; }
  for id in $ids; do
    load_module "$list" "$id" || { echo "$SAY_NAME: 모듈 목록의 모양이 다르다: $id" >&2; return 1; }
    module="$app/Contents/Resources/Modules/$M_ID.nookmodule"
    if [ "$M_ID" = "$SECRETS_ID" ]; then
      sign_code "$1" "$module/Contents/Helpers/nook" --identifier io.github.idean3885.nook.cli || return 1
    fi
    sign_code "$1" "$module" --entitlements "$3" || return 1
  done
  sign_code "$1" "$app" --entitlements "$3"
}

pack_app() {  # pack_app <Nook.app> <폴더> → 폴더에 Nook.zip · Nook.zip.sha256
  ditto -c -k --norsrc --keepParent "$1" "$2/$APP_ZIP" && (cd "$2" && shasum -a 256 "$APP_ZIP" > "$APP_SUM")
}

# 사람의 curl 설정(~/.curlrc)은 쓰지 않는다(-q 는 첫 인자여야 한다). 1분 동안 거의 오지 않으면 멈춘다.
download() {  # download <주소> <파일>
  curl -q --fail --silent --show-error --location --proto-redir '=https' --connect-timeout 15 --speed-limit 1000 --speed-time 60 -o "$2" "$1"
}

fetch_app() {  # fetch_app <릴리즈 태그> <폴더>
  [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "$SAY_NAME: 릴리즈 번호의 모양이 다르다: $1" >&2; return 1; }
  download "$RELEASES_URL/$1/$APP_SUM" "$2/$APP_SUM" && download "$RELEASES_URL/$1/$APP_ZIP" "$2/$APP_ZIP"
}

# 체크섬이 맞을 때만 푼다. 그다음 안에 든 앱이 기다리던 앱(번들 ID · 버전 · 깨지지 않은 서명)인지 본다.
unpack_app() {  # unpack_app <Nook.zip 이 있는 폴더> <앱 버전> <풀 폴더>
  local want got app="$3/Nook.app"
  want="$(cat "$1/$APP_SUM" 2>/dev/null)"
  got="$(cd "$1" && shasum -a 256 "$APP_ZIP" 2>/dev/null)"
  if ! [[ "$want" =~ ^[0-9a-f]{64}\ \ Nook\.zip$ ]] || [ "$want" != "$got" ]; then
    echo "$SAY_NAME: 받은 앱이 릴리즈 원본과 다르다(체크섬)." >&2; return 1
  fi
  mkdir -p "$3" && rm -rf "${app:?}" && ditto -x -k "$1/$APP_ZIP" "$3" || return 1
  verify_shell "$app" >/dev/null || { echo "$SAY_NAME: 받은 앱의 서명이 깨졌거나 Nook 이 아니다." >&2; return 1; }
  got="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist" 2>/dev/null)"
  [ "$got" = "$2" ] || { echo "$SAY_NAME: 받은 앱의 버전(${got:--})이 설치할 버전($2)과 다르다." >&2; return 1; }
}
