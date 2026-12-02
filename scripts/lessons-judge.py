#!/usr/bin/env python3
"""레슨런 판정을 작업 시간 밖에서 돌리고 정답률을 쌓는다.

    lessons-judge.py spawn                 SessionStart 훅. 수집 · 판정은 분리 프로세스에 맡기고 바로 끝낸다
    lessons-judge.py worker <paths...>     새로 끝난 세션을 모두 수집한 뒤, 트랜스크립트를 판정해 judgments.jsonl 에 쌓는다 (ADR-0050)
    lessons-judge.py report [--days N]     정답률 · 원인 · 승인 대기
    lessons-judge.py report --split <시작일>          시범 시작일 전 · 뒤 정답률을 원인별로 비교
    lessons-judge.py report --sessions-from <jsonl> [--days N]  그 지표 파일의 세션들과 나머지의 정답률
    lessons-judge.py samples [--n 5]       사람이 판정할 표본
    lessons-judge.py sample-record <transcript> <answer> <correct|content|level|path>
    lessons-judge.py approve               report 가 마지막으로 보인 승인 묶음(등재 후보)만 검토 완료로 바꾼다
    lessons-judge.py wrap                  세션 마무리 훅. 올릴 대기가 있으면 승인 묶음 안내 한 줄 (ADR-0047)
    lessons-judge.py baseline [--sample 20] 기준선 1회: 설치 이전 지난 기록 표본을 판정한다 (다시 실행하지 않는다)
    lessons-judge.py baseline --path [--sample 20]  경로 원인 기준선 1회: 원인 둘 시절에 판정한 세션을 다시 판정한다 (ADR-0043)

설계 원천은 docs/lessons.md 「언제 하는가」 · 「기계가 하는 것과 하지 않는 것」 · 「지표」.
"""

from __future__ import annotations

import datetime
import glob
import re
import json
import os
import random
import subprocess
import sys
import time

QUIET_SECONDS = 30 * 60
WINDOW_DAYS = 14
BATCH = 5
LOCK_STALE_SECONDS = 2 * 60 * 60
NOTICE_DAYS = 7
MAX_FAILS = 3
JUDGE_TIMEOUT = 600
USER_CAP = 1500
ANSWER_CAP = 1200
SAMPLE_GOAL = 50
AGREEMENT_MIN = 0.8      # 사람 표본과의 일치도가 이 값 밑이면 기계 판정 지표를 쓰지 않는다 (ADR-0037)
DAILY_MAX = 10           # 하루 판정 상한. 비용이 사용 한도를 갉아먹지 않게 한다
INPUT_CAP = 150_000      # 판정 입력 글자 상한 (#991 실측: 14만 자 ≈ 0.41달러)
TERMS_ASSET = "terms.md"  # 표준 용어 목록. 항목마다 등재일이 있어 교정 시각과 비교한다 (#1232)
APPROVE_BATCH = 5        # 한 번에 올리고 닫는 등재 후보 수. 세션 마무리 3분 안에 끝나는 양이다 (ADR-0047, 단위는 #1209 부터 후보)
EXPIRE_DAYS = 7          # 판정한 뒤 이 기간이 지난 대기는 만료로 닫는다. 진짜 교훈은 재발해 다시 올라온다 (ADR-0047, 기점은 ADR-0050)
TAXONOMY = 2             # 원인 갈래 판. 1 = 내용 · 수준 (ADR-0037), 2 = 내용 · 수준 · 경로 (ADR-0043). 판이 다른 행은 경로를 비교하지 않는다
INPUT = 2                # 판정 입력 판. 1 = 문자열 사용자 발화만, 2 = 블록 목록 사용자 발화 포함 (#1237). 판이 다른 행은 전후 비교에 섞지 않는다
INTERRUPT_MARK = "[Request interrupted"  # 하네스가 넣는 중단 표시. 사용자가 쓴 글이 아니다
CAUSES = ("content", "level", "path")
USAGE_KEYS = ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")
COLLECT_PREFIX = "lessons-collect-"  # 수집 기록 월 파일 이름 앞부분. 지표 폴더의 월 단위 관례(expert-route-YYYY-MM)를 따른다 (ADR-0050)
# why: 판정 입력에 설정 출처 · MCP · 도구 · 스킬이 실리면 판정마다 고정 비용이 든다. 판정은 대화 글만 읽으면 된다 (ADR-0050)
JUDGE_SYSTEM = "주어진 대화를 지시대로 판정해 JSON 한 줄만 출력한다."
JUDGE_ISOLATION = ["--setting-sources", "", "--strict-mcp-config", "--tools", "",
                   "--disable-slash-commands", "--system-prompt", JUDGE_SYSTEM]

PROMPT = """아래는 한 작업 세션의 대화다. A<번호> 는 어시스턴트 답, USER 는 사용자 발화다.
사용자 발화가 직전 답을 바로잡는 경우(사실 · 판단 정정, 같은 것을 다시 물음, 분량 · 단계 · 형식 지적)만 교정으로 센다. 새 지시 · 승인 · 다음 질문은 교정이 아니다. 어시스턴트가 사용자의 말을 바로잡은 답(용어 교정 줄 등)은 어시스턴트의 실수가 아니므로 교정이 아니다.
교정마다 원인을 content(질문에 맞게 답하지 못함), level(정해 둔 수준 · 분량 · 형식에 맞추지 못함), path(불렀어야 할 스킬 · 전문가 · 검증 단계를 부르지 않고 직접 해서 생긴 교정) 중 하나로 분류한다. 사용자 지적이 부르지 않은 스킬 · 전문가 · 단계를 가리키면 path 를 우선한다.
admit: 그 교정에서 남길 것이 등재 조건에 드는지 분류한다. fact(다시 조사하려면 비용이 드는 환경 사실) · procedure(되돌릴 수 없는 작업의 절차) · taste(추측할 수 없는 사용자 취향) · none(그 밖. 판단 · 태도 · 그 자리의 실수).
asset_hint: 그 실수를 막을 수 있던 규칙 · 원칙 · 자산이 대화 안에 언급되었거나 사용자가 「이미 정해 둔 것」이라고 했으면, 대화에 나온 파일 경로나 이름을 그대로 옮긴다(바꿔 부르지 않는다). 없으면 빈 문자열.
asset_term: asset_hint 가 표준 용어 목록(terms.md)이면 그 교정이 가리키는 표준 용어 항목 제목(### 다음 글자 그대로)을 적는다. 그 밖이면 빈 문자열.
JSON 한 줄만 출력: {"answers": <A 개수>, "corrections": [{"answer": "A12", "cause": "content|level|path", "admit": "fact|procedure|taste|none", "why": "<20자>", "asset_hint": "", "asset_term": ""}]}

"""


