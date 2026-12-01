#!/usr/bin/env python3
"""usage-log.py · usage-statusline.sh 자체 점검 (#1242).

상태줄 래퍼는 매 갱신마다 돌아 출력이 깨지면 작업 화면이 깨지고, 기록 · 역산이 무너져도 신호가 없다.
임시 HOME 으로 래퍼 출력 · 기록 실패 · 변경 없을 때 · 설치 멱등 · 트랜스크립트 집계 · 단가 대조 · 계수를 확인한다.

    python3 scripts/selftest-usage-log.py [대상 스크립트 디렉토리]
"""

from __future__ import annotations

import datetime
import json
import os
import re
import subprocess
import sys
import tempfile
import time

HERE = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(HERE, "usage-log.py")
WRAPPER = os.path.join(HERE, "usage-statusline.sh")

failures: list[str] = []
passed = 0


def check(name: str, ok: bool, detail: str = "") -> None:
    global passed
    if ok:
        passed += 1
    else:
        failures.append(f"{name} {detail}")


def env_for(home: str, extra: dict | None = None) -> dict:
    e = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_CONFIG_DIR", "CLAUDE_CODE_SESSION_ID")}
    e["HOME"] = home
    e.update(extra or {})
    return e


def ops(home: str, *parts: str) -> str:
    return os.path.join(home, ".claude", "ops-agent", *parts)


def statusline_input(session: str = "s1", cost: float = 1.5, five: int = 1) -> str:
    return json.dumps({
        "session_id": session, "model": {"id": "claude-x"},
        "cost": {"total_cost_usd": cost},
        "context_window": {"total_input_tokens": 100, "total_output_tokens": 20},
        "rate_limits": {"five_hour": {"used_percentage": five, "resets_at": 1795461600},
                        "seven_day": {"used_percentage": 23, "resets_at": 1795899600},
                        "spend_limit": {"used_percentage": 3}},
    })


def wrap(home: str, stdin: str, extra: dict | None = None) -> tuple[subprocess.CompletedProcess, float]:
    started = time.time()
    r = subprocess.run(["bash", WRAPPER], input=stdin, capture_output=True, text=True, env=env_for(home, extra), timeout=30)
    return r, time.time() - started


def set_original(home: str, command: str) -> None:
    os.makedirs(ops(home, "statusline"), exist_ok=True)
    with open(ops(home, "statusline", "original.cmd"), "w", encoding="utf-8") as f:
        f.write(command)


def lines(home: str) -> list[dict]:
    try:
        return [json.loads(l) for l in open(ops(home, "metrics", "usage-statusline.jsonl"), encoding="utf-8")]
    except OSError:
        return []


def wait_lines(home: str, n: int, seconds: float = 10) -> list[dict]:
    end = time.time() + seconds
    while time.time() < end:
        got = lines(home)
        if len(got) >= n:
            time.sleep(0.2)
            return lines(home)
        time.sleep(0.05)
    return lines(home)


def log(home: str, *args: str, extra: dict | None = None, stdin: str = "") -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, LOG, *args], input=stdin, capture_output=True, text=True,
                          env=env_for(home, extra), timeout=30)


def test_wrapper_passes_output() -> None:
    with tempfile.TemporaryDirectory() as home:
        set_original(home, "printf 'HUD:'; cat; exit 3")
        stdin = statusline_input()
        r, _ = wrap(home, stdin)
        check("래퍼: 원래 명령 출력을 그대로 낸다", r.stdout == "HUD:" + stdin, repr(r.stdout[:80]))
        check("래퍼: 원래 명령 종료 코드를 그대로 낸다", r.returncode == 3, str(r.returncode))
        rows = wait_lines(home, 1)
        check("래퍼: 기록 한 줄", len(rows) == 1, str(rows))
        if rows:
            row = rows[0]
            check("기록 필드", row["session"] == "s1" and row["model"] == "claude-x" and row["cost_usd"] == 1.5
                  and "ts" in row, str(row))
            check("상태줄의 토큰 값은 세션 누적이 아니라 남기지 않는다 (#1326)",
                  "input_tokens" not in row and "output_tokens" not in row, str(row))
            check("사용 한도는 받은 모양 그대로 (다른 윈도우 포함)",
                  row["rate_limits"]["spend_limit"] == {"used_percentage": 3}
                  and row["rate_limits"]["five_hour"] == {"used_percentage": 1, "resets_at": 1795461600}, str(row))


