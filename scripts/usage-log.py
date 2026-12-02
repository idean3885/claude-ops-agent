#!/usr/bin/env python3
"""모델 사용량을 쓰는 작업의 비용을 한도 대비 % · 토큰 · 달러로 모으고 역산한다 (#1242).
사용률은 상태줄에서, 달러 · 토큰은 트랜스크립트에서 받는다 (#1326).

    usage-log.py record                    상태줄 래퍼가 부른다. stdin 은 상태줄 입력. 세션의 값이 바뀌었을 때만 한 줄 덧붙인다
    usage-log.py mark <작업> <start|end>     대화형 작업 구간 표지. 세션은 CLAUDE_CODE_SESSION_ID
    usage-log.py estimate [--write]        윈도우별 역산을 낸다. --write 면 metrics/usage-estimate.md 에 쓴다
    usage-log.py install                   상태줄 명령을 래퍼로 감싼다. 이미 감쌌으면 그대로 둔다
    usage-log.py uninstall                 감싸기 전 상태줄로 되돌린다

설계 원천은 docs/hooks-config.md 「사용량 지표」와 docs/working-principles.md 「메트릭 수집은 자기 비용을 함께 수집한다」.
모델을 부르지 않는다. record 는 어떤 실패에서도 조용히 끝난다.
"""

from __future__ import annotations

import datetime
import glob
import json
import os
import re
import statistics
import sys
import time

WRAPPER_NAME = "usage-statusline.sh"
WRAPPER_COMMAND = 'bash "$HOME/.claude/ops-agent/current/scripts/usage-statusline.sh"'
SESSION_PATTERN = re.compile(r"[A-Za-z0-9_-]{1,128}")
LAST_KEEP_DAYS = 14      # 세션별 마지막 값 캐시를 지우는 나이. 이보다 오래 쉰 세션은 다시 첫 줄부터 센다
WINDOWS = (("five_hour", "5시간"), ("seven_day", "주간"))
KEEP_RATIO = (0.80, 1.25)  # % 환산을 유지하는 주간 예측 대 실측 비율 (#1326)
JUDGE_TOKEN_KEYS = ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")


def ops_dir() -> str:
    return os.path.join(os.path.expanduser("~"), ".claude", "ops-agent")


def ops_path(*parts: str) -> str:
    return os.path.join(ops_dir(), *parts)


def settings_path() -> str:
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    return os.path.join(base, "settings.json")


def now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def read_jsonl(path: str) -> list[dict]:
    rows = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if isinstance(row, dict):
                    rows.append(row)
    except OSError:
        pass
    return rows


def append_jsonl(path: str, row: dict) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def write_atomic(path: str, text: str) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


# --- record ---

def snapshot(data: dict) -> dict:
    """상태줄 입력에서 남길 값. 사용 한도 값은 받은 모양 그대로 둔다 (다른 윈도우 · 모델별 한도 포함)."""
    cost = data.get("cost") if isinstance(data.get("cost"), dict) else {}
    model = data.get("model") if isinstance(data.get("model"), dict) else {}
    row = {
        "model": model.get("id"),
        "cost_usd": cost.get("total_cost_usd"),
        "rate_limits": data.get("rate_limits"),
    }
    for key, value in data.items():
        if key != "rate_limits" and ("model_scoped" in key or key.endswith("rate_limits")):
            row[key] = value
    return row


def cmd_record() -> None:
    data = json.loads(sys.stdin.read())
    session = str(data.get("session_id") or "")
    if not SESSION_PATTERN.fullmatch(session):
        return
    row = snapshot(data)
    key = json.dumps(row, sort_keys=True, ensure_ascii=False)
    last = ops_path(".cache", "usage-last", f"{session}.json")
    try:
        with open(last, encoding="utf-8") as f:
            if f.read() == key:
                return
    except OSError:
        pass
    append_jsonl(ops_path("metrics", "usage-statusline.jsonl"), {"ts": now_iso(), "session": session, **row})
    write_atomic(last, key)


# --- mark ---

