"""로컬 화이트보드 서버. 127.0.0.1 에만 열고, 그림은 판 자리의 boards/ 에만 쓴다.

사용법: python3 server.py --boards <판 폴더> --deps <라이브러리 폴더> [--port 8765]

GET  /  · /index.html            판 화면 (이 스킬 폴더)
GET  /node_modules/*             판 라이브러리 (--deps 아래 node_modules)
GET  /api/load?name=<주제>        <판 폴더>/<주제>/draft.excalidraw (없으면 404)
POST /api/save?name=<주제>&kind=draft|final|png  본문을 그대로 저장
     draft → draft.excalidraw, final → final.excalidraw, png → final.png
그 밖은 404 (화이트리스트).
"""
import argparse
import http.server
import pathlib
import re
from urllib.parse import parse_qs, unquote, urlparse

APP = pathlib.Path(__file__).resolve().parent
NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
FILES = {"draft": "draft.excalidraw", "final": "final.excalidraw", "png": "final.png"}
MAX_BYTES = 20 * 1024 * 1024


def make_handler(boards: pathlib.Path, deps: pathlib.Path):
    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=str(APP), **kwargs)

        def log_message(self, *args):
            pass

        def translate_path(self, path):
            real = unquote(urlparse(path).path)
            if real.startswith("/node_modules/"):
                return str(deps / real.lstrip("/"))
            return super().translate_path(path)

        def _target(self, kind):
            q = parse_qs(urlparse(self.path).query)
            name = (q.get("name") or [""])[0]
            if not NAME.fullmatch(name) or kind not in FILES:
                return None
            return boards / name / FILES[kind]

        def _reply(self, code, body=b"", ctype="text/plain; charset=utf-8"):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            path = urlparse(self.path).path
            if path == "/api/load":
                target = self._target("draft")
                if target is None:
                    return self._reply(400, b"bad name")
                if not target.exists():
                    return self._reply(404, b"none")
                return self._reply(200, target.read_bytes(), "application/json")
            real = unquote(path)
            if real not in ("/", "/index.html") and not real.startswith("/node_modules/"):
                return self._reply(404, b"not served")
            if ".." in real.split("/"):
                return self._reply(404, b"not served")
            return super().do_GET()

        def do_POST(self):
            if urlparse(self.path).path != "/api/save":
                return self._reply(404, b"no route")
            q = parse_qs(urlparse(self.path).query)
            target = self._target((q.get("kind") or [""])[0])
            length = int(self.headers.get("Content-Length") or 0)
            if target is None or not 0 < length <= MAX_BYTES:
                return self._reply(400, b"bad request")
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(self.rfile.read(length))
            return self._reply(200, b"saved")

    return Handler


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--boards", required=True)
    ap.add_argument("--deps", required=True)
    ap.add_argument("--port", type=int, default=8765)
    a = ap.parse_args()
    boards = pathlib.Path(a.boards).expanduser().resolve()
    boards.mkdir(parents=True, exist_ok=True)
    handler = make_handler(boards, pathlib.Path(a.deps).expanduser().resolve())
    server = http.server.ThreadingHTTPServer(("127.0.0.1", a.port), handler)
    print(f"http://127.0.0.1:{a.port}/#<주제>  boards={boards}  (종료: Ctrl+C)", flush=True)
    server.serve_forever()