def test_wrapper_survives_record_failure() -> None:
    with tempfile.TemporaryDirectory() as home:
        set_original(home, "printf 'HUD:'; cat")
        with open(ops(home, "metrics"), "w") as f:
            f.write("기록 자리를 파일로 막는다")
        stdin = statusline_input()
        r, _ = wrap(home, stdin)
        check("기록 실패: 출력은 원래대로", r.stdout == "HUD:" + stdin and r.returncode == 0, repr(r.stdout[:80]))
        r, _ = wrap(home, "{깨진 입력")
        check("파싱 실패: 출력은 원래대로", r.stdout == "HUD:{깨진 입력" and r.returncode == 0, repr(r.stdout))
        r = log(home, "record", stdin="{깨진 입력")
        check("record 파싱 실패는 조용히 0", r.returncode == 0 and r.stdout == "" and r.stderr == "", r.stderr)


def test_wrapper_does_not_wait_for_record() -> None:
    with tempfile.TemporaryDirectory() as home:
        set_original(home, "printf 'HUD'")
        slow = os.path.join(home, "bin")
        os.makedirs(slow)
        with open(os.path.join(slow, "python3"), "w") as f:
            f.write("#!/bin/sh\nsleep 3\n")
        os.chmod(os.path.join(slow, "python3"), 0o755)
        r, took = wrap(home, statusline_input(), {"PATH": slow + os.pathsep + os.environ.get("PATH", "")})
        check("기록이 느려도 래퍼는 기다리지 않는다", r.stdout == "HUD" and took < 1.5, f"{took:.2f}s")


def test_wrapper_without_original() -> None:
    with tempfile.TemporaryDirectory() as home:
        r, _ = wrap(home, statusline_input())
        check("원래 상태줄 없음: 빈 출력", r.stdout == "" and r.returncode == 0, repr(r.stdout))
        check("원래 상태줄 없음: 기록은 한다", len(wait_lines(home, 1)) == 1)
        set_original(home, 'bash "$HOME/.claude/ops-agent/current/scripts/usage-statusline.sh"')
        r, _ = wrap(home, statusline_input())
        check("원래 명령이 래퍼 자신이면 부르지 않는다", r.stdout == "" and r.returncode == 0, repr(r.stdout))


def test_record_only_on_change() -> None:
    with tempfile.TemporaryDirectory() as home:
        for stdin in (statusline_input(), statusline_input(), statusline_input(session="s2"),
                      statusline_input(cost=2.0), statusline_input(cost=2.0, five=2), statusline_input(cost=2.0, five=2)):
            log(home, "record", stdin=stdin)
        rows = lines(home)
        check("값이 바뀔 때만 한 줄 (세션별 비교)",
              [(r["session"], r["cost_usd"], r["rate_limits"]["five_hour"]["used_percentage"]) for r in rows]
              == [("s1", 1.5, 1), ("s2", 1.5, 1), ("s1", 2.0, 1), ("s1", 2.0, 2)], str(rows))