def cmd_mark(args: list[str]) -> int:
    if len(args) != 2 or args[1] not in ("start", "end"):
        print("사용법: usage-log.py mark <작업> <start|end>", file=sys.stderr)
        return 2
    session = os.environ.get("CLAUDE_CODE_SESSION_ID", "")
    if not session:
        print("세션 식별자(CLAUDE_CODE_SESSION_ID)가 없어 구간을 남기지 않았다", file=sys.stderr)
        return 0
    append_jsonl(ops_path("metrics", "usage-marks.jsonl"),
                 {"ts": now_iso(), "session": session, "task": args[0], "edge": args[1]})
    return 0


# --- estimate ---

def epoch(ts) -> float | None:
    try:
        return datetime.datetime.fromisoformat(str(ts)).timestamp()
    except ValueError:
        return None


def number(value) -> float:
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else 0.0


def window_of(row: dict, name: str) -> tuple[int | None, float | None]:
    limits = row.get("rate_limits") if isinstance(row.get("rate_limits"), dict) else {}
    w = limits.get(name) if isinstance(limits.get(name), dict) else {}
    reset, used = w.get("resets_at"), w.get("used_percentage")
    if not isinstance(reset, (int, float)) or isinstance(reset, bool):
        return None, None
    return int(reset), (float(used) if isinstance(used, (int, float)) and not isinstance(used, bool) else None)


# --- 트랜스크립트 사용량 (#1326) ---
# 달러 · 토큰은 트랜스크립트에서 센다. 상태줄을 그리지 않는 실행 경로(외부 세션 관리 도구 등)의 대화형 세션도
# 트랜스크립트는 남기고, 상태줄 입력의 토큰 값은 세션 누적이 아니기 때문이다. 상태줄에서는 사용률만 받는다.

# 단가(달러 / 백만 토큰): 입력 · 출력 · 캐시 읽기. 원천은 Anthropic 공식 단가표다.
# 캐시 쓰기는 입력 단가의 1.25배(5분) · 2배(1시간), 빠른 모드는 전부 2배다. 앞에서부터 접두로 맞추므로 긴 이름을 먼저 둔다.
# 표에 없는 모델은 달러를 세지 않고 「단가 미등록」으로 따로 낸다.
PRICES = (
    ("claude-fable-5-2", 8.0, 40.0, 0.20), ("claude-mythos-5-2", 8.0, 40.0, 0.20),
    ("claude-fable-5-1", 10.0, 50.0, 0.25), ("claude-mythos-5-1", 10.0, 50.0, 0.25),
    ("claude-opus-5-5", 4.0, 20.0, 0.20), ("claude-opus-5", 5.0, 25.0, 0.50),
    ("claude-opus-4-8", 5.0, 25.0, 0.50), ("claude-opus-4-7", 5.0, 25.0, 0.50), ("claude-opus-4-6", 5.0, 25.0, 0.50),
    ("claude-sonnet-5-5", 2.0, 10.0, 0.10), ("claude-sonnet-5", 2.0, 10.0, 0.20), ("claude-sonnet-4-6", 3.0, 15.0, 0.30),
    ("claude-haiku-5-5", 0.10, 0.50, 0.01), ("claude-haiku-4-5", 1.0, 5.0, 0.10),
)
CACHE_KEEP_DAYS = 120    # 트랜스크립트가 지워진 뒤에도 집계를 남기는 기간. 트랜스크립트 보존 기간보다 길다
# 이벤트 = [시각, 세션, 모델, 입력, 캐시 읽기, 캐시 쓰기 5분, 캐시 쓰기 1시간, 출력, 빠른 모드, 메시지 식별자]
T, SESSION, MODEL, INPUT, READ, WRITE5, WRITE1H, OUTPUT, FAST, MESSAGE = range(10)
CACHE_VERSION = 2       # 이벤트 모양이 바뀌면 올린다. 다른 버전의 저장분은 버리고 다시 읽는다


def claude_dir() -> str:
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")


def project_dir_name(path: str) -> str:
    """Claude Code 가 작업 디렉토리를 projects 하위 디렉토리 이름으로 바꾸는 규칙. lessons-judge.py 와 같다."""
    return re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(path))


