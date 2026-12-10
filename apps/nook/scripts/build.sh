#!/usr/bin/env bash
# release 빌드 → .app 번들 조립 → 하드닝 런타임으로 서명 → 서명 검증.
# 번들 안에 에이전트용 명령줄 도구를 Contents/Helpers/nook 으로 넣고 앱과 같은 신원 · 하드닝 런타임으로 서명한다(#1468).
#   NOOK_SIGN_ID=<신원>  기본 "ops-agent local code signing". "-" 면 애드혹 서명.
#   NOOK_DIST=<디렉토리>  번들을 둘 자리. 기본 ~/Library/Caches/Nook/dist(플러그인 설치본 안에 남기지 않는다)
# 라이브러리 검증 예외 같은 엔타이틀먼트는 두지 않는다 (ADR-0051 「하드닝 런타임」).
set -euo pipefail

PKG="$(cd "$(dirname "$0")/.." && pwd)"
SIGN_ID="${NOOK_SIGN_ID:-ops-agent local code signing}"
DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"
APP="$DIST/Nook.app"
# 컴파일 캐시도 설치본 밖에 둔다. 업데이트의 출처 대조는 설치본 안의 .build 를 보지 않으므로, 그 안의 산출물을 빌드에 쓰지 않는다.
SCRATCH="${NOOK_SCRATCH:-$HOME/Library/Caches/Nook/build}"
ENTITLEMENTS="$PKG/support/Nook.entitlements"

cd "$PKG"
swift build -c release --scratch-path "$SCRATCH" --product Nook
# 명령줄 도구는 NookCLI 로 빌드한다. Nook 과 대소문자만 다른 nook 이 같은 빌드 폴더에 생기면 대소문자를 무시하는 파일 시스템에서 부딪힌다.
swift build -c release --scratch-path "$SCRATCH" --product NookCLI
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/Nook" "$APP/Contents/MacOS/Nook"
mkdir -p "$APP/Contents/Helpers"
cp "$BIN_DIR/NookCLI" "$APP/Contents/Helpers/nook"
# 버전은 VERSION 한 곳이 원천이다. 번들 정보의 __VERSION__ 자리를 빌드 때 채운다.
VERSION="$(tr -d '[:space:]' < "$PKG/VERSION")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "build.sh: VERSION 이 X.Y.Z 가 아니다: $VERSION" >&2; exit 1; }
sed "s/__VERSION__/$VERSION/g" "$PKG/support/Info.plist" > "$APP/Contents/Info.plist"

if /usr/libexec/PlistBuddy -c 'Print' "$ENTITLEMENTS" | grep -q '='; then
  echo "build.sh: 엔타이틀먼트 파일이 비어 있지 않다 ($ENTITLEMENTS). 예외 권한을 두지 않는다." >&2
  exit 1
fi

# 안쪽 코드(명령줄 도구)를 먼저 서명하고 번들을 서명한다. 번들 서명이 안쪽 서명을 봉인한다.
CLI="$APP/Contents/Helpers/nook"
codesign --force --options runtime --timestamp=none \
  --identifier io.github.idean3885.nook.cli --sign "$SIGN_ID" "$CLI"
codesign --force --options runtime --timestamp=none \
  --entitlements "$ENTITLEMENTS" --sign "$SIGN_ID" "$APP"

codesign --verify --strict --verbose=2 "$APP"
codesign --verify --strict --verbose=2 "$CLI"
for CODE in "$APP" "$CLI"; do
  DETAILS="$(codesign -d --verbose=4 "$CODE" 2>&1)"
  if ! printf '%s\n' "$DETAILS" | grep -Eq '^CodeDirectory .*flags=.*runtime'; then
    echo "build.sh: $CODE 서명에 runtime(하드닝 런타임) 플래그가 없다." >&2
    printf '%s\n' "$DETAILS" | grep '^CodeDirectory' >&2 || true
    exit 1
  fi
done

echo "build.sh: $APP (sign=$SIGN_ID, runtime=on)"
