#!/usr/bin/env python3
"""금지 표현 룰 자체 점검.

패턴을 고치면 오탐을 줄이면서 정탐까지 함께 빠질 수 있다. 응답 검사는 걸린 것만 알리므로
빠진 정탐은 신호가 없다. 잡혀야 하는 문장과 통과해야 하는 문장을 고정해 그 붕괴를 잡는다.

    python3 scripts/selftest-forbidden-words.py [룰 파일] [표준 용어 목록]

룰 파일 · 목록을 주면 그 파일을 시험한다. 고치기 전 룰로 실패하는지 볼 때 쓴다.
표준 용어 목록의 「검출」 칸도 같은 훅이 읽으므로 여기서 함께 시험한다.
"""

from __future__ import annotations

import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RULES = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    ROOT, "config", "style-rules", "forbidden-words.json")

conf = json.load(open(RULES, encoding="utf-8"))
# 응답 검사 훅(hooks/forbidden-words-stop.sh)과 같은 방식으로 어미 묶음을 펼친다
endings = conf.get("_endingClass") or "(?:다|는|고|서|면|지|기|은|을|었|았)"
patterns = [re.compile(r["pattern"].replace("%E%", endings)) for r in conf["rules"]]
# 표준 용어 검출 칸: 훅과 같은 해석기(scripts/terms.py)로 읽는다
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import terms  # noqa: E402
TERMS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "config", "style-rules", "base", "terms.md")
patterns += [re.compile(r["pattern"]) for r in terms.detection_rules(open(TERMS, encoding="utf-8").read())]


def caught(sentence: str) -> bool:
    return any(p.search(sentence) for p in patterns)


MUST_CATCH = [
    "설정 값이 코드에 박힘.",
    "회원 목록 3종에 조건을 추가한다.",
    "타입 라벨 5종 중 하나여야 한다.",
    "게이트 3종",
    "이유는 단순하고, 걸림돌은 전환 비용이다.",
    "순서와 재전달을 내줬습니다.",
    "지연을 내준다.",
    "가벼운 쓰기가 무거운 읽기 뒤에 줄을 서느라 꼬리가 길어졌다.",
    "쓰기는 CPU 차례를 기다리며 줄을 섬",
    "줄서기 효과가 생긴다.",
    "요청이 줄 서 있다.",
    "새 판이 배포되면 본다.",
    "worker 는 변경 전 판이라 다음 배포 뒤 본다.",
    "서버가 뜨면 확인한다.",
    "파드가 떠 있는지 본다.",
    "새 판이 뜨면 확인한다.",
    "배포된 판을 확인한다.",
    "파드가 안 뜬다.",
    "서버가 정상적으로 뜨면 본다.",
    "컨테이너가 떠서 응답한다.",
    "Pod 가 뜨면 본다.",
    "이전 판에서는 됐다.",
    "새 판입니다.",
    "새 판부터 적용한다.",
    "파드가 뜨지 않는다.",
    "서버가 뜬 후 확인한다.",
    "웹서버가 뜨면 본다.",
    "파드가 아직 안 떴다.",
    "서버가 뜹니다.",
    "원칙 · 개념 한 쌍으로 정리한다.",
    "도메인 동사 쌍을 고정한다.",
    "쌍으로 묶는다.",
    "다섯 개 언어쌍을 검증했다.",
    "쌍방향 통신을 연다.",
    "키-값 쌍을 저장한다.",
    "쌍마다 비교한다.",
    "한쌍으로 묶는다.",
    "쌍들을 비교한다.",
    "이 둘은 쌍인데 다르다.",
    "두 값이 쌍입니다.",
    "쌍끼리 묶는다.",
    "쌍별로 센 값이다.",
    "쌍처럼 다룬다.",
    "값을 쌍, 목록으로 나눈다.",
    "**쌍** 표기",
    "`쌍` 표기",
    "쌍마다 센다.",
    "쌍하고 비교한다.",
    "쌍조차 없다.",
    "쌍방이 합의한다.",
    "(원칙, 개념) 쌍",
    "요청이 외부로 나간다.",
    "메일이 나갔다.",
    "상태 전이가 일어난다.",
    "값을 뺀다.",
    "이 항목은 뺄 수 있다.",
    "배선 테스트가 통과했다.",
    "무인증 접근이 가능하다.",
    "모니터링 경로가 무인증으로 열려 있다.",
    "셀렉터가 라벨로 파드를 고른다.",
    "후보 중 하나를 골라 적용한다.",
    "방안을 고를 때 대조군을 둔다.",
    "어느 쪽을 고르는지 적는다.",
    "하나를 고르고 근거를 댄다.",
    "후보가 여럿이면 하나를 고르면 된다.",
    "이름 고르기가 어렵다.",
    "대상을 고르며 기준을 적는다.",
    "후보를 고르려 한다.",
    "하나를 고르자.",
    "하나를 고르세요.",
    "하나를 고르십시오.",
    "옛 비밀번호를 지운다.",
    "옛 차트로 되돌린다.",
    "방안 하나를 골랐다.",
    "이 안을 고릅니다.",
    "폴러가 작업을 집는다.",
    "행을 집어 실행한다.",
    "다른 서버가 집어 간다.",
    "다른 서버가 집어 갔다.",
    "작업을 집지 않는다.",
    "워커가 집어서 실행한다.",
    "Infra 오류 응답에는 code가 항상 있다.",
    "언제나 같은 값이 온다.",
    "결코 실패하지 않는다.",
    "절대 다운되지 않는다.",
    "절대로 바뀌지 않는다.",
    "5시간 창 기준으로 집계한다.",
    "주간 창이 끝나면 초기화된다.",
    "1시간 창으로 나눠 읽는다.",
    "되돌리는 비용이 크다.",
    "되돌리기 비싼 결정만 사람이 본다.",
    "되돌리기 어려운 변경이다.",
    "이슈를 할 일로 되돌렸다.",
    "상태를 되돌려 둔다.",
    "되돌린 이슈를 다시 본다.",
    "되돌릴 항목이 남았다.",
    "상태 되돌림이 필요하다.",
    "할 일로 되돌립니다.",
    "실패하면 이전 상태로 되돌리는 것이 롤백이다.",
    "집계 창을 늘린다.",
    "5시간 창이 리셋된다.",
    "10분창마다 집계한다.",
    "일간 창, 주간 창 둘 다 본다.",
    "시간 창의 끝에서 자른다.",
    "결측 분은 집계에서 뺀다.",
    "CPU 결측이 22분이다.",
]