def transcript_files() -> list[str]:
    """메인 세션과 서브에이전트 트랜스크립트. 레슨런 판정 세션은 판정 기록의 비용으로 따로 세므로 뺀다."""
    base = os.path.join(claude_dir(), "projects")
    judge = project_dir_name(ops_path("lessons", "work"))
    paths = glob.glob(os.path.join(base, "*", "*.jsonl")) + glob.glob(os.path.join(base, "*", "*", "subagents", "*.jsonl"))
    return [p for p in paths if os.path.relpath(p, base).split(os.sep)[0] != judge]


def parse_transcript(path: str, since: float) -> list[list]:
    """어시스턴트 메시지마다 이벤트 하나. 같은 메시지가 여러 줄로 나뉘어 기록되므로 메시지 식별자의 마지막 줄을 쓴다."""
    found: dict[str, list] = {}
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                if '"usage"' not in line or '"assistant"' not in line:
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                m = d.get("message") if isinstance(d, dict) and d.get("type") == "assistant" else None
                usage = m.get("usage") if isinstance(m, dict) else None
                t = epoch(str(d.get("timestamp", "")).replace("Z", "+00:00"))
                # why: 오류 · 중단 자리에 Claude Code 가 넣는 메시지는 모델 이름이 <synthetic> 이고 호출이 아니다
                if not isinstance(usage, dict) or t is None or t < since or m.get("model") == "<synthetic>":
                    continue
                cc = usage.get("cache_creation") if isinstance(usage.get("cache_creation"), dict) else None
                write5 = number(cc.get("ephemeral_5m_input_tokens")) if cc else number(usage.get("cache_creation_input_tokens"))
                write1h = number(cc.get("ephemeral_1h_input_tokens")) if cc else 0.0
                key = str(m.get("id") or f"{path}#{len(found)}")
                found[key] = [
                    t, str(d.get("sessionId") or ""), str(m.get("model") or ""),
                    number(usage.get("input_tokens")), number(usage.get("cache_read_input_tokens")), write5, write1h,
                    number(usage.get("output_tokens")), usage.get("speed") == "fast", key]
    except OSError:
        return []
    return list(found.values())


def transcript_events(since: float, now: float) -> list[list]:
    """수집 시작 뒤의 이벤트. 파일마다 크기 · 수정 시각이 같으면 저장해 둔 이벤트를 쓴다.
    트랜스크립트가 지워져도 저장분은 보존 기간 동안 남겨, 지난 윈도우의 집계가 바뀌지 않게 한다."""
    cache_path = ops_path(".cache", "usage-transcripts.json")
    try:
        with open(cache_path, encoding="utf-8") as f:
            cache = json.load(f)
        if not isinstance(cache, dict) or cache.get("version") != CACHE_VERSION or not isinstance(cache.get("files"), dict):
            cache = {}
        cache = cache.get("files", {})
    except (OSError, ValueError):
        cache = {}
    changed = False
    for path in transcript_files():
        try:
            st = os.stat(path)
        except OSError:
            continue
        if st.st_mtime < since:
            continue
        entry = cache.get(path)
        if isinstance(entry, dict) and entry.get("size") == st.st_size and entry.get("mtime") == st.st_mtime:
            continue
        cache[path] = {"size": st.st_size, "mtime": st.st_mtime, "events": parse_transcript(path, since)}
        changed = True
    for path in [p for p, e in cache.items() if not isinstance(e, dict) or now - number(e.get("mtime")) > CACHE_KEEP_DAYS * 86400]:
        del cache[path]
        changed = True
    if changed:
        try:
            write_atomic(cache_path, json.dumps({"version": CACHE_VERSION, "files": cache}, ensure_ascii=False))
        except OSError:
            pass
    # why: 이어 연 세션은 이전 대화를 새 트랜스크립트에 복사한다. 같은 메시지는 파일을 가로질러 가장 이른 것 하나만 센다
    first: dict[str, list] = {}
    for entry in cache.values():
        for e in entry.get("events", []):
            if e[T] >= since and (e[MESSAGE] not in first or e[T] < first[e[MESSAGE]][T]):
                first[e[MESSAGE]] = e
    return sorted(first.values(), key=lambda e: e[T])


def price_of(model: str) -> tuple[float, float, float] | None:
    for prefix, inp, out, read in PRICES:
        if model.startswith(prefix):
            return inp, out, read
    return None


