#!/usr/bin/env bash
# 앱 버전: 고칠 때마다 CHANGELOG.md 의 Unreleased 에 쌓기만 하고, 릴리즈할 때 한 번 올린다.
# 로컬에서 설치해 쓰며 고치는 동안 VERSION 은 마지막 릴리즈 그대로다. 미리 올리면 같은 번호의 서로 다른 앱이 생기고,
# 릴리즈한 뒤에도 번호가 같아 로컬 설치본에 업데이트가 안내되지 않는다.
# 롤포워드: 롤백할 때도 이전 코드를 더 높은 번호로 다시 낸다. 번호를 내리지 않는다.
#   bump.sh add <patch|minor|major> "바뀐 점 한 줄 (사용자가 보는 문장)"
#   bump.sh next      다음 버전을 출력한다. 쌓인 것이 없으면 빈 출력
#   bump.sh release   쌓인 것 중 가장 큰 단위로 한 번 올리고 Unreleased 를 그 버전으로 끊는다. 쌓인 것이 없으면 아무것도 하지 않는다.
#                     머지 직후 릴리즈 워크플로(.github/workflows/release.yml)만 부른다
#   NOOK_BUMP_DIR=<폴더>  VERSION · CHANGELOG.md 를 찾을 자리(셀프테스트용)
set -euo pipefail
cd "${NOOK_BUMP_DIR:-$(dirname "$0")/..}"
exec python3 -I - "$@" <<'PY'
import datetime, pathlib, re, sys

KINDS = ["patch", "minor", "major"]
USAGE = 'bump.sh: add <patch|minor|major> "바뀐 점 한 줄" · next · release'
HEADER = "## Unreleased\n"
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


def following():
    kinds = [re.match(r"- \[(patch|minor|major)\] ", item) for item in items]
    if not all(kinds):
        sys.exit("bump.sh: Unreleased 의 줄은 「- [patch|minor|major] 바뀐 점」이어야 한다. add 로 쌓는다.")
    parts = [int(n) for n in version.read_text().strip().split(".")]
    top = 2 - max(KINDS.index(kind[1]) for kind in kinds)
    parts[top] += 1
    return ".".join(map(str, parts[:top + 1] + [0] * (2 - top)))


if len(args) == 3 and args[0] == "add" and args[1] in KINDS and args[2].strip() and "\n" not in args[2]:
    items.append(f"- [{args[1]}] {args[2].strip()}")
    log.write_text(head + HEADER + "\n" + "\n".join(items) + "\n\n" + tail, encoding="utf-8")
    print(f"Unreleased {len(items)}건 · 릴리즈하면 {following()}")
elif args == ["next"]:
    if items:
        print(following())
elif args == ["release"]:
    if items:
        new = following()
        lines = [re.sub(r"^- \[\w+\] ", "- ", item) for item in items]
        log.write_text(head + f"## {new} ({datetime.date.today()})\n\n" + "\n".join(lines) + "\n\n" + tail, encoding="utf-8")
        version.write_text(new + "\n")
        print(new)
else:
    sys.exit(USAGE)
PY