def test_install_uninstall() -> None:
    with tempfile.TemporaryDirectory() as home:
        settings = os.path.join(home, ".claude", "settings.json")
        os.makedirs(os.path.dirname(settings))
        original = {"model": "x", "statusLine": {"type": "command", "command": "hud --x 'a b'", "padding": 0}}
        with open(settings, "w") as f:
            json.dump(original, f)
        r = log(home, "install")
        after = json.load(open(settings))
        check("설치: 래퍼로 바꾸고 다른 키는 둔다", "usage-statusline.sh" in after["statusLine"]["command"]
              and after["statusLine"]["padding"] == 0 and after["model"] == "x", r.stdout + r.stderr)
        check("설치: 원래 명령을 보관", open(ops(home, "statusline", "original.cmd")).read() == "hud --x 'a b'")
        log(home, "install")
        check("설치 멱등: 다시 설치해도 원래 명령이 래퍼로 덮이지 않는다",
              open(ops(home, "statusline", "original.cmd")).read() == "hud --x 'a b'" and json.load(open(settings)) == after)
        log(home, "uninstall")
        check("해제: 원복", json.load(open(settings)) == original, open(settings).read())
        r = log(home, "uninstall")
        check("해제 멱등: 래퍼가 아니면 바꾸지 않는다", json.load(open(settings)) == original and r.returncode == 0)
    with tempfile.TemporaryDirectory() as home:
        settings = os.path.join(home, ".claude", "settings.json")
        os.makedirs(os.path.dirname(settings))
        with open(settings, "w") as f:
            json.dump({"model": "x"}, f)
        log(home, "install")
        check("상태줄 없을 때 설치: 래퍼만 두고 원래 명령은 비움",
              "usage-statusline.sh" in json.load(open(settings))["statusLine"]["command"]
              and open(ops(home, "statusline", "original.cmd")).read() == "")
        log(home, "uninstall")
        check("상태줄 없을 때 해제: 키를 지운다", json.load(open(settings)) == {"model": "x"})


def iso(t: float) -> str:
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat(timespec="seconds")


def write_jsonl(path: str, rows: list[dict]) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")


def row(t: float, session: str, cost: float, used: int, reset: int) -> dict:
    """상태줄 기록 한 줄. 역산은 사용률만 쓰고, 비용은 단가 대조에만 쓴다."""
    return {"ts": iso(t), "session": session, "model": "m", "cost_usd": cost,
            "rate_limits": {"five_hour": {"used_percentage": used, "resets_at": reset},
                            "seven_day": {"used_percentage": 30, "resets_at": 1900000000}}}


def message(t: float, session: str, out: float = 0, model: str = "claude-opus-5-5", mid: str | None = None,
            inp: float = 0, fast: bool = False, write5: float = 0, write1h: float = 0) -> dict:
    """트랜스크립트의 어시스턴트 메시지 한 줄. 기본 모델의 출력 50000 토큰이 1달러다."""
    usage = {"input_tokens": inp, "output_tokens": out, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}
    if fast:
        usage["speed"] = "fast"
    if write5 or write1h:
        usage["cache_creation_input_tokens"] = write5 + write1h
        usage["cache_creation"] = {"ephemeral_5m_input_tokens": write5, "ephemeral_1h_input_tokens": write1h}
    return {"type": "assistant", "timestamp": iso(t).replace("+00:00", "Z"), "sessionId": session,
            "message": {"id": mid or f"m-{session}-{t}-{out}", "model": model, "usage": usage}}


def projects(home: str, *parts: str) -> str:
    return os.path.join(home, ".claude", "projects", *parts)


def judge_project(home: str) -> str:
    return re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(ops(home, "lessons", "work")))