def cost_of(e: list) -> float | None:
    p = price_of(e[MODEL])
    if p is None:
        return None
    inp, out, read = p
    usd = (e[INPUT] * inp + e[READ] * read + e[WRITE5] * inp * 1.25 + e[WRITE1H] * inp * 2 + e[OUTPUT] * out) / 1e6
    return usd * 2 if e[FAST] else usd


def statusline_session_cost(rows: list[dict]) -> dict[str, float]:
    """상태줄이 낸 세션별 비용. 누적값이 줄면 프로세스 재시작이라 새 구간으로 더한다. 단가 대조에만 쓴다."""
    total: dict[str, float] = {}
    prev: dict[str, float] = {}
    for r in rows:
        s, v = r.get("session"), r.get("cost_usd")
        if not s or not isinstance(v, (int, float)) or isinstance(v, bool):
            continue
        before = prev.get(s)
        total[s] = total.get(s, 0.0) + (v if before is None or v < before else v - before)
        prev[s] = v
    return total


def price_check(rows: list[dict], events: list[list], start: float) -> tuple[float | None, int]:
    """트랜스크립트 달러 ÷ 상태줄 달러의 세션별 중앙값. 수집 시작 뒤에 시작했고 모든 메시지에 단가가 있는 세션만 견준다.
    상태줄 달러는 Claude Code 가 직접 낸 값이라 단가표가 맞는지 보는 바깥 기준이다."""
    by_session: dict[str, list[list]] = {}
    for e in events:
        by_session.setdefault(e[SESSION], []).append(e)
    status = statusline_session_cost(rows)
    ratios = []
    for s, evs in by_session.items():
        costs = [cost_of(e) for e in evs]
        if s not in status or status[s] <= 0 or None in costs or min(e[T] for e in evs) < start + 60:
            continue
        ratios.append(sum(costs) / status[s])
    return (statistics.median(ratios) if ratios else None), len(ratios)


def intervals(marks: list[dict], task: str) -> tuple[list[tuple[str, float, float]], int]:
    """작업 구간 (세션, 시작, 끝). 끝이 없는 시작은 구간으로 세지 않고 수만 돌려준다."""
    open_at: dict[str, float] = {}
    spans, unclosed = [], 0
    for m in marks:
        if m.get("task") != task:
            continue
        t = epoch(m.get("ts"))
        session = m.get("session")
        if t is None or not session:
            continue
        if m.get("edge") == "start":
            if session in open_at:
                unclosed += 1
            open_at[session] = t
        elif m.get("edge") == "end" and session in open_at:
            spans.append((session, open_at.pop(session), t))
    return spans, unclosed + len(open_at)


def judge_runs(rows: list[dict]) -> list[dict]:
    """레슨런 판정 실행마다 (시각, 비용, 토큰). 같은 세션을 다시 판정하면 이전 실행은 judge_runs 로 이어진다."""
    last: dict[str, dict] = {}
    for r in rows:
        last[str(r.get("transcript", ""))] = r
    runs = []
    for r in last.values():
        history = r.get("judge_runs")
        if not isinstance(history, list):
            history = [{"ts": r.get("ts"), "cost_usd": r.get("cost_usd"), "usage": r.get("usage")}]
        for run in history:
            t = epoch(run.get("ts")) if isinstance(run, dict) else None
            if t is None:
                continue
            usage = run.get("usage") if isinstance(run.get("usage"), dict) else {}
            runs.append({"ts": t, "cost_usd": number(run.get("cost_usd")),
                         **{k: number(usage.get(k)) for k in JUDGE_TOKEN_KEYS}})
    return runs


def in_spans(e: list, spans: list[tuple[str, float, float]]) -> bool:
    """메시지가 그 세션의 처리 구간 [시작, 끝] 안에 있는가. 메시지마다 시각이 있어 구간 경계가 정확하다."""
    return any(s == e[SESSION] and start <= e[T] <= end for s, start, end in spans)


def tokens_of(events: list[list], runs: list[dict]) -> dict:
    return {
        "input": sum(e[INPUT] for e in events) + sum(r["input_tokens"] for r in runs),
        "output": sum(e[OUTPUT] for e in events) + sum(r["output_tokens"] for r in runs),
        "cache": sum(e[READ] + e[WRITE5] + e[WRITE1H] for e in events)
                 + sum(r["cache_creation_input_tokens"] + r["cache_read_input_tokens"] for r in runs),
    }


