#!/usr/bin/env bash
# release 빌드 → .app 번들 조립 → 하드닝 런타임으로 서명 → 서명 검증.
#   MENUBAR_APP_SIGN_ID=<신원>  기본 "ops-agent local code signing". "-" 면 애드혹 서명.
#   MENUBAR_APP_DIST=<디렉토리>  번들을 둘 자리. 기본 ~/Library/Caches/MenubarPasswords/dist(플러그인 설치본 안에 남기지 않는다)
# 라이브러리 검증 예외 같은 엔타이틀먼트는 두지 않는다 (ADR-0051 「하드닝 런타임」).
set -euo pipefail

PKG="$(cd "$(dirname "$0")/.." && pwd)"
SIGN_ID="${MENUBAR_APP_SIGN_ID:-ops-agent local code signing}"
DIST="${MENUBAR_APP_DIST:-$HOME/Library/Caches/MenubarPasswords/dist}"
APP="$DIST/MenubarPasswords.app"
# 컴파일 캐시도 설치본 밖에 둔다. 업데이트의 출처 대조는 설치본 안의 .build 를 보지 않으므로, 그 안의 산출물을 빌드에 쓰지 않는다.
SCRATCH="${MENUBAR_APP_SCRATCH:-$HOME/Library/Caches/MenubarPasswords/build}"
ENTITLEMENTS="$PKG/support/MenubarPasswords.entitlements"

cd "$PKG"
swift build -c release --scratch-path "$SCRATCH" --product MenubarPasswords
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/MenubarPasswords" "$APP/Contents/MacOS/MenubarPasswords"
# 버전은 VERSION 한 곳이 원천이다. 번들 정보의 __VERSION__ 자리를 빌드 때 채운다.
VERSION="$(tr -d '[:space:]' < "$PKG/VERSION")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "build.sh: VERSION 이 X.Y.Z 가 아니다: $VERSION" >&2; exit 1; }
sed "s/__VERSION__/$VERSION/g" "$PKG/support/Info.plist" > "$APP/Contents/Info.plist"

if /usr/libexec/PlistBuddy -c 'Print' "$ENTITLEMENTS" | grep -q '='; then
  echo "build.sh: 엔타이틀먼트 파일이 비어 있지 않다 ($ENTITLEMENTS). 예외 권한을 두지 않는다." >&2
  exit 1
fi

codesign --force --options runtime --timestamp=none \
  --entitlements "$ENTITLEMENTS" --sign "$SIGN_ID" "$APP"

codesign --verify --strict --verbose=2 "$APP"
DETAILS="$(codesign -d --verbose=4 "$APP" 2>&1)"
if ! printf '%s\n' "$DETAILS" | grep -Eq '^CodeDirectory .*flags=.*runtime'; then
  echo "build.sh: 서명에 runtime(하드닝 런타임) 플래그가 없다." >&2
  printf '%s\n' "$DETAILS" | grep '^CodeDirectory' >&2 || true
  exit 1
fi

echo "build.sh: $APP (sign=$SIGN_ID, runtime=on)"