MUST_PASS = [
    "트레이드오프 비용은 전환 시간이다.",
    "값은 3종류로 나뉜다.",
    "1종합 점검을 한다.",
    "목록이 3개 늘었다.",
    "세 번째 단계에서 멈춘다.",
    "이 방식의 단점은 느리다는 것이다.",
    "한 줄로 서술한다.",
    "세 줄 요약을 둔다.",
    "줄 바꿈을 지킨다.",
    "줄여서 부른다.",
    "각 줄 서식을 맞춘다.",
    "세 줄 선택 후 복사한다.",
    "한 줄 설명을 단다.",
    "판단 근거를 적는다.",
    "새 판정 기준을 둔다.",
    "화면에 창이 뜬다.",
    "팝업이 뜨면 닫는다.",
    "고문서 판본을 본다.",
    "새 판로를 연다.",
    "새 판촉 행사를 한다.",
    "앱이 뜨거워진다.",
    "프로세스는 뜨문뜨문 로그를 낸다.",
    "게시판이 뜬다.",
    "간판이 뜬다.",
    "서비스가 떴다.",
    "노드가 떠 있는 그래프.",
    "파드가 떠나면 정리한다.",
    "서버 이름이 뜬금없다.",
    "`있다`(쌍시옷)와 자모가 다르다.",
    "쌍둥이 서버를 둔다.",
    "쌍꺼풀 수술을 했다.",
    "쌍기역으로 시작한다.",
    "쌍디귿 · 쌍비읍 · 쌍지읒을 쓴다.",
    "쌍용 차를 탄다.",
    "쌍점 뒤에 띄어 쓴다.",
    "쌍따옴표로 감싼다.",
    "두 팀이 쌍벽을 이룬다.",
    "쌍봉 분포가 나온다.",
    "쌍곡선 함수를 쓴다.",
    "쌍이응은 자모다.",
    "쌍도끼를 든다.",
    "쌍쌍이 앉는다.",
    "쌍방울이 울린다.",
    "어휘쌍을 고정한다.",
    "순서쌍으로 적는다.",
    "쌍코피가 났다.",
    "쌍권총을 든다.",
    "쌍떡잎식물이다.",
    "쌍대 문제로 푼다.",
    "한쌍둥이 형제다.",
    "유한쌍곡선을 그린다.",
    "쌍자음과 쌍받침을 적는다.",
    "도메인 동사 짝을 고정한다.",
    "집은 서울에 있다.",
    "집계 결과를 본다.",
    "값을 목록에 집어넣는다.",
    "항목을 집어넣는다.",
    "항목 집합을 본다.",
    "항목을 집어서 넣는다.",
    "집어 가격을 본다.",
    "작업 집은 서울에 있다.",
    "작업에 집중한다.",
    "예측이 빗나간 경우다.",
    "시간이 지나가면 만료된다.",
    "릴리스 확정 전이라 보류한다.",
    "회신 전이면 기다린다.",
    "뺄셈으로 잔여를 구한다.",
    "부하가 노드에 고르게 퍼진다.",
    "응답 시간이 고르지 않다.",
    "고른 분포를 기대한다.",
    "옛날 방식이다.",
    "이전 비밀번호를 지운다.",
    "기존 Secret 을 남긴다.",
    "되고 안되고를 우리가 어떻게 압니까?",
    "절대값을 비교한다.",
    "절대경로로 지정한다.",
    "절대적인 기준은 없다.",
    "항상성을 유지한다.",
    "창고에 쌓인다.",
    "창의적인 답을 낸다.",
    "창업 지원 사업이다.",
    "출력창에 찍힌다.",
    "창이 뜨면 닫는다.",
    "브라우저 창을 연다.",
    "창문을 닫는다.",
    "API 진입 창구를 둔다.",
    "집계 창구를 연다.",
    "주간 창업 행사가 있다.",
    "시간 창의성을 기른다.",
    "1시간 윈도우로 나눈다.",
    "지난 분기를 되돌아본다.",
    "출발점으로 되돌아온다.",
    "복구 비용이 큰 작업은 승인받는다.",
]