def home_dir() -> str:
    return os.path.join(os.path.expanduser("~"), ".claude")


def lessons_dir() -> str:
    path = os.path.join(home_dir(), "ops-agent", "lessons")
    os.makedirs(path, exist_ok=True)
    return path


def work_dir() -> str:
    """판정용 자식 세션의 작업 디렉토리. 이 디렉토리의 기록은 판정 대상에서 뺀다."""
    path = lesson_path("work")
    os.makedirs(path, exist_ok=True)
    return path


def lesson_path(name: str) -> str:
    return os.path.join(lessons_dir(), name)


def metrics_dir() -> str:
    return os.path.join(home_dir(), "ops-agent", "metrics")


def load_state() -> dict:
    try:
        with open(lesson_path("state.json"), encoding="utf-8") as f:
            state = json.load(f)
    except (OSError, ValueError):
        state = {}
    state.setdefault("last_scan", 0)
    state.setdefault("judged", {})
    state.setdefault("last_approval", None)
    state.setdefault("fails", {})
    # why: 설치 전 세션까지 판정하면 첫 설치 때 수십 건이 한꺼번에 비용을 쓴다. 설치 시점부터 센다
    state.setdefault("since", time.time())
    return state


def save_state(state: dict) -> None:
    tmp = lesson_path("state.json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False)
    os.replace(tmp, lesson_path("state.json"))


def read_jsonl(path: str) -> list[dict]:
    rows = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    rows.append(json.loads(line))
                except ValueError:
                    continue
    except OSError:
        pass
    return rows


def rewrite_jsonl(path: str, rows: list[dict]) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    os.replace(tmp, path)


def append_jsonl(path: str, row: dict) -> None:
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def today() -> str:
    return datetime.date.today().isoformat()


# --- 추출 ---

def extract(path: str) -> list[tuple[str, str]]:
    """[("USER", 글) | ("A<번호>", 글)] 를 순서대로 돌려준다."""
    items: list[tuple[str, str]] = []
    count = 0
    for row in read_jsonl(path):
        kind = row.get("type")
        content = (row.get("message") or {}).get("content")
        if kind == "user":
            # why: 메타 행은 하네스가 넣은 글(스킬 본문 · 이미지 경로 주석)이다
            text = "" if row.get("isMeta") else user_text(content)
            if text:
                items.append(("USER", text[:USER_CAP]))
        elif kind == "assistant" and isinstance(content, list):
            text = "\n".join(
                b.get("text", "") for b in content
                if isinstance(b, dict) and b.get("type") == "text"
            ).strip()
            if text:
                count += 1
                items.append((f"A{count}", text[:ANSWER_CAP]))
    return items


def user_text(content) -> str:
    """사용자가 쓴 글. 이미지 첨부 · 붙여 넣기 발화는 블록 목록으로 저장돼 텍스트 블록만 모은다 (#1237).
    도구 결과 블록, 태그로 시작하는 주입 글, 중단 표시는 사용자가 쓴 글이 아니라 뺀다."""
    if isinstance(content, str):
        parts = [content]
    elif isinstance(content, list):
        parts = [b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text"]
    else:
        parts = []
    kept = [p.strip() for p in parts
            if p.strip() and not p.lstrip().startswith(("<", INTERRUPT_MARK))]
    return "\n".join(kept)


def render(items: list[tuple[str, str]]) -> str:
    return "\n\n".join(f"{label}: {text}" for label, text in items)


def count_answers(items: list[tuple[str, str]]) -> int:
    return sum(1 for label, _ in items if label != "USER")


# --- spawn ---

def pending_count() -> int:
    return sum(1 for r in read_jsonl(lesson_path("judgments.jsonl")) if r.get("status") == "pending")


def terms_dates() -> dict[str, str]:
    """표준 용어 목록의 항목별 등재일. 항목 단위 날짜를 가진 자산은 이 목록뿐이다 (#1232)."""
    path = os.environ.get("OPS_AGENT_LESSONS_TERMS") or os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "config", "style-rules", "base", "terms.md")
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError:
        return {}
    dates: dict[str, str] = {}
    title = ""
    for line in lines:
        if line.startswith("### "):
            title = line[4:].strip()
        elif title and line.startswith("- 등재: "):
            dates[title] = line[len("- 등재: "):].strip()[:10]
    return dates


def asset_key(row: dict, c: dict, dates: dict[str, str]) -> str:
    """재발로 셀 자산 이름. 빈 문자열이면 세지 않는다.
    why: 대화에 경로가 나왔다는 것만으로 세면, 그 항목이 등재되기 전의 교정(등재의 최초 사례)까지 재발이 된다.
    13건을 대조해 진짜 재발이 0건이었다 (#1231). 교정 시각에 그 항목이 있었음이 확인될 때만 센다.
    날짜를 비교할 수 있는 자산은 표준 용어 목록뿐이라, 그 밖의 자산은 지금처럼 경로로 센다."""
    hint = (c.get("asset_hint") or "").strip()
    if TERMS_ASSET not in hint:
        return hint
    term = (c.get("asset_term") or "").strip()
    registered = dates.get(term)
    if not registered:
        return ""
    day = datetime.date.fromtimestamp(session_time(row)).isoformat()
    # why: 교정 시각은 세션 날짜까지만 남는다. 등재한 날의 교정은 등재 전일 수 있어 세지 않는다
    return f"{TERMS_ASSET} {term}" if day > registered else ""


def asset_counts(rows: list[dict]) -> dict[str, int]:
    dates = terms_dates()
    counts: dict[str, int] = {}
    for r in rows:
        for c in r.get("corrections", []):
            k = asset_key(r, c, dates)
            if k:
                counts[k] = counts.get(k, 0) + 1
    return counts


def open_candidates(row: dict) -> list[dict]:
    """대기 세션에서 아직 사람이 보지 않은 등재 후보. 판정 전 행(admit 없음)도 후보다."""
    return [c for c in row.get("corrections", []) if c.get("admit") != "none" and not c.get("reviewed")]


def batch_candidates(rows: list[dict]) -> list[tuple[dict, dict]]:
    """이번 승인 묶음. 세션이 아니라 등재 후보 APPROVE_BATCH 개를 고른다.
    why: 세션 단위면 교정이 많은 세션 하나가 후보 수십 개를 끌고 와 마무리 3분 안에 못 열고 만료된다 (#1209)
    순서: 같은 자산이 2회 이상 걸린 후보(재발)를 먼저, 그다음 오래된 세션부터"""
    hints = asset_counts(rows)
    dates = terms_dates()
    pool = [(r, c) for r in rows if r.get("status") == "pending" for c in open_candidates(r)]
    pool.sort(key=lambda rc: 0 if hints.get(asset_key(rc[0], rc[1], dates), 0) >= 2 else 1)
    return pool[:APPROVE_BATCH]


def candidate_key(row: dict, c: dict) -> list[str]:
    """승인 묶음에 남기는 후보 식별자. 같은 세션의 다시 판정된 행에서도 같은 후보를 가리킨다."""
    return [row.get("transcript", ""), c.get("answer", ""), c.get("cause", ""), c.get("why", "")]


def save_shown_batch(batch: list[tuple[dict, dict]]) -> None:
    """report 가 보인 묶음을 남긴다. approve 는 이 목록만 닫는다 (#1352)."""
    tmp = lesson_path("batch.json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump([candidate_key(r, c) for r, c in batch], f, ensure_ascii=False)
    os.replace(tmp, lesson_path("batch.json"))


def pending_candidate_count() -> int:
    rows = [r for r in read_jsonl(lesson_path("judgments.jsonl")) if r.get("status") == "pending"]
    return sum(len(open_candidates(r)) for r in rows)


def days_since(date_text: str) -> float:
    d = datetime.date.fromisoformat(date_text)
    return (datetime.date.today() - d).days


def project_dir_name(path: str) -> str:
    """Claude Code 가 작업 디렉토리를 projects 하위 디렉토리 이름으로 바꾸는 규칙 (영숫자 외는 -)."""
    return re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(path))


def is_judge_transcript(path: str) -> bool:
    """판정용 자식 세션의 기록인가. 첫 사용자 발화가 판정 프롬프트로 시작하면 그렇다."""
    head = PROMPT.splitlines()[0]
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if d.get("type") == "user":
                    c = (d.get("message") or {}).get("content")
                    return isinstance(c, str) and c.startswith(head)
    except OSError:
        return False
    return False


def ended_sessions(session_id: str, now: float) -> list[tuple[float, str]]:
    """끝난 메인 세션 트랜스크립트 (수정 시각, 경로). 수집과 판정이 같은 규칙으로 고른다.
    서브에이전트 기록은 세션 디렉토리 아래에 있어 이 패턴에 걸리지 않는다."""
    pattern = os.path.join(home_dir(), "projects", "*", "*.jsonl")
    # why: 판정용 자식 세션도 기록을 남긴다. 그 기록을 다시 판정하면 판정이 판정을 낳는다
    judge_dir = project_dir_name(lesson_path("work"))
    found = []
    for path in glob.glob(pattern):
        if os.path.basename(os.path.dirname(path)) == judge_dir:
            continue
        if session_id and os.path.splitext(os.path.basename(path))[0] == session_id:
            continue
        try:
            mtime = os.path.getmtime(path)
        except OSError:
            continue
        if now - mtime < QUIET_SECONDS:
            continue
        found.append((mtime, path))
    return found


def select_targets(state: dict, session_id: str, now: float, baseline: bool = False) -> list[str]:
    """판정할 트랜스크립트. 남아 있는 트랜스크립트에서만 고른다.
    why: 수집 기록만 남은 세션은 판정하지 않고 건너뛴다. 답 본문이 없어 교정을 어느 답에 붙일지 정할 수 없고,
    발화만으로 판정하면 입력 판이 하나 더 생겨 정답률 비교가 갈라진다 (ADR-0050)"""
    picked = []
    for mtime, path in ended_sessions(session_id, now):
        if now - mtime > WINDOW_DAYS * 86400:
            continue
        if not baseline and mtime < state["since"]:
            continue
        if state["judged"].get(path) == mtime:
            continue
        if is_judge_transcript(path):
            state["judged"][path] = mtime
            continue
        picked.append((mtime, path))
    # why: 하루 상한 안에서 판정은 표본이다. 최근 세션부터 보면 지금의 정답률을 보고, 오래된 세션이 상한을 다 쓰지 않는다 (ADR-0050)
    picked.sort(reverse=True)
    if baseline:
        return [p for _, p in picked if _ < state["since"]]
    return [p for _, p in picked[:BATCH]]


def lock_active() -> bool:
    try:
        return time.time() - os.path.getmtime(lesson_path("judge.lock")) < LOCK_STALE_SECONDS
    except OSError:
        return False


def acquire_lock() -> bool:
    """판정 · 승인이 같은 파일을 동시에 고치지 않게 잡는다. 만들기와 확인을 한 번에 한다."""
    path = lesson_path("judge.lock")
    if os.path.exists(path) and not lock_active():
        try:
            os.remove(path)
        except OSError:
            pass
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    except FileExistsError:
        return False
    os.write(fd, str(os.getpid()).encode())
    os.close(fd)
    return True


def release_lock() -> None:
    try:
        os.remove(lesson_path("judge.lock"))
    except OSError:
        pass


def cmd_spawn() -> None:
    if os.environ.get("OPS_AGENT_LESSONS_JUDGE") or os.environ.get("OPS_AGENT_LESSONS_DISABLE") == "1":
        return
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        data = {}
    session_id = data.get("session_id") or ""
    first = not os.path.exists(lesson_path("state.json"))
    state = load_state()
    if first:
        # why: 설치 시점(since)을 지금 저장하지 않으면 매 실행마다 「지금」이 되어 판정이 영영 시작되지 않는다
        save_state(state)
    now = time.time()
    close_stale()
    targets = select_targets(state, session_id, now)
    # why: 수집은 판정 대상이 없어도 돈다. 판정 상한 · 대상 유무가 수집을 막으면 세션 기록이 빠진다 (ADR-0050)
    if not lock_active():
        # why: worker 의 수집은 모델을 부르지 않아 금방 끝난다. 띄운 뒤 저장하면 worker 가 남긴 수집 표시를 덮는다
        state["last_scan"] = now
        save_state(state)
        log = open(lesson_path("judge.log"), "a", encoding="utf-8")
        env = dict(os.environ)
        env["OPS_AGENT_LESSONS_JUDGE"] = "1"
        env["OPS_AGENT_LESSONS_SESSION"] = session_id
        subprocess.Popen(
            [sys.executable, os.path.abspath(__file__), "worker", *targets],
            start_new_session=True, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env,
        )
    else:
        start_estimate()
    pending = pending_count()
    last = state.get("last_approval")
    # why: 첫 승인 전에는 설치 시점부터 기한을 센다. 비어 있다고 바로 기한 경과로 치면 설치 첫 주에 매 세션 고지가 뜬다
    stale = (time.time() - state["since"]) / 86400 > NOTICE_DAYS if last is None else days_since(last) > NOTICE_DAYS
    if pending >= 1 and stale:
        print(json.dumps({"systemMessage": f"레슨런 승인 대기 {pending}건 · 정리: /learn"}, ensure_ascii=False))


# --- worker ---

def log_line(text: str) -> None:
    with open(lesson_path("judge.log"), "a", encoding="utf-8") as f:
        f.write(f"{now_iso()} {text}\n")


def parse_verdict(stdout: str) -> tuple[dict, float, dict]:
    outer = json.loads(stdout)
    cost = float(outer.get("total_cost_usd") or outer.get("cost_usd") or 0)
    # why: 달러만 남기면 판정 비용을 토큰으로 볼 수 없다. 같은 결과의 토큰을 함께 남긴다 (#1242)
    raw = outer.get("usage") if isinstance(outer.get("usage"), dict) else {}
    usage = {k: raw[k] for k in USAGE_KEYS if isinstance(raw.get(k), (int, float))}
    body = outer.get("result", outer) if isinstance(outer, dict) else outer
    if isinstance(body, str):
        start, end = body.find("{"), body.rfind("}")
        body = json.loads(body[start:end + 1])
    if not isinstance(body, dict) or not isinstance(body.get("corrections"), list):
        raise ValueError("corrections 없음")
    return body, cost, usage


def judge(text: str) -> tuple[dict, float, dict]:
    claude = os.environ.get("OPS_AGENT_LESSONS_CLAUDE") or "claude"
    proc = subprocess.run(
        [claude, "-p", "--model", "sonnet", "--output-format", "json", *JUDGE_ISOLATION],
        input=PROMPT + text, capture_output=True, text=True, timeout=JUDGE_TIMEOUT,
        cwd=work_dir(),
    )
    if proc.returncode != 0:
        raise RuntimeError(f"claude 종료 코드 {proc.returncode}: {proc.stderr[-200:]}")
    return parse_verdict(proc.stdout)


def judge_one(path: str, state: dict) -> None:
    mtime = os.path.getmtime(path)
    items = extract(path)
    # why: 입력 상한으로 잘린 뒤쪽은 판정이 보지 못한다. 분모도 잘린 범위 안의 답만 센다
    text = render(items)[:INPUT_CAP]
    answers = sum(1 for label, _ in items if label != "USER" and f"\n{label}: " in "\n" + text)
    # why: 경로 기준선은 지난 세션을 한 번 다시 보는 일이라, 평소 판정의 공용 상태(판정한 세션 · 실패 횟수)를 바꾸지 않는다
    path_baseline = bool(os.environ.get("OPS_AGENT_LESSONS_PATH_BASELINE"))
    if answers == 0:
        if not path_baseline:
            state["judged"][path] = mtime
        return
    try:
        verdict, cost, usage = judge(text)
    except Exception as e:  # noqa: BLE001 판정 실패는 로그로 남기고 다음에 다시 한다
        if path_baseline:
            log_line(f"경로 기준선 판정 실패 {path}: {e}")
            return
        fails = state["fails"].get(path, 0) + 1
        state["fails"][path] = fails
        log_line(f"판정 실패 {fails}/{MAX_FAILS} {path}: {e}")
        if fails >= MAX_FAILS:
            state["judged"][path] = mtime
            log_line(f"skip {path}")
        return
    corrections = [
        {k: c.get(k, "") for k in ("answer", "cause", "admit", "why", "asset_hint", "asset_term")}
        for c in verdict["corrections"] if isinstance(c, dict)
    ]
    if path_baseline:
        record_path_baseline(path, mtime, answers, corrections, state)
        return
    # why: 쉬었다 이어 쓴 세션은 다시 판정된다. 이전 줄을 남기면 답 수 · 교정 · 승인 대기가 두 번 센다
    out = lesson_path("judgments.jsonl")
    old = read_jsonl(out)
    prev = next((r for r in reversed(old) if r.get("transcript") == path), None)
    rows = [r for r in old if r.get("transcript") != path]
    # why: 이어 쓴 세션을 다시 판정해도 이미 승인한 교정을 다시 올리지 않고, 기간은 처음 판정한 시점의 세션 시각으로 고정한다
    # why: 기각 · 만료로 닫힌 세션도 검토가 끝난 것이다. reviewed 만 보면 그 세션을 다시 판정할 때 이전 교정이 후보로 되살아난다
    closed = bool(prev) and prev.get("status") != "pending"
    seen = {c.get("answer") for c in prev.get("corrections", [])} if closed else set()
    # why: 승인 묶음은 후보 단위로 닫는다. 대기 중에 다시 판정해도 이미 본 후보를 다시 올리지 않는다 (#1209)
    reviewed_before = {c.get("answer") for c in prev.get("corrections", []) if c.get("reviewed")} if prev else set()
    for c in corrections:
        if c.get("answer") in reviewed_before:
            c["reviewed"] = True
    status = "pending" if any(c.get("answer") not in seen for c in corrections) or not closed else prev.get("status", "reviewed")
    first_mtime = (prev.get("first_mtime") or prev.get("mtime")) if prev else mtime
    baseline = bool(os.environ.get("OPS_AGENT_LESSONS_BASELINE"))
    if status == "pending" and not has_candidate(corrections, seen):
        status = "rejected"
    if baseline:
        status = "reviewed"
    # why: 다시 판정하면 이전 행이 지워져 그 판정의 비용도 사라진다. 실행마다의 비용을 이어 붙여 사용량 역산이 빠짐없이 센다 (#1242)
    runs = (prev.get("judge_runs") or [{"ts": prev.get("ts"), "cost_usd": prev.get("cost_usd"), "usage": prev.get("usage")}]) if prev else []
    runs = runs + [{"ts": now_iso(), "cost_usd": cost, "usage": usage}]
    rows.append({
        "ts": now_iso(),
        "transcript": path,
        "project": os.path.basename(os.path.dirname(path)),
        "session": os.path.splitext(os.path.basename(path))[0],
        "mtime": mtime,
        "first_mtime": first_mtime,
        "answers": answers,
        "model_answers": verdict.get("answers"),
        "corrections": corrections,
        "cost_usd": cost,
        "usage": usage,
        "judge_runs": runs,
        "status": status,
        "baseline": baseline,
        "taxonomy": TAXONOMY,
        "input": INPUT,
    })
    rewrite_jsonl(out, rows)
    state["judged"][path] = mtime
    state["fails"].pop(path, None)
    if os.environ.get("OPS_AGENT_LESSONS_BASELINE") and not state.get("baseline_at"):
        state["baseline_at"] = today()


def has_candidate(corrections: list[dict], seen: set) -> bool:
    """사람에게 올릴 교정이 있는가. 판정 전 행(admit 없음)은 후보로 둔다. 확인 없이 닫지 않는다."""
    return any(c.get("answer") not in seen and c.get("admit") != "none" and not c.get("reviewed") for c in corrections)


def close_stale() -> None:
    """올릴 것이 없는 대기를 닫는다. 교정이 없거나 모두 등재 조건 없음이면 기각, 기한이 지나면 만료.

    판정이 잠금을 쥐고 있으면 이번에는 건너뛴다. 다음 세션 시작이나 보고에서 다시 닫는다.
    """
    if not acquire_lock():
        return
    try:
        path = lesson_path("judgments.jsonl")
        rows = read_jsonl(path)
        cutoff = time.time() - EXPIRE_DAYS * 86400
        changed = False
        # why: 세션 시각으로 세면 판정 상한에 밀려 늦게 판정한 세션이 판정 즉시 만료된다. 판정 시각부터 센다 (ADR-0050)
        for r in rows:
            if r.get("status") != "pending":
                continue
            if not has_candidate(r.get("corrections", []), set()):
                r["status"] = "rejected"
                changed = True
            # why: 판정 행은 늘 ts 를 남긴다. ts 없는 행은 손으로 고친 행이라 기점을 지어내지 않고 만료에서 뺀다
            elif r.get("ts") and parse_ts(r["ts"]).timestamp() < cutoff:
                r["status"] = "expired"
                changed = True
        if changed:
            rewrite_jsonl(path, rows)
    finally:
        release_lock()


def record_path_baseline(path: str, mtime: float, answers: int, corrections: list[dict], state: dict) -> None:
    """경로 기준선 한 세션. 기존 판정 행은 덮지 않고 경로 교정 수만 path-baseline.jsonl 에 남긴다.
    why: 판정 행을 새 판정으로 덮으면 원인 둘 시절의 내용 · 수준 기준선과 승인 상태까지 바뀐다 (ADR-0043 결정 3)"""
    prev = next((r for r in reversed(read_jsonl(lesson_path("judgments.jsonl"))) if r.get("transcript") == path), None)
    out = lesson_path("path-baseline.jsonl")
    rows = [r for r in read_jsonl(out) if r.get("transcript") != path]
    rows.append({
        "ts": now_iso(),
        "transcript": path,
        "session": os.path.splitext(os.path.basename(path))[0],
        "first_mtime": (prev.get("first_mtime") or prev.get("mtime")) if prev else mtime,
        "answers": answers,
        "taxonomy": TAXONOMY,
        "input": INPUT,
        "corrections": [c for c in corrections if c.get("cause") == "path"],
    })
    rewrite_jsonl(out, rows)
    if not state.get("path_baseline_at"):
        state["path_baseline_at"] = today()


def judged_today() -> int:
    day = today()
    # 기준선 판정은 하루 상한과 따로 센다. 경로 기준선은 판정 기록에 쌓이지 않는다 (path-baseline.jsonl)
    return sum(1 for r in read_jsonl(lesson_path("judgments.jsonl"))
               if not r.get("baseline")
               and parse_ts(r["ts"]).astimezone().date().isoformat() == day)


def cmd_baseline(args: list[str]) -> None:
    """기준선 1회: 설치 이전(since 전) 지난 WINDOW_DAYS 일 세션에서 표본을 판정해 기준선으로 둔다.
    why: 기준선을 미래에 쌓으려고 변경 머지를 미루면 이슈가 레거시가 된다. 지난 기록은 파일로 남아 있다"""
    n = option(args, "--sample", 20)
    if "--path" in args:
        cmd_path_baseline(n)
        return
    state = load_state()
    # why: 기준선은 한 번이다. 다시 돌리면 부를 때마다 표본 20개 비용이 든다
    if state.get("baseline_at"):
        print(f"기준선은 {state['baseline_at']} 에 이미 만들었다. 다시 만들지 않는다")
        return
    if lock_active():
        print("판정이 진행 중이다. 끝난 뒤 다시 실행한다")
        return
    targets = select_targets(state, "", time.time(), baseline=True)
    picks = random.sample(targets, min(n, len(targets)))
    if not picks:
        print("기준선 표본 없음: 설치 이전 지난 14일 세션 기록이 없다")
        return
    log = open(lesson_path("judge.log"), "a", encoding="utf-8")
    env = dict(os.environ)
    env["OPS_AGENT_LESSONS_JUDGE"] = "1"
    env["OPS_AGENT_LESSONS_BASELINE"] = "1"
    subprocess.Popen(
        [sys.executable, os.path.abspath(__file__), "worker", *picks],
        start_new_session=True, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env,
    )
    print(f"기준선 판정 {len(picks)}세션을 뒤에서 시작했다. 끝나면 report --split <시작일> 로 비교한다")
    # 완료 표시(baseline_at)는 worker 가 기준선 행을 처음 쌓을 때 남긴다. 판정이 모두 실패하면 다시 실행할 수 있다


def cmd_path_baseline(n: int) -> None:
    """경로 원인 기준선 1회 (ADR-0043 결정 3, ADR-0037 결정 5 의 예외).
    why: 원인 둘 시절의 판정에는 「경로」가 없어 경로 원인의 시작 전 구간이 비어 있다. 그 시절에 판정한 세션 중
    기록이 남은 것을 새 갈래로 다시 판정한다. 설치 이전 표본은 이미 판정 기간 밖이라 쓰지 않는다"""
    state = load_state()
    if state.get("path_baseline_at"):
        print(f"경로 기준선은 {state['path_baseline_at']} 에 이미 만들었다. 다시 만들지 않는다")
        return
    if lock_active():
        print("판정이 진행 중이다. 끝난 뒤 다시 실행한다")
        return
    rows = latest_per_transcript(read_jsonl(lesson_path("judgments.jsonl")))
    targets = [r["transcript"] for r in rows
               if r.get("taxonomy", 1) < TAXONOMY and r.get("transcript") and os.path.exists(r["transcript"])]
    picks = random.sample(targets, min(n, len(targets)))
    if not picks:
        print("경로 기준선 표본 없음: 원인 둘 시절에 판정한 세션 기록이 남아 있지 않다")
        return
    log = open(lesson_path("judge.log"), "a", encoding="utf-8")
    env = dict(os.environ)
    env["OPS_AGENT_LESSONS_JUDGE"] = "1"
    env["OPS_AGENT_LESSONS_PATH_BASELINE"] = "1"
    subprocess.Popen(
        [sys.executable, os.path.abspath(__file__), "worker", *picks],
        start_new_session=True, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env,
    )
    print(f"경로 기준선 판정 {len(picks)}세션을 뒤에서 시작했다. 끝나면 report --split <시작일> 의 원인 경로 행으로 비교한다")


def collect(state: dict, session_id: str, now: float) -> int:
    """지난 수집 뒤 새로 끝난 메인 세션을 상한 없이 한 줄씩 남긴다. 모델을 부르지 않는다 (ADR-0050).
    답 본문은 담지 않는다. 판정 재료는 트랜스크립트가 남아 있는 동안 판정이 읽는다."""
    collected = state.setdefault("collected", {})
    out = os.path.join(metrics_dir(), f"{COLLECT_PREFIX}{now_iso()[:7]}.jsonl")
    count = 0
    for mtime, path in sorted(ended_sessions(session_id, now)):
        # why: 이어 쓴 세션은 수정 시각이 바뀌어 다시 한 줄을 쓴다. 이어 쓴 뒤의 발화도 빠짐없이 모은다.
        # 수집 세션 수는 보고가 트랜스크립트로 중복을 뺀다 (판정의 judged[path] == mtime 과 같은 비교)
        if collected.get(path) == mtime or mtime < state["since"]:
            continue
        if is_judge_transcript(path):
            collected[path] = mtime
            continue
        items = extract(path)
        os.makedirs(metrics_dir(), exist_ok=True)
        append_jsonl(out, {
            "ts": now_iso(),
            "session": os.path.splitext(os.path.basename(path))[0],
            "project": os.path.basename(os.path.dirname(path)),
            "transcript": path,
            "mtime": mtime,
            "answers": count_answers(items),
            "users": [text for label, text in items if label == "USER"],
        })
        collected[path] = mtime
        count += 1
    return count


def cmd_worker(paths: list[str]) -> None:
    if not acquire_lock():
        return
    try:
        backfill = os.environ.get("OPS_AGENT_LESSONS_BASELINE") or os.environ.get("OPS_AGENT_LESSONS_PATH_BASELINE")
        if not backfill:
            state = load_state()
            try:
                collect(state, os.environ.get("OPS_AGENT_LESSONS_SESSION") or "", time.time())
            except Exception as e:  # noqa: BLE001 수집 실패가 판정을 막지 않는다. 남긴 표시까지는 저장한다
                log_line(f"수집 오류: {e}")
            save_state(state)
        for path in paths:
            if not backfill and judged_today() >= DAILY_MAX:
                log_line(f"하루 상한 {DAILY_MAX}건 도달, 나머지는 다음 실행으로")
                break
            # why: 기준선처럼 길게 돌면 잠금이 낡은 것으로 지워져 판정이 겹칠 수 있다. 건마다 갱신한다
            try:
                os.utime(lesson_path("judge.lock"), None)
            except OSError:
                pass
            state = load_state()
            try:
                judge_one(path, state)
            except Exception as e:  # noqa: BLE001
                log_line(f"오류 {path}: {e}")
            save_state(state)
    finally:
        release_lock()
    start_estimate()


def start_estimate() -> None:
    """사용량 역산을 뒤로 떼어 돌린다. 모델을 부르지 않고 기록만 읽는다 (#1242).
    판정이 있으면 판정 뒤에, 없으면 세션 시작 때 돈다. 스크립트가 없거나 실패해도 판정과 무관하다."""
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "usage-log.py")
    if not os.path.exists(script):
        return
    try:
        subprocess.Popen([sys.executable, script, "estimate", "--write"], start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


# --- report / samples / approve ---

def parse_ts(text: str) -> datetime.datetime:
    return datetime.datetime.fromisoformat(text)


def option(args: list[str], name: str, default: int) -> int:
    if name in args:
        return int(args[args.index(name) + 1])
    return default


def session_time(r: dict) -> float:
    """세션이 일어난 시각. 판정 시각(ts)이 아니라 트랜스크립트 수정 시각으로 기간을 나눈다."""
    return float(r.get("first_mtime") or r.get("mtime") or parse_ts(r["ts"]).timestamp())


def accuracy(rows: list[dict], cause: str = "") -> str:
    answers = sum(r.get("answers", 0) for r in rows)
    wrong = sum(1 for r in rows for c in r.get("corrections", []) if not cause or c.get("cause") == cause)
    return f"{(1 - wrong / answers) * 100:.1f}% ({len(rows)}세션 · 답 {answers})" if answers else "-"


def same_input(rows: list[dict], base: list[dict] | None = None) -> tuple[list[dict], list[dict], str]:
    """가장 새 입력 판의 행만 남긴다. 뺀 세션이 있으면 알림 문구를 돌려준다.
    why: 입력 판이 바뀌면 교정 수가 대책이 아니라 입력 때문에 달라진다 (#1237)"""
    base = base or []
    newest = max([r.get("input", 1) for r in rows + base] or [1])
    dropped = {r.get("transcript") for r in rows + base if r.get("input", 1) != newest}
    keep = lambda rs: [r for r in rs if r.get("input", 1) == newest]  # noqa: E731
    note = f"입력 판이 달라 뺀 세션 {len(dropped)} (입력 판 {newest} 행끼리만 비교한다)" if dropped else ""
    return keep(rows), keep(base), note


def cmd_split(rows: list[dict], start: str) -> None:
    """시범 시작일 전(기준선)과 뒤의 정답률을 원인별로 나란히 낸다."""
    t = datetime.datetime.fromisoformat(start).timestamp()
    rows, base, note = same_input(rows, read_jsonl(lesson_path("path-baseline.jsonl")))
    before = [r for r in rows if session_time(r) < t]
    after = [r for r in rows if session_time(r) >= t]
    print(f"## 기준선 비교 (시작일 {start})\n")
    if note:
        print(f"{note}\n")
    print("| 구분 | 기준선 (전) | 시범 (뒤) |\n|---|---|---|")
    # why: 전체(교정 수)는 원인 갈래와 무관하다. 내용 · 수준은 판 2 가 경로를 먼저 갈라 판 1 과 뜻이 달라, 같은 판끼리만 비교한다
    print(f"| 전체 | {accuracy(before)} | {accuracy(after)} |")
    kinds = {r.get("taxonomy", 1) for r in before + after}
    for name, cause in (("원인 내용", "content"), ("원인 수준", "level")):
        if len(kinds) > 1:
            print(f"| {name} | 비교 불가 (판이 섞임: {', '.join(str(k) for k in sorted(kinds))}) | {accuracy(after, cause)} |")
        else:
            print(f"| {name} | {accuracy(before, cause)} | {accuracy(after, cause)} |")
    # why: 원인 둘 시절(판 1) 행은 경로를 분류하지 않았다. 섞으면 경로 교정이 없던 것처럼 정답률이 높게 나온다.
    # 경로 기준선(path-baseline.jsonl)은 판 1 세션을 다시 판정한 경로 수다. 판 2 판정 행이 있는 세션은 그 행을 쓴다
    before2 = [r for r in before if r.get("taxonomy", 1) >= TAXONOMY]
    have = {r.get("transcript") for r in rows if r.get("taxonomy", 1) >= TAXONOMY}
    before2 += [r for r in latest_per_transcript(base)
                if r.get("transcript") not in have and session_time(r) < t]
    after2 = [r for r in after if r.get("taxonomy", 1) >= TAXONOMY]
    if not before2:
        print(f"| 원인 경로 | 비교 불가 (경로 기준선 없음: baseline --path 를 한 번 실행) | {accuracy(after2, 'path')} |")
    else:
        print(f"| 원인 경로 | {accuracy(before2, 'path')} | {accuracy(after2, 'path')} |")


def cmd_report(args: list[str]) -> None:
    close_stale()
    rows = latest_per_transcript(read_jsonl(lesson_path("judgments.jsonl")))
    if "--split" in args:
        cmd_split(rows, args[args.index("--split") + 1])
        return
    if "--sessions-from" in args:
        cmd_sessions_from(rows, args[args.index("--sessions-from") + 1], args)
        return
    days = option(args, "--days", 7)
    cutoff = time.time() - days * 86400
    recent = [r for r in rows if session_time(r) >= cutoff]
    samples = read_jsonl(lesson_path("samples.jsonl"))
    answers = sum(r.get("answers", 0) for r in recent)
    corrections = [c for r in recent for c in r.get("corrections", [])]
    rate = f"{(1 - len(corrections) / answers) * 100:.1f}%" if answers else "-"
    by_cause = {k: sum(1 for c in corrections if c.get("cause") == k) for k in CAUSES}
    pending = sum(1 for r in rows if r.get("status") == "pending")
    print(f"## 레슨런 판정 보고 (최근 {days}일)\n")
    print(f"대리 지표 (사람 표본 {len(samples)}/{SAMPLE_GOAL}): 기계 판정 집계다. 표본 일치도와 섞지 않는다.\n")
    print("| 항목 | 값 |\n|---|---|")
    print(f"| 수집 세션 수 | {collected_count(cutoff)} |")
    print(f"| 세션 수 | {len(recent)} |")
    print(f"| 답 수 | {answers} |")
    print(f"| 교정 수 | {len(corrections)} |")
    print(f"| 정답률 | {rate} |")
    print(f"| 원인 내용 | {by_cause['content']} |")
    print(f"| 원인 수준 | {by_cause['level']} |")
    print(f"| 원인 경로 | {by_cause['path']} |")
    print(f"| 승인 대기 | {pending}건 |")
    print(f"| 승인 대기 후보 | {sum(len(open_candidates(r)) for r in rows if r.get('status') == 'pending')}개 |")
    print(f"| 자동 기각 | {sum(1 for r in rows if r.get('status') == 'rejected')}건 |")
    print(f"| 기한 만료 | {sum(1 for r in rows if r.get('status') == 'expired')}건 |")
    base = [r for r in rows if r.get("baseline")]
    print(f"| 기준선 | {len(base)}세션{'' if base else ' (없음: baseline 을 한 번 실행)'} |")
    # why: 자산 무시는 기간과 무관하게 같은 자산에서 2회면 후보다
    hints = asset_counts(rows)
    dates = terms_dates()
    if hints:
        print("\n자산이 있었는데 틀린 답 (2회 이상은 도구 경계 로드 구조 수정 후보)\n")
        print("| 자산 | 횟수 | 후보 |\n|---|---|---|")
        for h, n in sorted(hints.items(), key=lambda x: -x[1]):
            print(f"| {h} | {n} | {'예' if n >= 2 else ''} |")
    if samples:
        agree = sum(1 for s in samples if s.get("human") == s.get("machine"))
        ratio = agree / len(samples)
        verdict = "" if len(samples) < SAMPLE_GOAL else (" · 기준 충족" if ratio >= AGREEMENT_MIN else " · 기준 미달: 사람 표본 주기 점검으로 전환")
        print(f"\n표본 일치도: {agree}/{len(samples)} ({ratio * 100:.0f}%, 기준 {AGREEMENT_MIN * 100:.0f}%){verdict}")
    waiting = batch_candidates(rows)
    save_shown_batch(waiting)
    if waiting:
        print(f"\n이번 승인 묶음 (후보 {len(waiting)}개, approve 가 이 후보만 닫는다)\n")
        for r, c in waiting:
            hint = (c.get("asset_hint") or "").strip()
            recur = " · 재발" if hints.get(asset_key(r, c, dates), 0) >= 2 else ""
            print(f"- {r['transcript']} {c.get('answer', '')} · 원인 {c.get('cause', '')} · 등재 조건 {c.get('admit') or '미판정'}"
                  f" · {c.get('why', '')}{' · 자산 ' + hint if hint else ''}{recur}")


def collected_count(cutoff: float) -> int:
    """기간 안에 끝난 수집 세션 수. 정답률 분모는 판정한 세션 기준 그대로다 (ADR-0050)."""
    seen = set()
    for path in glob.glob(os.path.join(metrics_dir(), f"{COLLECT_PREFIX}*.jsonl")):
        for r in read_jsonl(path):
            if float(r.get("mtime") or 0) >= cutoff:
                seen.add(r.get("transcript"))
    return len(seen)


def cmd_sessions_from(rows: list[dict], source: str, args: list[str]) -> None:
    """지표 파일(문구 감지 등)에 세션 식별자가 남은 세션의 정답률을 나머지와 나란히 낸다.
    why: 문구 감지 지표는 발동 수만 센다. 발동한 세션의 결과가 나았는지는 이 비교로 본다"""
    sessions, missing = set(), 0
    for r in read_jsonl(source):
        if r.get("session"):
            sessions.add(str(r["session"]))
        else:
            missing += 1
    if "--days" in args:
        cutoff = time.time() - option(args, "--days", 7) * 86400
        rows = [r for r in rows if session_time(r) >= cutoff]
    rows, _, note = same_input(rows)
    inside = [r for r in rows if r.get("session") in sessions]
    rest = [r for r in rows if r.get("session") not in sessions]
    print(f"## 세션 집합 정답률 ({os.path.basename(source)})\n")
    print("| 구분 | 정답률 |\n|---|---|")
    print(f"| 세션 집합 | {accuracy(inside)} |")
    print(f"| 나머지 | {accuracy(rest)} |")
    if missing:
        print(f"\n세션 식별자 없는 줄 {missing}: 식별자를 남기기 전 기록이라 어느 쪽에도 넣지 않았다")
    if note:
        print(f"\n{note}")


def latest_per_transcript(rows: list[dict]) -> list[dict]:
    last: dict[str, dict] = {}
    for r in rows:
        last[r.get("transcript", "")] = r
    return list(last.values())


def machine_label(row: dict, answer: str) -> str:
    for c in row.get("corrections", []):
        if c.get("answer") == answer:
            return c.get("cause", "content")
    return "correct"


def excerpt(items: list[tuple[str, str]], label: str) -> tuple[str, str, str]:
    for i, (lab, text) in enumerate(items):
        if lab == label:
            prev = next((t for l, t in reversed(items[:i]) if l == "USER"), "")
            nxt = next((t for l, t in items[i + 1:] if l == "USER"), "")
            return prev, text, nxt
    return "", "", ""


def cmd_samples(args: list[str]) -> None:
    n = option(args, "--n", 5)
    rows = read_jsonl(lesson_path("judgments.jsonl"))[-50:]
    plain, flagged = [], []
    for r in rows:
        marked = {c.get("answer") for c in r.get("corrections", [])}
        for i in range(1, r.get("answers", 0) + 1):
            (flagged if f"A{i}" in marked else plain).append((r, f"A{i}"))
    want_flagged = min(len(flagged), max(1, n // 5)) if n > 1 else 0
    picks = random.sample(plain, min(len(plain), n - want_flagged)) + random.sample(flagged, want_flagged)
    for r, label in picks:
        prev, answer, nxt = excerpt(extract(r["transcript"]), label)
        print(f"### {r['transcript']} {label}\n직전 사용자: {prev[:300]}\n답: {answer[:500]}\n다음 사용자: {nxt[:300]}")
        print(f"기록: sample-record {r['transcript']} {label} <correct|content|level|path>\n")


def cmd_sample_record(args: list[str]) -> None:
    transcript, answer, human = args[:3]
    if human not in ("correct", *CAUSES):
        raise SystemExit("판정은 correct|content|level|path 중 하나")
    rows = [r for r in read_jsonl(lesson_path("judgments.jsonl")) if r.get("transcript") == transcript]
    if not rows:
        raise SystemExit("판정 기록에 없는 트랜스크립트")
    append_jsonl(lesson_path("samples.jsonl"), {
        "ts": now_iso(), "transcript": transcript, "answer": answer,
        "human": human, "machine": machine_label(rows[-1], answer),
    })


def cmd_approve() -> None:
    """report 가 마지막으로 보인 승인 묶음만 닫는다. 보이지 않은 후보는 남긴다.
    세션은 남은 후보가 없을 때 검토 완료가 된다 (#1209)
    why: 실행 시점에 묶음을 다시 계산하면, 두 번째 호출이 판정하지 않은 다음 묶음을 닫는다 (#1352).
    닫은 뒤 목록을 지워 같은 묶음에 다시 불러도 아무것도 닫지 않는다"""
    if not acquire_lock():
        raise SystemExit("판정이 진행 중이다. 잠시 뒤 다시 실행한다")
    try:
        try:
            with open(lesson_path("batch.json"), encoding="utf-8") as f:
                shown = {tuple(k) for k in json.load(f)}
        except (OSError, ValueError):
            shown = set()
        if not shown:
            print("닫을 승인 묶음이 없다. report 로 묶음을 보인 뒤 approve 한다")
            return
        path = lesson_path("judgments.jsonl")
        rows = latest_per_transcript(read_jsonl(path))
        closed = 0
        for r in rows:
            if r.get("status") != "pending":
                continue
            for c in open_candidates(r):
                if tuple(candidate_key(r, c)) in shown:
                    c["reviewed"] = True
                    closed += 1
        for r in rows:
            if r.get("status") == "pending" and not open_candidates(r):
                r["status"] = "reviewed"
        rewrite_jsonl(path, rows)
        state = load_state()
        state["last_approval"] = today()
        save_state(state)
        os.remove(lesson_path("batch.json"))
        print(f"승인 묶음 후보 {closed}개를 닫았다")
    finally:
        release_lock()


def cmd_wrap() -> None:
    """세션 마무리 훅이 부른다. 올릴 대기가 있을 때만 승인 묶음 안내 한 줄을 낸다 (ADR-0047)."""
    close_stale()
    pending = pending_count()
    cands = pending_candidate_count()
    if pending:
        print(f"레슨 승인 대기 {pending}건 · 후보 {cands}개: 판결 전에 /learn 으로 승인 묶음 후보 {min(cands, APPROVE_BATCH)}개만 연다. "
              f"3분 상한이고, 남은 건은 다음 마무리로 넘긴다. 판정 뒤 {EXPIRE_DAYS}일이 지난 대기는 만료로 닫힌다.")


def main(argv: list[str]) -> int:
    cmd, args = (argv[1] if len(argv) > 1 else ""), argv[2:]
    if cmd == "spawn":
        try:
            cmd_spawn()
        except Exception:  # noqa: BLE001 세션 시작을 막지 않는다
            pass
        return 0
    handlers = {
        "worker": lambda: cmd_worker(args),
        "report": lambda: cmd_report(args),
        "samples": lambda: cmd_samples(args),
        "sample-record": lambda: cmd_sample_record(args),
        "approve": cmd_approve,
        "wrap": cmd_wrap,
        "baseline": lambda: cmd_baseline(args),
    }
    if cmd not in handlers:
        print(__doc__)
        return 2
    handlers[cmd]()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
