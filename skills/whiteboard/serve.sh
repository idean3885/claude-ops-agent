#!/usr/bin/env bash
# 판 자리 하나로 로컬 화이트보드를 127.0.0.1 에 띄운다.
# 사용법: serve.sh <판 자리 이름> [포트]
#   판 자리는 ~/.claude/ops-agent/whiteboard/homes.json 의 {"<이름>": "<경로>"} 이고, 그림은 <경로>/boards/ 에 쌓인다.
# 판 라이브러리는 플러그인 버전과 무관하게 ~/.claude/ops-agent/whiteboard/deps 에 고정 버전으로 한 번 설치한다.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DATA="${WHITEBOARD_HOME_DIR:-$HOME/.claude/ops-agent/whiteboard}"
HOMES="$DATA/homes.json"
NAME="${1:?판 자리 이름이 필요하다 (homes.json 의 키)}"
PORT="${2:-8765}"

[ -f "$HOMES" ] || { echo "판 자리 설정 없음: $HOMES" >&2; exit 2; }
ROOT="$(python3 -c 'import json,os,sys; print(os.path.expanduser(json.load(open(sys.argv[1]))[sys.argv[2]]))' "$HOMES" "$NAME" 2>/dev/null)" \
  || { echo "판 자리 '$NAME' 이 $HOMES 에 없다" >&2; exit 2; }

DEPS="$DATA/deps"
[ -d "$DEPS/node_modules/@excalidraw/excalidraw" ] || {
  mkdir -p "$DEPS"
  npm install --prefix "$DEPS" --no-audit --no-fund --loglevel=error \
    @excalidraw/excalidraw@0.17.6 react@18.2.0 react-dom@18.2.0
}
exec python3 "$HERE/server.py" --boards "$ROOT/boards" --deps "$DEPS" --port "$PORT"
