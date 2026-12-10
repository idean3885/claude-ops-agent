#!/usr/bin/env bash
# 앱 버전 올리기: VERSION 과 CHANGELOG.md 만 고친다. 커밋 · 푸시는 레포의 개발 흐름(이슈 · PR)이 한다.
# 롤포워드: 되돌릴 때도 이전 코드를 더 높은 번호로 다시 낸다. 번호를 내리지 않는다.
#   bump.sh <patch|minor|major> "바뀐 점 한 줄 (사용자가 보는 문장)"
set -euo pipefail
cd "$(dirname "$0")/.."
KIND="${1:?patch|minor|major}"; NOTE="${2:?바뀐 점 한 줄}"
IFS=. read -r MA MI PA < VERSION
case "$KIND" in
  major) MA=$((MA + 1)); MI=0; PA=0 ;;
  minor) MI=$((MI + 1)); PA=0 ;;
  patch) PA=$((PA + 1)) ;;
  *) echo "bump.sh: patch|minor|major" >&2; exit 1 ;;
esac
V="$MA.$MI.$PA"
echo "$V" > VERSION
{ head -n 2 CHANGELOG.md; echo "## $V ($(date +%F))"; echo; echo "- $NOTE"; echo; tail -n +3 CHANGELOG.md; } > CHANGELOG.new
mv CHANGELOG.new CHANGELOG.md
echo "$V"