def test_estimate() -> None:
    t0 = time.time() - 20 * 3600
    a, b = int(t0 + 5 * 3600), int(t0 + 10 * 3600)
    with tempfile.TemporaryDirectory() as home:
        write_jsonl(ops(home, "metrics", "usage-statusline.jsonl"), [
            row(t0, "s1", 0.5, 10, a),
            row(t0 + 1800, "s1", 3.0, 14, a),
            row(t0 + 1800, "s6", 0.02, 14, a),         # 수집 시작 60초 안에 시작한 세션: 단가 대조에서 뺀다
            row(t0 + 2000, "s3", 1.0, 14, a),
            row(t0 + 2000, "s5", 0.5, 14, a),          # 단가 대조 비율 2
            row(t0 + 6 * 3600, "s2", 1.0, 22, b),
            row(t0 + 6 * 3600 + 60, "s2", 0.5, 20, b),   # 줄었다: 재시작, 새 구간으로 더한다 (단가 대조)
            row(t0 + 7 * 3600, "s2", 4.0, 24, b),
        ])
        write_jsonl(projects(home, "-p", "s1.jsonl"), [
            message(t0 + 600, "s1", out=10, mid="dup"),
            message(t0 + 600, "s1", out=100000, mid="dup"),        # 같은 메시지의 뒤 줄이 최종값: 2달러
            message(t0 + 1700, "s1", out=50000),                  # 1달러, 레슨런 처리 구간 안
            message(t0 + 1950, "s1", inp=1000, model="claude-x"),  # 단가 미등록: 달러는 세지 않고 토큰은 센다 (구간 밖)
            message(t0 + 1760, "s1", model="<synthetic>"),        # 호출이 아닌 메시지
        ])
        write_jsonl(projects(home, "-p", "s4.jsonl"), [
            message(t0 + 1000, "s4", out=100000, mid="dup"),       # 이어 연 세션에 복사된 같은 메시지: 다시 세지 않는다
        ])
        write_jsonl(projects(home, "-p", "s6.jsonl"), [message(t0 + 30, "s6", out=5000)])
        write_jsonl(projects(home, "-p", "s5.jsonl"), [message(t0 + 3 * 3600, "s5", out=50000)])   # 관측 구간 사이: 주간만
        write_jsonl(projects(home, "-q", "s3.jsonl"), [
            message(t0 + 6 * 3600 - 30, "s3", out=50000),          # 두 윈도우의 관측 구간 밖: 어느 쪽에도 세지 않는다
        ])
        write_jsonl(projects(home, "-p", "s2.jsonl"), [message(t0 + 6.5 * 3600, "s2", out=100000)])
        write_jsonl(projects(home, "-p", "s2", "subagents", "agent-1.jsonl"), [
            message(t0 + 6.6 * 3600, "s2", out=50000),             # 서브에이전트도 그 세션 몫이다
            message(t0 + 6.7 * 3600, "s2", out=25000, fast=True),  # 빠른 모드는 2배: 1달러
            message(t0 + 6.8 * 3600, "s2", write5=100000, write1h=62500),   # 캐시 쓰기 1.25배 · 2배: 0.5 + 0.5달러
        ])
        write_jsonl(projects(home, judge_project(home), "j.jsonl"), [
            message(t0 + 700, "j", out=250000),                    # 레슨런 판정 세션: 판정 기록으로 세므로 뺀다
        ])
        write_jsonl(ops(home, "lessons", "judgments.jsonl"), [
            {"ts": iso(t0 + 900), "transcript": "t1", "cost_usd": 9.0,
             "judge_runs": [{"ts": iso(t0 + 300), "cost_usd": 0.4, "usage": {"input_tokens": 7, "output_tokens": 3,
                                                                              "cache_read_input_tokens": 5}},
                            {"ts": iso(t0 + 900), "cost_usd": 0.6, "usage": {"input_tokens": 1}}]},
            {"ts": iso(t0 + 9 * 3600), "transcript": "t2", "cost_usd": 5.0},   # 관측 구간 밖 판정은 세지 않는다
        ])
        write_jsonl(ops(home, "metrics", "usage-marks.jsonl"), [
            {"ts": iso(t0 + 1500), "session": "s1", "task": "learn", "edge": "start"},
            {"ts": iso(t0 + 1900), "session": "s1", "task": "learn", "edge": "end"},
            {"ts": iso(t0 + 7000), "session": "s2", "task": "learn", "edge": "start"},
        ])
        out = log(home, "estimate").stdout
        check("5시간 윈도우: 메시지 달러 · 중복 줄 · 판정 비용 · 몫 · 추정 한도 · 토큰",
              "| 4% | 4.10 (3.10 + 1.00) | 0.976 | 2.00 | 48.8% | 1.95% (추정) | 8 · 50003 · 5 | 1008 · 155003 · 5 |" in out, out)
        check("5시간 윈도우: 서브에이전트 · 빠른 모드 · 캐시 쓰기를 세고 관측 구간 밖 메시지는 세지 않는다",
              "| 4% | 5.00 (5.00 + 0.00) | 0.800 | 0.00 | 0.0% | 0.00% (추정) | 0 · 0 · 0 | 0 · 175000 · 162500 |" in out, out)
        check("계수 중앙값 · 변동계수", "5시간 계수 (%/달러) | 중앙값 0.888 · 변동계수 0.14 · 표본 2" in out, out)
        check("닫히지 않은 구간은 세지 않고 수만 낸다", "닫히지 않은 레슨런 처리 구간 | 1" in out, out)
        check("주간 윈도우 행: 판정 세션 트랜스크립트는 빼고 관측 구간 전체 메시지를 센다",
              "## 주간 윈도우" in out and "| 0% | 11.10 (10.10 + 1.00) | - |" in out, out)
        check("단가 미등록 모델은 이름으로 낸다 (<synthetic> 제외)", "| 단가 미등록 모델 | claude-x |" in out, out)
        check("단가 대조: 트랜스크립트 ÷ 상태줄 중앙값 (재시작 구간 합, 수집 직후 시작한 세션 제외)",
              "중앙값 1.00 · 세션 3 " in out, out)
        cache_file = ops(home, ".cache", "usage-transcripts.json")
        cache = json.load(open(cache_file))
        stored = cache["files"][projects(home, "-q", "s3.jsonl")]["events"][0]
        stored[7] *= 2                                         # 출력 토큰을 바꿔 둔다: 파일이 그대로면 저장분을 쓴다
        json.dump(cache, open(cache_file, "w"))
        check("파일이 바뀌지 않았으면 저장분을 쓴다", "| 0% | 12.10 (11.10 + 1.00) | - |" in log(home, "estimate").stdout)
        os.remove(projects(home, "-q", "s3.jsonl"))
        check("트랜스크립트가 지워져도 저장분으로 같은 집계를 낸다",
              "| 0% | 12.10 (11.10 + 1.00) | - |" in log(home, "estimate").stdout)
        log(home, "estimate", "--write")
        check("--write 는 파일로 낸다", os.path.exists(ops(home, "metrics", "usage-estimate.md")))
    with tempfile.TemporaryDirectory() as home:
        r = log(home, "estimate", "--write")
        check("기록이 없으면 파일을 쓰지 않는다", r.returncode == 0 and not os.path.exists(ops(home, "metrics", "usage-estimate.md")))


