#!/usr/bin/env bash
# 릴리즈에 올릴 앱을 만든다: Nook.zip(애플 실리콘 · 인텔 겸용, 애드혹 서명)과 체크섬 (ADR-0057, #1533).
# GitHub 워크플로와 로컬 시험이 이 명령을 같이 쓴다. Xcode 가 필요하다(겸용 빌드).
#   bash package.sh <폴더>
#   로컬 시험: bash package.sh <폴더> && bash install.sh --from <폴더>
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=modules.sh
. "$HERE/modules.sh"
SAY_NAME="package.sh"
# shellcheck source=app.sh
. "$HERE/app.sh"
[ $# -eq 1 ] || { echo "package.sh: 만든 파일을 둘 폴더 하나를 받는다." >&2; exit 64; }
xcodebuild -version >/dev/null 2>&1 || { echo "package.sh: Xcode 가 필요하다(명령줄 도구만으로는 겸용 빌드를 할 수 없다)." >&2; exit 69; }
mkdir -p "$1"; OUT="$(cd "$1" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

NOOK_SIGN_ID=- NOOK_UNIVERSAL=1 NOOK_DIST="$WORK" bash "$HERE/build.sh"
for code in "$WORK/Nook.app/Contents/MacOS/NookShell" "$WORK/Nook.app/Contents/Resources/Modules"/*.nookmodule/Contents/MacOS/* "$WORK/Nook.app/Contents/Resources/Modules/secrets.nookmodule/Contents/Helpers/nook"; do
  lipo "$code" -verify_arch arm64 x86_64 || { echo "package.sh: 겸용 실행 파일이 아니다: $code" >&2; exit 1; }
done
pack_app "$WORK/Nook.app" "$OUT"
# 올리기 전에 설치가 하는 대조를 그대로 해 본다.
unpack_app "$OUT" "$(tr -d '[:space:]' < "$HERE/../VERSION")" "$WORK/check"
echo "package.sh: $OUT/$APP_ZIP · $OUT/$APP_SUM"
