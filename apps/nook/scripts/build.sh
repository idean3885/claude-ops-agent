#!/usr/bin/env bash
# release 빌드 → 모듈 앱 조립 · 서명 → Nook.app 안에 넣고 셸 서명 → 서명 검증 (docs/design/nook.md, #1488).
# 모듈은 Sources/NookModules/Module.swift 의 목록을 돌며 만든다. 모듈이 늘어도 이 스크립트는 그대로다(번들 정보는 support/<실행 파일 이름>-Info.plist).
# Secrets 번들 안에 에이전트용 명령줄 도구를 Contents/Helpers/nook 으로 넣고 같은 신원 · 하드닝 런타임으로 서명한다(#1468).
#   NOOK_SIGN_ID=<신원>  기본 "ops-agent local code signing". "-" 면 애드혹 서명.
#   NOOK_DIST=<디렉토리>  Nook.app 을 둘 자리. 기본 ~/Library/Caches/Nook/dist(플러그인 설치본 안에 남기지 않는다)
# 라이브러리 검증 예외 같은 엔타이틀먼트는 두지 않는다 (ADR-0051 「하드닝 런타임」).
set -euo pipefail

PKG="$(cd "$(dirname "$0")/.." && pwd)"
# 모듈 목록을 읽는 함수를 함께 쓴다.
# shellcheck source=modules.sh
. "$PKG/scripts/modules.sh"
SIGN_ID="${NOOK_SIGN_ID:-ops-agent local code signing}"
DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"
APP="$DIST/Nook.app"
# 컴파일 캐시도 설치본 밖에 둔다. 업데이트의 출처 대조는 설치본 안의 .build 를 보지 않으므로, 그 안의 산출물을 빌드에 쓰지 않는다.
SCRATCH="${NOOK_SCRATCH:-$HOME/Library/Caches/Nook/build}"
ENTITLEMENTS="$PKG/support/Nook.entitlements"

# 버전은 VERSION 한 곳이 원천이다. 번들 정보의 __VERSION__ 자리를 빌드 때 채운다.
VERSION="$(tr -d '[:space:]' < "$PKG/VERSION")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "build.sh: VERSION 이 X.Y.Z 가 아니다: $VERSION" >&2; exit 1; }
if /usr/libexec/PlistBuddy -c 'Print' "$ENTITLEMENTS" | grep -q '='; then
  echo "build.sh: 엔타이틀먼트 파일이 비어 있지 않다 ($ENTITLEMENTS). 예외 권한을 두지 않는다." >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT
# 성공하면 조용히, 실패하면 전부 보인다. 컴파일러의 사용 중단 경고와 서명 확인 줄은 설치하는 사람에게 오류로 보인다.
quiet() {
  local code=0
  "$@" > "$WORK/step.log" 2>&1 || code=$?
  [ "$code" -eq 0 ] || { cat "$WORK/step.log" >&2; echo "build.sh: 실패했다($code): $*" >&2; }
  return "$code"
}
build() { echo "build.sh: 빌드하는 중: $1"; quiet swift build -c release --scratch-path "$SCRATCH" --product "$1"; }

# 1. 빌드. 모듈 목록을 먼저 만들고 그 목록의 실행 파일을 빌드한다.
cd "$PKG"
build NookAssets
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
LIST="$WORK/modules.json"
"$BIN_DIR/NookAssets" modules "$LIST"
IDS="$(module_ids "$LIST")" || { echo "build.sh: 모듈 목록이 비어 있다." >&2; exit 1; }
build NookShell
# 명령줄 도구는 NookCLI 로 빌드하고 번들에 넣을 때 nook 으로 이름을 바꾼다.
build NookCLI
for ID in $IDS; do
  load_module "$LIST" "$ID" || { echo "build.sh: 모듈 목록의 모양이 다르다: $ID" >&2; exit 1; }
  build "$M_EXECUTABLE"
