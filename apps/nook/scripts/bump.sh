#!/usr/bin/env bash
# 앱 버전: 고칠 때마다 CHANGELOG.md 의 Unreleased 에 쌓기만 하고, 릴리즈할 때 한 번 올린다.
# 로컬에서 설치해 쓰며 고치는 동안 VERSION 은 마지막 릴리즈 그대로다. 미리 올리면 같은 번호의 서로 다른 앱이 생기고,
# 릴리즈한 뒤에도 번호가 같아 로컬 설치본에 업데이트가 안내되지 않는다.
# 롤포워드: 롤백할 때도 이전 코드를 더 높은 번호로 다시 낸다. 번호를 내리지 않는다.
#   bump.sh add <patch|minor|major> <nook|secrets|capture|monitor> <feat|fix> <이슈번호> "바뀐 점 한 줄"
#             제품 절(Nook 은 셸 · 공통) 아래 feat 는 기능 추가 및 개선, fix 는 버그 수정 절에 들어간다. 한 줄은 개조식으로 60자 안,
#             한글 · 영문 · 숫자 · 공백 · , . / + - 만 쓴다(업데이트 뒤 말풍선에 그대로 보인다, #1552).
#   bump.sh next      다음 버전을 출력한다. 쌓인 것이 없으면 빈 출력
#   bump.sh release   쌓인 것 중 가장 큰 단위로 한 번 올리고 Unreleased 를 그 버전으로 끊는다. 쌓인 것이 없으면 아무것도 하지 않는다.
#                     머지 직후 릴리즈 워크플로(.github/workflows/release.yml)만 부른다
#   NOOK_BUMP_DIR=<폴더>  VERSION · CHANGELOG.md 를 찾을 자리(셀프테스트용)
set -euo pipefail
cd "${NOOK_BUMP_DIR:-$(dirname "$0")/..}"
exec python3 -I - "$@" <<'PY'
import datetime, pathlib, re, sys, unicodedata

KINDS = ["patch", "minor", "major"]
# 제품 id → 절 이름. Nook 은 셸과 공통 부분이고, 그 뒤는 Nook 앱의 모듈 목록(Module.all)과 같은 id · 이름 · 순서다.
# 모듈 목록과 어긋나면 ReleaseNotesTests 가 실패한다.
PRODUCTS = {"nook": "Nook", "secrets": "Secrets", "capture": "Capture", "monitor": "Monitor"}
SECTIONS = {"feat": "#### 기능 추가 및 개선", "fix": "#### 버그 수정"}
ISSUE_URL = "https://github.com/idean3885/claude-ops-agent/issues/"
LIMIT = 60
USAGE = 'bump.sh: add <patch|minor|major> <nook|secrets|capture|monitor> <feat|fix> <이슈번호> "바뀐 점 한 줄" · next · release'
HEADER = "## Unreleased\n"
ITEM = re.compile(r"- \[(patch|minor|major) (nook|secrets|capture|monitor) (feat|fix) (\d+)\] (.+)")
ALLOWED = re.compile(r"[가-힣A-Za-z0-9 ,./+\-]+")
args = sys.argv[1:]
log, version = pathlib.Path("CHANGELOG.md"), pathlib.Path("VERSION")
text = log.read_text(encoding="utf-8")


def split():
    """(앞, Unreleased 의 줄들, 뒤). 첫 버전 절 앞의 Unreleased 만 본다."""
    first = re.search(r"^## ", text, re.M)
    at = first.start() if first else len(text)
    if not text.startswith(HEADER, at):
        return text[:at], [], text[at:]
    rest = text[at + len(HEADER):]
    end = re.search(r"^## ", rest, re.M)
    cut = end.start() if end else len(rest)
    return text[:at], [line for line in rest[:cut].splitlines() if line.strip()], rest[cut:]


head, items, tail = split()


def parsed():
    found = [ITEM.fullmatch(item) for item in items]
    if not all(found):
        sys.exit("bump.sh: Unreleased 의 줄은 「- [단위 제품 분류 이슈번호] 바뀐 점」이어야 한다. add 로 쌓는다.")
    return found


def following():
    parts = [int(n) for n in version.read_text().strip().split(".")]
    top = 2 - max(KINDS.index(m[1]) for m in parsed())
    parts[top] += 1
    return ".".join(map(str, parts[:top + 1] + [0] * (2 - top)))


def refuse(line):
    """한 줄이 말풍선에 그대로 보일 수 있는가. 거절 사유를 돌려준다."""
    if not line or "\n" in line:
        return "한 줄이 비었거나 여러 줄이다"
    if len(line) > LIMIT:
        return f"{LIMIT}자를 넘는다({len(line)}자). 개조식으로 줄인다"
    if not ALLOWED.fullmatch(line):
        bad = "".join(sorted({c for c in line if not ALLOWED.fullmatch(c)}))
        return f"특수 문자를 쓰지 않는다: {bad}"
    if line.endswith("다") or line.endswith("."):
        return "개조식으로 끝낸다(「~다」 · 마침표 없이 명사로)"
    return None


if len(args) == 6 and args[0] == "add" and args[1] in KINDS and args[2] in PRODUCTS and args[3] in SECTIONS and args[4].isdigit():
    # 인자가 자모로 풀린 한글(NFD)로 올 수 있다(파일 이름에서 옮긴 글 · 다른 프로세스가 넘긴 인자). 합친 뒤 본다.
    line = unicodedata.normalize("NFC", args[5]).strip()
    reason = refuse(line)
    if reason:
        sys.exit(f"bump.sh: {reason}")
    parsed()
    items.append(f"- [{args[1]} {args[2]} {args[3]} {args[4]}] {line}")
    log.write_text(head + HEADER + "\n" + "\n".join(items) + "\n\n" + tail, encoding="utf-8")
    print(f"Unreleased {len(items)}건 · 릴리즈하면 {following()}")
elif args == ["next"]:
    if items:
        print(following())
elif args == ["release"]:
    if items:
        new = following()
        body = []
        for product, name in PRODUCTS.items():
            parts = []
            for section, title in SECTIONS.items():
                lines = [f"- {m[5]} ([#{m[4]}]({ISSUE_URL}{m[4]}))" for m in parsed() if m[2] == product and m[3] == section]
                if lines:
                    parts.append(title + "\n\n" + "\n".join(lines))
            if parts:
                body.append(f"### {name}\n\n" + "\n\n".join(parts))
        log.write_text(head + f"## {new} ({datetime.date.today()})\n\n" + "\n\n".join(body) + "\n\n" + tail, encoding="utf-8")
        version.write_text(new + "\n")
        print(new)
else:
    sys.exit(USAGE)
PY