failures = 0
for s in MUST_CATCH:
    ok = caught(s)
    print(("OK  " if ok else "FAIL") + " 잡힘: " + s)
    failures += not ok
# 통지 문자열: D-18 은 앞 낱말을 함께 매칭해 무엇이 걸렸는지 보이게 한다
_d18 = [re.compile(r["pattern"].replace("%E%", endings)) for r in conf["rules"] if r.get("taxonomyId") == "ai-tells.md D-18"]
for s, want in [("원칙 · 개념 한 쌍으로 정리한다.", "한 쌍"), ("키-값 쌍을 저장한다.", "키-값 쌍")]:
    got = _d18[0].search(s).group(0) if _d18 and _d18[0].search(s) else None
    ok = got == want
    print(("OK  " if ok else "FAIL") + f" 통지: {s} → {got}")
    failures += not ok

for s in MUST_PASS:
    ok = not caught(s)
    print(("OK  " if ok else "FAIL") + " 통과: " + s)
    failures += not ok

# 실제 응답 검사 훅을 실행한다. 정규식만 따로 대조하면 훅이 검출 칸을 읽지 않아도 통과한다 (#1247)
import shutil  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402


_ABSENT = object()


def run_hook(plugin_root: str, text: str, last_message: object = _ABSENT) -> str:
    with tempfile.TemporaryDirectory() as home:
        transcript = os.path.join(home, "t.jsonl")
        with open(transcript, "w", encoding="utf-8") as f:
            f.write(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}},
                               ensure_ascii=False) + "\n")
        os.makedirs(os.path.join(home, ".claude"))
        env = dict(os.environ, HOME=home, CLAUDE_PLUGIN_ROOT=plugin_root)
        subprocess.run(["bash", os.path.join(plugin_root, "hooks", "forbidden-words-stop.sh")],
                       input=json.dumps({"transcript_path": transcript, **({} if last_message is _ABSENT else {"last_assistant_message": last_message})}),
                       text=True, env=env,
                       capture_output=True, timeout=30)
        pending = os.path.join(home, ".claude", ".forbidden-violations-pending")
        return open(pending, encoding="utf-8").read() if os.path.exists(pending) else ""