def priced(events: list[list]) -> float:
    return sum(c for c in (cost_of(e) for e in events) if c is not None)


def windows(rows: list[dict], events: list[list], runs: list[dict], spans: list, name: str) -> list[dict]:
    """윈도우(resets_at)마다 표본. 사용률 변화는 그 윈도우에서 관측한 최대 - 최소,
    비용은 같은 관측 구간 [첫 관측, 마지막 관측] 안의 메시지 달러에 판정 비용을 더한다."""
    seen: dict[int, dict] = {}
    for row in rows:
        reset, used = window_of(row, name)
        t = epoch(row.get("ts"))
        if reset is None or t is None:
            continue
        w = seen.setdefault(reset, {"reset": reset, "first": t, "last": t, "used": []})
        w["first"], w["last"] = min(w["first"], t), max(w["last"], t)
        if used is not None:
            w["used"].append(used)
    out = []
    for reset in sorted(seen):
        w = seen[reset]
        inside = [e for e in events if w["first"] <= e[T] <= w["last"]]
        learn = [e for e in inside if in_spans(e, spans)]
        judged = [r for r in runs if w["first"] <= r["ts"] <= w["last"]]
        chat_cost = priced(inside)
        judge_cost = sum(r["cost_usd"] for r in judged)
        total = chat_cost + judge_cost
        delta = (max(w["used"]) - min(w["used"])) if w["used"] else 0.0
        lesson = judge_cost + priced(learn)
        share = lesson / total if total > 0 else None
        out.append({
            "reset": reset, "delta": delta, "chat_cost": chat_cost, "judge_cost": judge_cost,
            "total": total, "lesson": lesson, "share": share,
            "coef": delta / total if total > 0 and delta > 0 else None,
            "estimate": share * delta if share is not None else None,
            "lesson_tokens": tokens_of(learn, judged),
            "total_tokens": tokens_of(inside, judged),
        })
    return out


def forecast(rows: list[dict], events: list[list], runs: list[dict], name: str, reset: int) -> dict | None:
    """주간 예측 대 실측. 관측 구간을 시각으로 반으로 나눠 전반 계수(%/달러)에 후반 달러를 곱한 예측 Δ% 를
    후반 실측 Δ%(후반 최대 - 전반 최대)와 대조한다. 같은 표본으로 잡은 계수를 같은 표본에 쓰면 예측이 늘 맞으므로 나눈다.
    전반 Δ% · 달러가 0 이거나 후반 관측이 없으면 None(표본 부족)."""
    seen = [(epoch(r.get("ts")), window_of(r, name)) for r in rows]
    seen = [(t, used) for t, (w, used) in seen if t is not None and w == reset and used is not None]
    if not seen:
        return None
    first, last = min(t for t, _ in seen), max(t for t, _ in seen)
    mid = (first + last) / 2
    early = [u for t, u in seen if t <= mid]
    late = [u for t, u in seen if t > mid]
    early_cost = priced([e for e in events if first <= e[T] <= mid]) + sum(r["cost_usd"] for r in runs if first <= r["ts"] <= mid)
    late_cost = priced([e for e in events if mid < e[T] <= last]) + sum(r["cost_usd"] for r in runs if mid < r["ts"] <= last)
    early_delta = max(early) - min(early)
    if not late or early_delta <= 0 or early_cost <= 0:
        return None
    predicted = early_delta / early_cost * late_cost
    actual = max(late) - max(early)
    return {"predicted": predicted, "actual": actual, "ratio": actual / predicted if predicted > 0 else None}


def spread(values: list[float]) -> tuple[float | None, float | None]:
    """중앙값과 변동계수(표본 표준편차 / 평균). 표본이 둘 밑이면 변동계수는 없다."""
    if not values:
        return None, None
    median = statistics.median(values)
    if len(values) < 2:
        return median, None
    mean = statistics.mean(values)
    return median, (statistics.stdev(values) / mean if mean else None)


def weekdays_since(start: float, now: float) -> int:
    day = datetime.date.fromtimestamp(start)
    end = datetime.date.fromtimestamp(now)
    count = 0
    while day <= end:
        if day.weekday() < 5:
            count += 1
        day += datetime.timedelta(days=1)
    return count