def weekly_row(t: float, used: int, reset: int) -> dict:
    return {"ts": iso(t), "session": "w", "rate_limits": {"seven_day": {"used_percentage": used, "resets_at": reset}}}


def test_weekly_forecast_and_review_lines() -> None:
    now = time.time()
    start = now - 3 * 86400
    past, future = int(start + 86400), int(now + 2 * 86400)
    with tempfile.TemporaryDirectory() as home:
        h = 3600
        write_jsonl(ops(home, "metrics", "usage-statusline.jsonl"), [
            weekly_row(start, 10, past),
            weekly_row(start + h, 12, past),
            weekly_row(start + 2 * h, 14, past),      # 전반: Δ 4% · 2달러 → 계수 2
            weekly_row(start + 3 * h, 17, past),
            weekly_row(start + 4 * h, 23, past),      # 후반: 3달러 → 예측 6%, 실측 23 - 14 = 9%
            weekly_row(start + 2 * 86400, 5, future),
            weekly_row(start + 2 * 86400 + h, 5, future),   # 전반 Δ 0 → 표본 부족
            weekly_row(start + 2 * 86400 + 3 * h, 6, future),
        ])
        write_jsonl(projects(home, "-p", "w.jsonl"), [
            message(start + 0.5 * h, "w", out=50000), message(start + 1.5 * h, "w", out=50000),
            message(start + 3 * h, "w", out=75000), message(start + 4 * h, "w", out=75000),
            message(start + 2 * 86400 + 2 * h, "w", out=50000),
        ])
        out = log(home, "estimate").stdout
        label = lambda t: datetime.datetime.fromtimestamp(t).strftime("%m-%d %H:%M")  # noqa: E731
        check("주간 예측 대 실측: 전반 계수 × 후반 달러",
              f"| 주간 예측 대 실측 (초기화 {label(past)}) | 예측 6.0% · 실측 9.0% · 비율 1.50 |" in out, out)
        check("주간 예측 대 실측: 전반 Δ% 0 이면 표본 부족",
              f"| 주간 예측 대 실측 (초기화 {label(future)}) | 표본 부족 |" in out, out)
        check("% 환산 유지 기준이 보고서에 있다", "| % 환산 유지 기준 | 주간 예측 대 실측 비율이 0.80 ~ 1.25 안이면 유지" in out, out)
        day, end = datetime.date.fromtimestamp(start), datetime.date.fromtimestamp(now)
        weekdays = sum(1 for i in range((end - day).days + 1) if (day + datetime.timedelta(days=i)).isoweekday() <= 5)
        check("수집 평일 n일째", f"| 수집 평일 | {weekdays}일째 |" in out, out)
        check("첫 주간 초기화: 수집 시작 뒤 첫 초기화와 지남 표시", f"| 첫 주간 초기화 | {label(past)} 지남 |" in out, out)
    with tempfile.TemporaryDirectory() as home:
        write_jsonl(ops(home, "metrics", "usage-statusline.jsonl"), [weekly_row(now - 60, 1, future)])
        check("첫 주간 초기화: 아직이면 전", f"| 첫 주간 초기화 | {datetime.datetime.fromtimestamp(future).strftime('%m-%d %H:%M')} 전 |"
              in log(home, "estimate").stdout)


