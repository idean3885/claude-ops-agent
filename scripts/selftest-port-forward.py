#!/usr/bin/env python3
"""port-forward 자체 점검. kubectl · 키체인 없이 부른다.

  PF1  포트는 매번 같다: 서비스 basePort + 사이트 index, 주소는 <서비스>.<사이트>.localhost
  PF2  DbGate 접속 목록 · 서버 포트와 겹치면 check 가 막는다 (종료 3)
  PF3  서비스마다 배정한 포트 구간이 겹치면 check 가 막는다 (종료 3)
  PF4  포트를 다른 프로세스가 쓰면 up 은 띄우지 않는다 (종료 4)
  PF5  지운 DbGate 접속(removed)의 포트는 막지 않는다
  PF6  copy 는 암호를 출력에 내지 않고 클립보드 명령에만 넘긴다
  PF7  up 도 포트 배정 충돌이면 띄우지 않는다: DbGate 서버 포트 · DbGate 포워딩 포트(forward.localPort) (종료 3)
  PF8  사이트 순번이 겹치면 check 가 막는다 (종료 3)
  PF9  down 은 이 도구가 띄운 프로세스를 끄고 기록을 지운다
"""
import json
import os
import socket
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "skills", "port-forward", "bin", "port-forward")


def run(args, cfg, dbgate=None, extra_env=None):
    with tempfile.TemporaryDirectory() as d:
        env = dict(os.environ, PORT_FORWARD_TARGETS=os.path.join(d, "t.json"),
                   DBGATE_CONNECTIONS=os.path.join(d, "db.json"), PORT_FORWARD_STATE=os.path.join(d, "state"))
        env.update(extra_env or {})
        json.dump(cfg, open(env["PORT_FORWARD_TARGETS"], "w"))
        json.dump(dbgate or [], open(env["DBGATE_CONNECTIONS"], "w"))
        return subprocess.run([sys.executable, BIN, *args], capture_output=True, text=True, env=env)


def cfg(base=18440, extra=None):
    services = {"argocd": {"namespace": "argocd", "service": "argocd-server", "remotePort": 443, "scheme": "https",
                           "basePort": base, "passwordCommand": "echo s3cret-{site}", "userCommand": "echo admin"}}
    services.update(extra or {})
    return {"sites": {"a": {"index": 0, "kube": ["--context", "no-such-context-for-selftest"]},
                      "b": {"index": 1, "kube": ["--context", "no-such-context-for-selftest"]}},
            "services": services}


cases = []


def test(fn):
    cases.append(fn)
    return fn


@test
def PF1():
    out = run(["list"], cfg()).stdout
    assert "https://argocd.a.localhost:18440" in out and "https://argocd.b.localhost:18441" in out, out
    assert out == run(["list"], cfg()).stdout


@test
def PF2():
    r = run(["check"], cfg(), dbgate=[{"id": "v", "label": "v", "server": "127.0.0.1", "port": 18441}])
    assert r.returncode == 3 and "18441" in r.stderr, r
    r = run(["check"], cfg(), extra_env={"DBGATE_PORT": "18440"})
    assert r.returncode == 3, r


@test
def PF3():
    r = run(["check"], cfg(extra={"grafana": dict(cfg()["services"]["argocd"], basePort=18441)}))
    assert r.returncode == 3 and "구간 겹침" in r.stderr, r


@test
def PF4():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    s.listen(1)
    try:
        r = run(["up", "a", "argocd"], cfg(base=s.getsockname()[1]))
        assert r.returncode == 4, r
    finally:
        s.close()


@test
def PF5():
    r = run(["check"], cfg(), dbgate=[{"id": "v", "server": "127.0.0.1", "port": 18441, "removed": True}])
    assert r.returncode == 0, r


@test
def PF6():
    with tempfile.TemporaryDirectory() as d:
        clip = os.path.join(d, "clip")
        r = run(["copy", "a", "argocd"], cfg(), extra_env={"PORT_FORWARD_CLIPBOARD": f"cat > {clip}"})
        assert r.returncode == 0, r
        assert "s3cret" not in r.stdout + r.stderr and "argocd.a.localhost" in r.stdout, r
        assert open(clip).read() == "s3cret-a"


@test
def PF7():
    db = [{"id": "f", "label": "f", "server": "127.0.0.1", "port": 13307, "forward": {"localPort": 18440}}]
    r = run(["up", "a", "argocd"], cfg(), dbgate=db)
    assert r.returncode == 3 and "18440" in r.stderr, r
    r = run(["check"], cfg(), dbgate=[{"id": "f", "server": "db.example", "port": 3306, "forward": {"localPort": 18441}}])
    assert r.returncode == 3 and "18441" in r.stderr, r


@test
def PF8():
    c = cfg()
    c["sites"]["b"]["index"] = 0
    r = run(["check"], c)
    assert r.returncode == 3 and "순번" in r.stderr, r


@test
def PF9():
    with tempfile.TemporaryDirectory() as d:
        state = os.path.join(d, "state")
        os.makedirs(state)
        p = subprocess.Popen(["sleep", "30"], start_new_session=True)
        open(os.path.join(state, "a-argocd.pid"), "w").write(str(p.pid))
        r = run(["down"], cfg(), extra_env={"PORT_FORWARD_STATE": state})
        assert r.returncode == 0 and "종료: a argocd" in r.stdout, r
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            p.kill()
            raise AssertionError("down 뒤에도 프로세스가 살아 있다")
        assert not os.path.exists(os.path.join(state, "a-argocd.pid"))


failed = 0
for fn in cases:
    try:
        fn()
        print(f"ok   {fn.__name__}")
    except AssertionError as e:
        failed += 1
        print(f"FAIL {fn.__name__}: {e}")
sys.exit(1 if failed else 0)