def local(t: float) -> str:
    return datetime.datetime.fromtimestamp(t).strftime("%m-%d %H:%M")


def fmt(value, pattern: str) -> str:
    return "-" if value is None else pattern.format(value)


def render(now: float) -> str | None:
    rows = read_jsonl(ops_path("metrics", "usage-statusline.jsonl"))
    times = [t for t in (epoch(r.get("ts")) for r in rows) if t is not None]
    if not times:
        return None
    start = min(times)
    events = transcript_events(start, now)
    runs = judge_runs(read_jsonl(ops_path("lessons", "judgments.jsonl")))
    spans, unclosed = intervals(read_jsonl(ops_path("metrics", "usage-marks.jsonl")), "learn")
    weekly_resets = sorted({w for w in (window_of(r, "seven_day")[0] for r in rows) if w is not None})
    first_weekly = next((w for w in weekly_resets if w > start), None)
    ratio, compared = price_check(rows, events, start)
    unpriced = sorted({e[MODEL] for e in events if price_of(e[MODEL]) is None})
    lines = [
        f"# 사용량 역산 ({datetime.datetime.fromtimestamp(now).strftime('%Y-%m-%d %H:%M')} 생성)",
        "",
        "몫은 이 기기 기록에서 낸 정확값이다. 한도 % 는 계정 전체 사용률에서 역산한 추정값이다 (이 기기 밖 사용 · 정수 해상도).",
        "달러 · 토큰은 트랜스크립트(서브에이전트 포함, 레슨런 판정 세션은 판정 기록)에서, 사용률은 상태줄에서 받는다.",
        "",
        "## 재판단 자리",
        "",
        "| 항목 | 값 |",
        "|---|---|",
        f"| 수집 시작 | {datetime.datetime.fromtimestamp(start).strftime('%Y-%m-%d %H:%M')} |",
        f"| 수집 평일 | {weekdays_since(start, now)}일째 |",
        f"| 첫 주간 초기화 | {local(first_weekly) + (' 지남' if now >= first_weekly else ' 전') if first_weekly else '-'} |",
        f"| % 환산 유지 기준 | 주간 예측 대 실측 비율이 {KEEP_RATIO[0]:.2f} ~ {KEEP_RATIO[1]:.2f} 안이면 유지, 벗어나면 몫 · 달러만 남긴다 |",
        f"| 단가 대조 (트랜스크립트 ÷ 상태줄) | 중앙값 {fmt(ratio, '{:.2f}')} · 세션 {compared} (1 에서 멀면 단가표를 고친다) |",
        f"| 단가 미등록 모델 | {', '.join(unpriced) if unpriced else '없음'} |",
    ]
    for name, label in WINDOWS:
        samples = windows(rows, events, runs, spans, name)
        median, cv = spread([s["coef"] for s in samples if s["coef"] is not None])
        lines.append(f"| {label} 계수 (%/달러) | 중앙값 {fmt(median, '{:.3f}')} · 변동계수 {fmt(cv, '{:.2f}')} · 표본 {sum(1 for s in samples if s['coef'] is not None)} |")
    for reset in weekly_resets:
        f = forecast(rows, events, runs, "seven_day", reset)
        value = "표본 부족" if f is None else (
            f"예측 {f['predicted']:.1f}% · 실측 {f['actual']:.1f}% · 비율 {fmt(f['ratio'], '{:.2f}')}")
        lines.append(f"| 주간 예측 대 실측 (초기화 {local(reset)}) | {value} |")
    if unclosed:
        lines.append(f"| 닫히지 않은 레슨런 처리 구간 | {unclosed} (끝 표지가 없어 세지 않았다) |")
    for name, label in WINDOWS:
        samples = windows(rows, events, runs, spans, name)
        lines += [
            "",
            f"## {label} 윈도우",
            "",
            "| 초기화 | Δ사용률 | 전체 달러 (대화 + 판정) | 계수 %/달러 | 레슨런 달러 | 레슨런 몫 | 레슨런 추정 한도 % | 레슨런 토큰 (입력 · 출력 · 캐시) | 전체 토큰 (입력 · 출력 · 캐시) |",
            "|---|---|---|---|---|---|---|---|---|",
        ]
        for s in samples:
            lt, tt = s["lesson_tokens"], s["total_tokens"]
            lines.append(
                f"| {local(s['reset'])} | {s['delta']:.0f}% | {s['total']:.2f} ({s['chat_cost']:.2f} + {s['judge_cost']:.2f}) | "
                f"{fmt(s['coef'], '{:.3f}')} | {s['lesson']:.2f} | {fmt(None if s['share'] is None else s['share'] * 100, '{:.1f}%')} | "
                f"{fmt(s['estimate'], '{:.2f}% (추정)')} | {lt['input']:.0f} · {lt['output']:.0f} · {lt['cache']:.0f} | "
                f"{tt['input']:.0f} · {tt['output']:.0f} · {tt['cache']:.0f} |")
    return "\n".join(lines) + "\n"