done

# 2. 조립 · 서명 부품
assemble() {  # assemble <앱> <실행 파일 이름> <번들 ID> <아이콘 이름>
  local info="$PKG/support/$2-Info.plist" key
  rm -rf "${1:?}"
  mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
  cp "$BIN_DIR/$2" "$1/Contents/MacOS/$2"
  sed "s/__VERSION__/$VERSION/g" "$info" > "$1/Contents/Info.plist"
  # 번들 정보가 모듈 목록과 다르면 설치할 때 서명 확인에서 거부된다. 여기서 먼저 멈춘다.
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" = "$3" ] \
    && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist")" = "$2" ] \
    || { echo "build.sh: $info 의 번들 ID · 실행 파일이 $3 · $2 와 다르다." >&2; exit 1; }
  # 앱 아이콘은 소스의 좌표로 그린다(NookMark.swift). 이미지 파일을 레포에 두지 않는다.
  "$BIN_DIR/NookAssets" icon "$4" "$WORK/$4.iconset"
  iconutil -c icns "$WORK/$4.iconset" -o "$1/Contents/Resources/AppIcon.icns"
}
sign() {  # sign <앱 또는 실행 파일> [codesign 인자...]
  local code="$1" details; shift
  quiet codesign --force --options runtime --timestamp=none "$@" --sign "$SIGN_ID" "$code"
  quiet codesign --verify --deep --strict --verbose=2 "$code"
  details="$(codesign -d --verbose=4 "$code" 2>&1)"
  if ! printf '%s\n' "$details" | grep -E '^CodeDirectory .*flags=.*runtime' >/dev/null; then
    echo "build.sh: $code 서명에 runtime(하드닝 런타임) 플래그가 없다." >&2
    exit 1
  fi
}

report_stage signing
# 3. 모듈. 안쪽 코드부터 서명하고, 서명을 마친 앱을 셸의 Resources 에 넣는다. 셸 서명이 그것까지 봉인한다.
#    셸 안에서는 .app 이 아닌 이름으로 둔다. .app 이면 LaunchServices 가 설치하지 않은 모듈을 앱으로 등록한다.
#    설치 자리는 Nook 번들 밖이다(modules.sh). 안에 둔 채 띄우면 화면 녹화 권한이 「Nook」으로 올라간다(실측 2026-12-16, macOS 26.5.1).
assemble "$APP" NookShell "$SHELL_BUNDLE_ID" nook
mkdir -p "$APP/Contents/Resources/Modules"
for ID in $IDS; do
  load_module "$LIST" "$ID"
  MODULE_APP="$WORK/$M_APP_NAME"
  assemble "$MODULE_APP" "$M_EXECUTABLE" "$M_BUNDLE_ID" "$M_ID"
  if [ "$M_ID" = "$SECRETS_ID" ]; then
    mkdir -p "$MODULE_APP/Contents/Helpers"
    cp "$BIN_DIR/NookCLI" "$MODULE_APP/Contents/Helpers/nook"
    sign "$MODULE_APP/Contents/Helpers/nook" --identifier io.github.idean3885.nook.cli
  fi
  sign "$MODULE_APP" --entitlements "$ENTITLEMENTS"
  ditto "$MODULE_APP" "$APP/Contents/Resources/Modules/$M_ID.nookmodule"
done

# 4. 셸. 모듈 목록과 설치 스크립트도 서명 안에 넣는다.
cp "$LIST" "$APP/Contents/Resources/modules.json"
cp "$PKG/scripts/modules.sh" "$APP/Contents/Resources/modules.sh"
sign "$APP" --entitlements "$ENTITLEMENTS"
# 모듈 구조 이전의 빌드가 남긴 번들.
rm -rf "${DIST:?}/Nook Capture.app"

echo "build.sh: $APP · 모듈 $(echo $IDS) (sign=$SIGN_ID, runtime=on)"
