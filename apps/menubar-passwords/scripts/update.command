#!/usr/bin/env bash
# 상단 바 앱의 업데이트 버튼이 터미널 창으로 여는 명령. 앱이 출처를 릴리스와 대조한 뒤에만 연다.
# 터미널은 launchd 가 띄우므로 앱의 자식이 아니고 앱의 손쉬운 사용 권한을 물려받지 않는다. 진행은 이 창에 보인다.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/install.sh"
code=$?
echo
if [ "$code" -eq 0 ]; then
  echo "update.command: 업데이트를 마쳤다. 창을 닫아도 된다."
else
  echo "update.command: 업데이트가 실패했다(종료 $code). 위 안내를 확인한다. 창을 닫아도 된다."
fi
exit "$code"