hook_checks = 0
out = run_hook(ROOT, "5시간 창이 끝나면 다시 본다.")
ok = "표준 용어 「범위 · 윈도우」" in out
print(("OK  " if ok else "FAIL") + " 훅: 표준 용어 검출 칸을 읽는다")
failures += not ok
hook_checks += 1
with tempfile.TemporaryDirectory() as bare:
    # 표준 용어 목록 · 해석기가 없는 설치본: 금지 표현 검사만 하고 멈추지 않는다
    os.makedirs(os.path.join(bare, "config", "style-rules"))
    shutil.copy(os.path.join(ROOT, "config", "style-rules", "forbidden-words.json"), os.path.join(bare, "config", "style-rules"))
    shutil.copytree(os.path.join(ROOT, "hooks"), os.path.join(bare, "hooks"))
    out = run_hook(bare, "5시간 창이 끝나면 그 값을 뺐다.")
    ok = "뺐" in out and "표준 용어" not in out
    print(("OK  " if ok else "FAIL") + " 훅: 목록이 없으면 금지 표현 검사만 한다")
    failures += not ok
    hook_checks += 1

# transcript 기록이 늦은 턴: 훅은 입력의 마지막 응답을 검사한다 (#1505)
out = run_hook(ROOT, "직전 턴 응답은 깨끗하다.", "이번 턴 응답에서 그 값을 뺐다.")
ok = "뺐" in out
print(("OK  " if ok else "FAIL") + " 훅: transcript 가 늦어도 이번 턴 응답을 검사한다")
failures += not ok
hook_checks += 1
out = run_hook(ROOT, "직전 턴 응답에서 그 값을 뺐다.", "이번 턴 응답은 깨끗하다.")
ok = out == ""
print(("OK  " if ok else "FAIL") + " 훅: 앞 턴 응답의 표현을 이번 턴 위반으로 남기지 않는다")
failures += not ok
hook_checks += 1

out = run_hook(ROOT, "transcript 응답에서 그 값을 뺐다.", 123)
ok = "뺐" in out
print(("OK  " if ok else "FAIL") + " 훅: 마지막 응답 필드가 문자열이 아니면 transcript 를 검사한다")
failures += not ok
hook_checks += 1

# 입력 훅: 재발 용어를 매 턴 싣고, 위반 기록이 있으면 함께 통지한다 (#1249)
def run_prompt_hook(plugin_root: str, pending: str | None) -> str:
    with tempfile.TemporaryDirectory() as home:
        os.makedirs(os.path.join(home, ".claude"))
        if pending is not None:
            open(os.path.join(home, ".claude", ".forbidden-violations-pending"), "w", encoding="utf-8").write(pending)
        env = dict(os.environ, HOME=home, CLAUDE_PLUGIN_ROOT=plugin_root)
        return subprocess.run(["bash", os.path.join(plugin_root, "hooks", "forbidden-words-prompt.sh")],
                              input="{}", text=True, env=env, capture_output=True, timeout=30).stdout


out = run_prompt_hook(ROOT, None)
ok = "「창」 → 「윈도우」" in out and "검출된 금지 표현" not in out
print(("OK  " if ok else "FAIL") + " 입력 훅: 위반이 없어도 재발 용어를 싣는다")
failures += not ok
hook_checks += 1
out = run_prompt_hook(ROOT, "  - 패턴 `x` 매칭: x → 대체 `y`")
ok = "「창」 → 「윈도우」" in out and "검출된 금지 표현" in out
print(("OK  " if ok else "FAIL") + " 입력 훅: 위반이 있으면 재발 용어와 함께 통지한다")
failures += not ok
hook_checks += 1
with tempfile.TemporaryDirectory() as bare:
    shutil.copytree(os.path.join(ROOT, "hooks"), os.path.join(bare, "hooks"))
    out = run_prompt_hook(bare, "  - 패턴 `x` 매칭: x → 대체 `y`")
    ok = "검출된 금지 표현" in out
    print(("OK  " if ok else "FAIL") + " 입력 훅: 목록이 없어도 위반 통지는 이어 간다")
    failures += not ok
    hook_checks += 1

total = len(MUST_CATCH) + len(MUST_PASS) + hook_checks
print(f"{total - failures}/{total} 통과")
sys.exit(1 if failures else 0)