def test_mark() -> None:
    with tempfile.TemporaryDirectory() as home:
        log(home, "mark", "learn", "start", extra={"CLAUDE_CODE_SESSION_ID": "abc"})
        r = log(home, "mark", "learn", "end")
        marks = [json.loads(l) for l in open(ops(home, "metrics", "usage-marks.jsonl"), encoding="utf-8")]
        check("구간 표지: 세션 식별자로 남긴다", [(m["session"], m["task"], m["edge"]) for m in marks] == [("abc", "learn", "start")], str(marks))
        check("세션 식별자 없으면 남기지 않고 0", r.returncode == 0)


def test_weekdays_fixed_dates() -> None:
    """실행 요일과 무관하게 주말을 낀 고정 날짜로 평일 계산을 검사한다."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("usage_log", LOG)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    ts = lambda y, m, d: datetime.datetime(y, m, d, 12).timestamp()  # noqa: E731
    check("평일 계산: 금 → 월 은 2일 (주말 제외)", mod.weekdays_since(ts(2026, 11, 20), ts(2026, 11, 23)) == 2)
    check("평일 계산: 월 → 수 는 3일", mod.weekdays_since(ts(2026, 11, 23), ts(2026, 11, 25)) == 3)


def test_span_overlap() -> None:
    """처리 구간은 메시지 시각으로 판정한다. 구간 [시작, 끝] 안의 그 세션 메시지만 센다 (#1247 · #1326)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("usage_log_span", LOG)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    spans = [("s", 100.0, 200.0)]
    ev = lambda t, s="s": [t, s, "m", 0, 0, 0, 0, 0, False, "id"]  # noqa: E731
    check("구간: 안의 메시지는 센다 (양 끝 포함)",
          mod.in_spans(ev(150.0), spans) and mod.in_spans(ev(100.0), spans) and mod.in_spans(ev(200.0), spans))
    check("구간: 끝 뒤 메시지는 세지 않는다", not mod.in_spans(ev(230.0), spans))
    check("구간: 시작 앞 메시지는 세지 않는다", not mod.in_spans(ev(90.0), spans))
    check("구간: 다른 세션은 세지 않는다", not mod.in_spans(ev(150.0, "x"), spans))


def main() -> int:
    test_wrapper_passes_output()
    test_wrapper_survives_record_failure()
    test_wrapper_does_not_wait_for_record()
    test_wrapper_without_original()
    test_record_only_on_change()
    test_install_uninstall()
    test_estimate()
    test_weekly_forecast_and_review_lines()
    test_weekdays_fixed_dates()
    test_span_overlap()
    test_mark()
    print(f"통과 {passed} · 실패 {len(failures)}")
    for f in failures:
        print(f"  실패: {f}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