def prune_last(now: float) -> None:
    for path in glob.glob(ops_path(".cache", "usage-last", "*.json")):
        try:
            if now - os.path.getmtime(path) > LAST_KEEP_DAYS * 86400:
                os.remove(path)
        except OSError:
            pass


def cmd_estimate(args: list[str]) -> int:
    now = time.time()
    text = render(now)
    if "--write" in args:
        prune_last(now)
        if text:
            write_atomic(ops_path("metrics", "usage-estimate.md"), text)
        return 0
    print(text or "상태줄 기록 없음: usage-log.py install 로 수집을 켠다")
    return 0


# --- install / uninstall ---

def load_settings() -> dict:
    try:
        with open(settings_path(), encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def save_settings(settings: dict) -> None:
    write_atomic(settings_path(), json.dumps(settings, ensure_ascii=False, indent=2) + "\n")


def is_wrapper(status_line) -> bool:
    return isinstance(status_line, dict) and WRAPPER_NAME in str(status_line.get("command", ""))


def cmd_install() -> int:
    settings = load_settings()
    current = settings.get("statusLine")
    if is_wrapper(current):
        print("이미 감쌌다. 바꾸지 않는다")
        return 0
    command = current.get("command", "") if isinstance(current, dict) else ""
    write_atomic(ops_path("statusline", "original.json"), json.dumps({"statusLine": current}, ensure_ascii=False) + "\n")
    write_atomic(ops_path("statusline", "original.cmd"), str(command))
    wrapped = dict(current) if isinstance(current, dict) else {}
    wrapped["type"] = "command"
    wrapped["command"] = WRAPPER_COMMAND
    settings["statusLine"] = wrapped
    save_settings(settings)
    print(f"상태줄을 감쌌다. 원래 명령: {'있음' if command else '없음 (기록만 하고 빈 출력)'} · 되돌리기: usage-log.py uninstall")
    return 0


def cmd_uninstall() -> int:
    settings = load_settings()
    if not is_wrapper(settings.get("statusLine")):
        print("상태줄이 래퍼가 아니다. 바꾸지 않는다")
        return 0
    try:
        with open(ops_path("statusline", "original.json"), encoding="utf-8") as f:
            original = json.load(f).get("statusLine")
    except (OSError, ValueError):
        print("보관한 원래 상태줄이 없다. 설정을 바꾸지 않는다", file=sys.stderr)
        return 1
    if original is None:
        settings.pop("statusLine", None)
    else:
        settings["statusLine"] = original
    save_settings(settings)
    for name in ("original.json", "original.cmd"):
        try:
            os.remove(ops_path("statusline", name))
        except OSError:
            pass
    print("상태줄을 되돌렸다")
    return 0


def main(argv: list[str]) -> int:
    cmd, args = (argv[1] if len(argv) > 1 else ""), argv[2:]
    if cmd == "record":
        try:
            cmd_record()
        except Exception:  # noqa: BLE001 상태줄 기록은 어떤 실패도 작업 흐름에 올리지 않는다
            pass
        return 0
    handlers = {
        "mark": lambda: cmd_mark(args),
        "estimate": lambda: cmd_estimate(args),
        "install": cmd_install,
        "uninstall": cmd_uninstall,
    }
    if cmd not in handlers:
        print(__doc__)
        return 2
    return handlers[cmd]()


if __name__ == "__main__":
    sys.exit(main(sys.argv))
