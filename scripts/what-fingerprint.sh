#!/usr/bin/env bash
# what-fingerprint.sh: 이슈 본문의 What 절 지문 (#1493).
#
# 시작 어댑터(gh-issue.sh start)가 「작업 시작」 댓글에 남기고, 최종 점검(final-check.sh)이
# 지금 본문의 지문과 비교해 작업 중 명세가 바뀌었는지 판정한다. 계산이 둘이면 언젠가 다르게 읽으므로 여기 하나만 둔다.
#
# 사용: what-fingerprint.sh < 본문
#   출력: 지문 12자. What 절(`## What` 또는 `## What?` 제목부터 다음 `## ` 전까지)이 없으면 아무것도 내지 않고 종료 1.
#   공백 차이(줄바꿈 · 들여쓰기 · 글머리 기호 앞뒤 공백)는 같은 지문이다. 글자가 바뀌면 다른 지문이다.
set -uo pipefail

python3 -c '
import hashlib, re, sys
body = sys.stdin.read().replace("\r\n", "\n")
m = re.search(r"^##[ \t]+What\??[ \t]*\n(.*?)(?=^##[ \t]|\Z)", body, re.M | re.S)
if not m:
    sys.exit(1)
text = " ".join(m.group(1).split())
if not text:
    sys.exit(1)
print(hashlib.sha256(text.encode("utf-8")).hexdigest()[:12])
'
