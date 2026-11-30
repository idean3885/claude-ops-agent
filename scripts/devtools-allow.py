#!/usr/bin/env python3
"""DevTools MCP 허용 URL 추가.

DevTools MCP(chrome-devtools-mcp) 등록의 `--allowedUrlPattern` 에 패턴을 더한다.
다시 등록할 때 격리 인자(`--isolated`)가 없으면 함께 넣는다. 세션마다 MCP 서버가 따로
브라우저를 띄우므로 고정 프로필은 한 세션만 잡을 수 있다.
설정 파일을 직접 고치지 않고 Claude Code 공식 CLI(`claude mcp remove` → `claude mcp add-json`)
로 같은 범위에 다시 등록한다. 실행과 다시 연결(`/mcp` → chrome-devtools → Reconnect)은
사용자 몫이다. 에이전트는 이 명령을 만들어 건넨다 (docs/working-principles.md
「브라우저는 DevTools MCP 로만 쓴다」).

사용법:
  devtools-allow.py [--project <dir>] [--server <name>] [--dry-run] [<pattern>...]
  devtools-allow.py [--project <dir>] [--server <name>] [--dry-run] --remove <pattern>...
  devtools-allow.py --check [--server <name>]
  devtools-allow.py --lang <code> [--project <dir>] [--server <name>] [--dry-run]
  사용자에게 건네는 경로: ~/.claude/ops-agent/current/scripts/devtools-allow.py
    pattern    예: 'http://127.0.0.1:*/*'  'https://*.example.com/*'
               셸이 `*` 를 파일 이름 확장으로 지우지 않게 작은따옴표로 감싼다. 끝이 `/` 인 패턴은
               `*` 가 지워진 것으로 보고 거부한다(종료 1)
               http 패턴이 목록에 있으면 `--chromeArg=--disable-features=HttpsUpgrades,HttpsFirstBalancedModeAutoEnable` 도 함께 둔다
               (Chrome 이 http 주소를 https 로 먼저 시도해 허용 목록에서 막히는 것을 막는다)
               생략하면 격리 인자만 맞춘다
    --remove   작업 동안 더한 패턴을 걷는다. http 패턴이 하나도 남지 않으면 https 자동 전환 끄기도 걷는다.
               패턴을 더한 성공 출력의 restore 가 이 명령이다. 작업이 끝나면 사용자가 실행하고 다시 연결한다
    --check    로컬 · 사용자 범위 등록을 모두 훑어 https 자동 전환을 다 끄지 않은 http 등록과 격리가 아닌 등록(격리 인자 없음 ·
               고정 프로필 지정 · 떠 있는 브라우저에 붙음)과 고칠 명령을 낸다.
               지워진 디렉토리의 등록은 stale 로만 알린다.
               등록을 바꾸지 않는다 (의존 확인 bootstrap 의 check)
    --project  등록을 찾을 시작 디렉토리 (기본: 현재 디렉토리). 위로 올라가며
               그 서버를 로컬 범위로 등록한 가장 가까운 프로젝트를 쓴다.
               없으면 사용자 범위 등록을 쓴다.
    --server   MCP 서버 이름 (기본: chrome-devtools)
    --user     로컬 범위를 보지 않고 사용자 범위 등록을 고친다
    --dry-run  바꿀 내용만 출력하고 등록은 바꾸지 않는다
    --lang     다국어 화면 테스트용으로, 기존 등록을 복사해 브라우저 언어를 <code>(예: en · ja)로
               띄우는 서버 `<server>-<code>` 를 같은 범위에 등록한다. 기존 등록은 바꾸지 않는다.
               DevTools MCP 는 chrome:// 이동을 막고 에뮬레이션에 언어 옵션이 없어, 브라우저 언어
               (Accept-Language · navigator.language)는 Chrome 실행 인자로만 바꿀 수 있다.
               쿠키 · 요청 헤더 · navigator 덮어쓰기로 판정하면 서버가 언어 쿠키를 다시 심어 틀린다.
               세션 시작 뒤 등록하면 /reload-plugins 뒤 /mcp 에서 그 서버를 연결한다.
               쓰지 않을 때는 등록 디렉토리에서 `claude mcp remove <server>-<code> -s <범위>` 로 지운다

출력: JSON {status, scope, project, added[], already[], isolated_added, https_upgrade_off_added, args}
  status: ok | noop | dry-run | error
  profile_removed: 격리를 맞추며 걷은 인자(고정 프로필 지정 · 격리 끄기)
  --check: JSON {status: ok | missing | none, checked, missing[{scope, project, problem, fix, message?}], stale[]}
    problem: missing(격리 인자 없음) · disabled(격리 끔) · fixed-profile · connect(떠 있는 브라우저에 붙음,
             fix 는 제거 명령) · https-upgrade(http 패턴이 있는데 https 자동 전환을 다 끄지 않음)
    지워진 디렉토리의 등록만 있으면 none 이다
  패턴을 더한 ok 출력에는 restore(이번에 더한 패턴만 걷는 명령)가 있다
  --remove: JSON {status: ok | noop | dry-run | error, removed[], missing[], args}
    지목한 패턴을 하나도 걷지 못하면 noop 이고 등록을 바꾸지 않는다. 허용 패턴이 0개가 되면 종료 1 로 거부한다
종료 코드: 0 성공 · noop · dry-run · check 통과, 1 scheme 없는 패턴 · 받는 형식 밖의 패턴 · URLPattern 이 못 만들거나 다르게 해석하는 패턴 · check 에서 격리 빠짐 · https 전환 끄기 빠짐 · --remove 로 마지막 패턴을 걷음 · --remove 와 추가 패턴을 함께 씀,
          2 argparse 인자 오류 · node(URLPattern) 없음 · 설정 파일 없음 · 등록 없음 · 등록 디렉토리 없음 · CLI 실패 ·
            떠 있는 브라우저에 붙는 등록 · 차단 패턴이 있는 등록에 허용 패턴 추가

패턴 형식: scheme://호스트[:포트][/경로] 만 받는다. 호스트는 고정 이름이고, 와일드카드는 `*.` 뒤에 고정 라벨이
둘 이상일 때만 받는다(https://*.example.com/*). 그 밖의 표기(https://*/* · URLPattern 그룹 · 수식어 · scheme 자리의 * ·
userinfo · 쿼리 · 해시 · IPv6 · 비 ASCII 라벨 · 0 · 65535 초과 포트)는 거부한다. 비 ASCII 도메인은 punycode(xn--)로 쓴다.
형식을 통과한 패턴은 DevTools MCP 와 같은 해석기(node 의 URLPattern)로 만들어 보고, 예외가 나거나 scheme · 호스트 ·
포트가 다르게 해석되면 거부한다(종료 1). node · URLPattern 이 없으면 종료 2.

범위: 로컬 범위(~/.claude.json 의 projects)와 사용자 범위만 다룬다. 프로젝트 범위(.mcp.json)는
레포에 커밋되는 공유 설정이라 이 스크립트가 고치지 않는다.

설정 파일 위치는 CLAUDE_CONFIG_JSON, 고칠 명령에 넣는 자기 경로는 DEVTOOLS_ALLOW_SELF, node 경로는 DEVTOOLS_ALLOW_NODE 로
바꿀 수 있다 (테스트용).
"""

import argparse
import json
import re
import os
import subprocess
import sys

FLAG = "--allowedUrlPattern"
FLAGS = (FLAG, "--allowed-url-pattern")
ISOLATED = "--isolated"
# 격리를 끄는 형태. 걷고 --isolated 를 넣는다
ISOLATED_OFF = ("--no-isolated", "--isolated=false")
# 고정 프로필을 지정하는 인자. --isolated 와 상호 배타라 함께 두면 서버가 시작하지 못한다 (1.9.0)
FIXED_PROFILE = ("--userDataDir", "--user-data-dir")
# 이미 떠 있는 브라우저에 붙는 인자(별칭 포함). 격리 프로필을 쓰지 않는다
CONNECT = ("--autoConnect", "--auto-connect", "--browserUrl", "--browser-url", "-u",
           "--wsEndpoint", "--ws-endpoint", "-w")
# Chrome 은 http 주소 이동을 https 로 먼저 시도한다(HttpsUpgrades 기능). 그러면 http 패턴만 허용해도 https 주소가
# 허용 목록에서 막혀 「인터넷 연결 끊김」으로 보인다. 그 기능을 끄는 Chrome 실행 인자를 MCP 의 --chromeArg 로 넘긴다.
# 근거: 기능 이름 HttpsUpgrades ("Enables automatically upgrading main frame navigations to HTTPS")
#   https://github.com/chromium/chromium/blob/main/chrome/common/chrome_features.cc  (BASE_FEATURE(kHttpsUpgrades, ...))
# 스위치 이름 --disable-features (쉼표로 잇는 기능 이름 목록)
#   https://github.com/chromium/chromium/blob/main/base/base_switches.cc  (kDisableFeatures = "disable-features")
# 실측(Chrome 157, 2026-11-18, http://example.com/ 이동): HttpsUpgrades 만 끄면 여전히 https 로 바뀌고,
# HttpsFirstBalancedModeAutoEnable 을 함께 꺼야 http 로 남는다. 둘 중 하나만 끄면 둘 다 https 다 (#1123)
HTTPS_UPGRADES = ("HttpsUpgrades", "HttpsFirstBalancedModeAutoEnable")
DISABLE_FEATURES = "--chromeArg=--disable-features="
# 허용 패턴과 함께 쓸 수 없다고 선언된 인자 (1.9.0 mcp-options.js conflicts)
BLOCKED = ("--blockedUrlPattern", "--blocked-url-pattern")


def has_flag(args, names):
    return any(a == n or a.startswith(n + "=") for a in args for n in names)


def isolation_problem(args):
    """격리 프로필이 아닌 이유. 격리면 None."""
    if has_flag(args, CONNECT):
        return "connect"
    if has_flag(args, FIXED_PROFILE):
        return "fixed-profile"
    if any(a in ISOLATED_OFF for a in args) or any(
            a == ISOLATED and i + 1 < len(args) and args[i + 1] == "false" for i, a in enumerate(args)):
        return "disabled"
    if ISOLATED not in args:
        return "missing"
    return None


# 받는 형식: scheme://호스트[:포트][/경로]. 이 밖의 표기는 모두 거부한다(허용 목록 방식).
# 금지 문자를 하나씩 막으면 URLPattern 의 권한부 끝(`/` · `?` · `#`) · userinfo · 그룹 해석과 어긋나 우회가 남았다 (#1021)
PATTERN = re.compile(r"""
    (?P<scheme>[A-Za-z][A-Za-z0-9.-]*)://
    (?P<host>(?:\*\.)?[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*)
    (?::(?P<port>\*|\d{1,5}))?
    (?P<path>/[A-Za-z0-9._~%/*-]*)?
""", re.X)


def parse_pattern(pattern):
    """받을 수 있는 패턴이면 {scheme, host, port, path}, 아니면 None.

    scheme 과 호스트는 고정 이름(ASCII 라벨 · 밑줄 · IPv4)이고, 와일드카드는 호스트 앞 `*.` 뒤에 고정 라벨이 둘 이상일
    때만 받는다. userinfo · 쿼리 · 해시 · URLPattern 그룹 · 수식어 · 이스케이프 · IPv6 · 비 ASCII 라벨(punycode 로 쓴다) ·
    0 · 65535 를 넘는 포트는 거부한다. 경로는 문자 · 숫자 · `._~%/-` 와 `*` 만 받는다.
    """
    m = PATTERN.fullmatch(pattern)
    if not m:
        return None
    if m["host"].startswith("*.") and m["host"].count(".") < 2:
        return None
    if m["port"] and m["port"] != "*" and not 0 < int(m["port"]) <= 65535:
        return None
    return m.groupdict()


def too_broad(pattern):
    return parse_pattern(pattern) is None


# 소비 측(chrome-devtools-mcp)은 허용 판정마다 `new URLPattern(패턴)` 을 만든다. 같은 해석기로 만들어 보고 받는다.
# 정규식으로 URLPattern 규칙을 흉내 내면 포트 표기 · 라벨 조합 · punycode 처럼 어긋나는 자리가 계속 나왔다 (#1021)
NODE_JS = (
    "const ps=JSON.parse(process.argv[1]);"
    "if(typeof URLPattern!=='function'){process.exit(3)}"
    "console.log(JSON.stringify(ps.map(p=>{try{const u=new URLPattern(p);return [u.protocol,u.hostname,u.port]}"
    "catch(e){return null}})))"
)


def consumer_view(patterns):
    """node 의 URLPattern 으로 만든 [protocol, hostname, port] 목록(예외는 None). node · URLPattern 이 없으면 None"""
    node = os.environ.get("DEVTOOLS_ALLOW_NODE") or "node"
    try:
        r = subprocess.run([node, "-e", NODE_JS, json.dumps(patterns)], capture_output=True, text=True, timeout=30)
        return json.loads(r.stdout) if r.returncode == 0 else None
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None


# URLPattern 은 scheme 의 기본 포트를 빈 값으로 접는다. 뜻이 같으므로 빈 값으로 보고 비교한다
DEFAULT_PORTS = {"http": "80", "ws": "80", "https": "443", "wss": "443", "ftp": "21"}


def consumer_mismatch(pattern, view):
    """소비 측이 만들지 못하거나 스크립트가 본 scheme · 호스트 · 포트와 다르게 해석하면 True"""
    if not isinstance(view, list) or len(view) != 3:
        return True
    g = parse_pattern(pattern)
    scheme = g["scheme"].lower()
    port = "" if g["port"] == DEFAULT_PORTS.get(scheme) else (g["port"] or "")
    return view != [scheme, g["host"].lower(), port]


def config_path():
    return os.environ.get("CLAUDE_CONFIG_JSON") or os.path.expanduser("~/.claude.json")


def load_config():
    try:
        with open(config_path()) as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        print(json.dumps({"status": "error", "step": "config", "message": f"설정 파일을 읽지 못했다: {e}"}, ensure_ascii=False))
        return None


def find_entry(conf, start, server, user_only=False):
    """가장 가까운 로컬 범위 등록, 없으면 사용자 범위 등록을 찾는다."""
    projects = {} if user_only else conf.get("projects", {})
    d = os.path.abspath(start)
    while True:
        entry = projects.get(d, {}).get("mcpServers", {}).get(server)
        if entry:
            return "local", d, entry
        parent = os.path.dirname(d)
        if parent == d:
            break
        d = parent
    entry = conf.get("mcpServers", {}).get(server)
    if entry:
        return "user", None, entry
    return None, None, None


def existing_patterns(args):
    pats = [args[i + 1] for i, a in enumerate(args[:-1]) if a in FLAGS]
    return pats + [a.split("=", 1)[1] for a in args if any(a.startswith(f + "=") for f in FLAGS)]


def ensure_isolated(args):
    """고정 프로필 · 격리 끄기 인자를 걷고 격리 인자가 없으면 패키지 인자 바로 뒤에 넣는다.
    (새 인자, 바꿨는가, 걷은 인자)
    이미 떠 있는 브라우저에 붙는 등록은 호출 전에 거른다."""
    new_args, removed, i = [], [], 0
    while i < len(args):
        a = args[i]
        if a in FIXED_PROFILE or (a == ISOLATED and i + 1 < len(args) and args[i + 1] in ("false", "true")):
            removed += args[i:i + 2]
            i += 2
            continue
        if a in ISOLATED_OFF or any(a.startswith(n + "=") for n in FIXED_PROFILE):
            removed.append(a)
            i += 1
            continue
        new_args.append(a)
        i += 1
    if ISOLATED in new_args:
        return new_args, bool(removed), removed
    pkg = next((i for i, a in enumerate(new_args) if "chrome-devtools-mcp" in a), None)
    new_args.insert(pkg + 1 if pkg is not None else len(new_args), ISOLATED)
    return new_args, True, removed


def has_http_pattern(args):
    return any(p.lower().startswith("http://") for p in existing_patterns(args))


def ensure_https_upgrades_off(args):
    """http 패턴이 있으면 https 자동 전환을 끄는 인자를 맞춘다. (새 인자, 바꿨는가)
    이미 --disable-features 인자가 있으면 그 목록에 빠진 기능 이름만 더한다."""
    if not has_http_pattern(args):
        return args, False
    for i, a in enumerate(args):
        if a.startswith(DISABLE_FEATURES):
            names = [n for n in a[len(DISABLE_FEATURES):].split(",") if n]
            missing = [n for n in HTTPS_UPGRADES if n not in names]
            if not missing:
                return args, False
            return args[:i] + [DISABLE_FEATURES + ",".join(names + missing)] + args[i + 1:], True
    return args + [DISABLE_FEATURES + ",".join(HTTPS_UPGRADES)], True


def https_upgrade_problem(args):
    """http 패턴이 있는데 https 자동 전환 기능을 다 끄지 않은 등록이면 "https-upgrade", 아니면 None.
    한 기능만 끈 이전 등록은 최신 Chrome 이 다른 기능으로 http 를 https 로 바꿔 막힌다 (#1123 후속, #1147)"""
    _, changed = ensure_https_upgrades_off(args)
    return "https-upgrade" if changed else None


def strip_https_upgrades_off(args):
    """https 자동 전환을 끄는 기능 이름을 걷는다. 다른 기능 이름이 남으면 인자를 남긴다."""
    out = []
    for a in args:
        if a.startswith(DISABLE_FEATURES):
            names = [n for n in a[len(DISABLE_FEATURES):].split(",") if n and n not in HTTPS_UPGRADES]
            if names:
                out.append(DISABLE_FEATURES + ",".join(names))
            continue
        out.append(a)
    return out


def remove_patterns(args, patterns):
    """허용 패턴을 걷는다. http 패턴이 하나도 남지 않으면 https 자동 전환 끄기도 걷는다. (새 인자, 걷은 패턴)"""
    out, removed, i = [], [], 0
    while i < len(args):
        a = args[i]
        if a in FLAGS and i + 1 < len(args) and args[i + 1] in patterns:
            removed.append(args[i + 1])
            i += 2
            continue
        flag = next((f for f in FLAGS if a.startswith(f + "=")), None)
        if flag and a[len(flag) + 1:] in patterns:
            removed.append(a[len(flag) + 1:])
            i += 1
            continue
        out.append(a)
        i += 1
    if not has_http_pattern(out):
        out = strip_https_upgrades_off(out)
    return out, removed


def restore_command(scope, project, server, patterns):
    """이번에 더한 패턴만 걷는 명령. 작업이 끝나면 사용자가 실행한다 (#1147)"""
    target = f"--project '{project}'" if scope == "local" else "--user"
    quoted = " ".join(f"'{p}'" for p in patterns)
    return f"python3 {SELF} {target} --server {server} --remove {quoted}"


def glob_stripped(pattern):
    """끝이 `/` 인 패턴: 셸이 끝의 `*` 를 파일 이름 확장으로 지운 채 저장된 것일 수 있다"""
    return pattern.endswith("/")


def all_entries(conf, server):
    """(scope, project, entry) 를 로컬 범위 전부, 사용자 범위 순으로 낸다."""
    for d, p in sorted(conf.get("projects", {}).items()):
        entry = p.get("mcpServers", {}).get(server)
        if entry:
            yield "local", d, entry
    entry = conf.get("mcpServers", {}).get(server)
    if entry:
        yield "user", None, entry


# 사용자에게 건네는 경로는 버전 없는 고정 경로다. 캐시 경로는 갱신 뒤 낡고, 플러그인 경로 변수는
# 셸에 없다. 고정 경로는 SessionStart 가 활성 버전으로 유지한다 (scripts/pre-tool-use.mjs 와 같음)
SELF = os.environ.get("DEVTOOLS_ALLOW_SELF") or "~/.claude/ops-agent/current/scripts/devtools-allow.py"


def check(conf, server):
    entries = list(all_entries(conf, server))
    if not entries:
        print(json.dumps({"status": "none", "message": f"{server} 등록이 없다"}, ensure_ascii=False))
        return 2
    missing, stale = [], []
    for scope, project, entry in entries:
        problem = isolation_problem(entry.get("args", [])) or https_upgrade_problem(entry.get("args", []))
        if not problem:
            continue
        if project and not os.path.isdir(project):
            # 지워진 디렉토리의 등록은 어느 세션도 띄우지 않는다. 고칠 명령도 통하지 않으므로 막지 않는다
            stale.append({"scope": scope, "project": project})
            continue
        item = {"scope": scope, "project": project, "problem": problem}
        if problem == "connect":
            where = f"cd '{project}' && " if project else ""
            item["fix"] = f"{where}claude mcp remove {server} -s {scope}"
            item["message"] = "이미 떠 있는 브라우저에 붙는 등록이다. 지운 뒤 의존 확인의 install 명령으로 격리 등록을 다시 만든다"
        else:
            target = f"--project '{project}'" if project else "--user"
            item["fix"] = f"python3 {SELF} {target} --server {server}"
            if problem == "https-upgrade":
                item["message"] = "http 패턴이 있는데 https 자동 전환을 다 끄지 않아 http 주소가 https 로 바뀌어 막힌다. 다시 등록하면 두 기능을 모두 끈다"
        missing.append(item)
    out = {"checked": len(entries)}
    if len(stale) == len(entries):
        print(json.dumps({"status": "none", "message": f"쓸 수 있는 {server} 등록이 없다", "stale": stale}, ensure_ascii=False))
        return 2
    if stale:
        out["stale"] = stale
    if missing:
        print(json.dumps({"status": "missing", "missing": missing, **out}, ensure_ascii=False))
        return 1
    print(json.dumps({"status": "ok", **out}, ensure_ascii=False))
    return 0


def add_patterns(args, patterns):
    have = existing_patterns(args)
    added, already = [], []
    new_args = list(args)
    for p in patterns:
        if p in have or p in added:
            already.append(p)
            continue
        new_args += [FLAG, p]
        added.append(p)
    return new_args, added, already


LANG_ARGS = ("--chromeArg=--lang=", "--chromeArg=--accept-lang=")


def with_lang(args, code):
    """언어 인자를 걷고 code 로 다시 넣는다. accept-lang 은 지역 부호가 있으면 언어 부호도 함께 둔다."""
    base = [a for a in args if not a.startswith(LANG_ARGS)]
    accept = code if "-" not in code else f"{code},{code.split('-')[0]}"
    return base + [f"--chromeArg=--lang={code}", f"--chromeArg=--accept-lang={accept}"]


def register_lang(a, conf):
    import re
    if not re.fullmatch(r"[a-z]{2,3}(-[A-Z]{2})?", a.lang):
        print(json.dumps({"status": "error", "message": f"언어 부호 형식이 아니다: {a.lang} (예: en · ja · en-US)"}, ensure_ascii=False))
        return 1
    scope, project, entry = find_entry(conf, a.project, a.server, a.user)
    if not entry:
        print(json.dumps({"status": "error", "message": f"{a.server} 등록을 찾지 못했다 (로컬 · 사용자 범위)"}, ensure_ascii=False))
        return 2
    if has_flag(entry.get("args", []), CONNECT):
        print(json.dumps({"status": "error", "step": "connect", "message": "이미 떠 있는 브라우저에 붙는 등록은 언어를 바꿀 수 없다"}, ensure_ascii=False))
        return 2
    name = f"{a.server}-{a.lang}"
    args, _, _ = ensure_isolated(entry.get("args", []))
    new_entry = {**entry, "args": with_lang(args, a.lang)}
    if scope == "local":
        current = conf.get("projects", {}).get(project, {}).get("mcpServers", {}).get(name)
    else:
        current = conf.get("mcpServers", {}).get(name)
    out = {"scope": scope, "project": project, "server": name, "args": new_entry["args"]}
    if current == new_entry:
        print(json.dumps({"status": "noop", **out}, ensure_ascii=False))
        return 0
    if a.dry_run:
        print(json.dumps({"status": "dry-run", **out}, ensure_ascii=False))
        return 0
    cwd = project or os.path.expanduser("~")
    if not os.path.isdir(cwd):
        print(json.dumps({"status": "error", "step": "cwd", "message": f"등록 디렉토리가 없다: {cwd}"}, ensure_ascii=False))
        return 2
    if current is not None:
        rc, msg = run_cli(["claude", "mcp", "remove", name, "-s", scope], cwd)
        if rc != 0:
            print(json.dumps({"status": "error", "step": "remove", "message": msg}, ensure_ascii=False))
            return 2
    rc, msg = run_cli(["claude", "mcp", "add-json", name, json.dumps(new_entry), "-s", scope], cwd)
    if rc != 0:
        err = {"status": "error", "step": "add", "message": msg}
        if current is not None:
            # 지운 언어 등록을 원래 값으로 되돌린다 (일반 경로와 같다)
            rrc, _ = run_cli(["claude", "mcp", "add-json", name, json.dumps(current), "-s", scope], cwd)
            err["restored"] = rrc == 0
            if rrc != 0:
                err["original"] = current
        print(json.dumps(err, ensure_ascii=False))
        return 2
    print(json.dumps({"status": "ok", **out, "next": f"/reload-plugins → /mcp → {name} → Reconnect"}, ensure_ascii=False))
    return 0


def run_cli(cmd, cwd):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    return r.returncode, (r.stdout + r.stderr).strip()


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("patterns", nargs="*")
    ap.add_argument("--project", default=os.getcwd())
    ap.add_argument("--server", default="chrome-devtools")
    ap.add_argument("--user", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--lang")
    ap.add_argument("--remove", nargs="+", metavar="PATTERN")
    a = ap.parse_args()

    if a.lang:
        conf = load_config()
        return 2 if conf is None else register_lang(a, conf)

    if a.check:
        conf = load_config()
        return 2 if conf is None else check(conf, a.server)

    if a.remove:
        if a.patterns:
            print(json.dumps({"status": "error", "message": f"--remove 와 추가 패턴을 함께 쓸 수 없다: {a.patterns}"}, ensure_ascii=False))
            return 1
        conf = load_config()
        return 2 if conf is None else remove(a, conf)

    bad = [p for p in a.patterns if "://" not in p]
    if bad:
        print(json.dumps({"status": "error", "message": f"패턴은 scheme 을 포함해야 한다: {bad}"}, ensure_ascii=False))
        return 1
    stripped = [p for p in a.patterns if glob_stripped(p)]
    if stripped:
        print(json.dumps({"status": "error", "step": "glob",
                          "message": f"끝이 `/` 인 패턴은 셸이 끝의 `*` 를 지운 것일 수 있어 받지 않는다. 패턴을 작은따옴표로 감싸 `/*` 로 끝내 다시 건넨다(예: 'http://127.0.0.1:*/*'): {stripped}"},
                         ensure_ascii=False))
        return 1
    broad = [p for p in a.patterns if too_broad(p)]
    if broad:
        print(json.dumps({"status": "error", "step": "broad",
                          "message": f"scheme://호스트[:포트][/경로] 형식이 아니거나 호스트가 고정되지 않은 패턴은 받지 않는다(예: https://*.example.com/* 는 된다): {broad}"},
                         ensure_ascii=False))
        return 1
    if a.patterns:
        views = consumer_view(a.patterns)
        if not isinstance(views, list) or len(views) != len(a.patterns):
            print(json.dumps({"status": "error", "step": "node",
                              "message": "node 의 URLPattern 으로 패턴을 확인할 수 없다. DevTools MCP 를 띄우는 node 가 PATH 에 있어야 한다"},
                             ensure_ascii=False))
            return 2
        bad = [p for p, v in zip(a.patterns, views) if consumer_mismatch(p, v)]
        if bad:
            print(json.dumps({"status": "error", "step": "consumer",
                              "message": f"DevTools MCP 의 URLPattern 이 만들지 못하거나 다르게 해석하는 패턴은 받지 않는다: {bad}"},
                             ensure_ascii=False))
            return 1

    conf = load_config()
    if conf is None:
        return 2
    scope, project, entry = find_entry(conf, a.project, a.server, a.user)
    if not entry:
        print(json.dumps({"status": "error", "message": f"{a.server} 등록을 찾지 못했다 (로컬 · 사용자 범위)"}, ensure_ascii=False))
        return 2

    args = entry.get("args", [])
    if has_flag(args, CONNECT):
        print(json.dumps({"status": "error", "step": "connect", "message": "이미 떠 있는 브라우저에 붙는 등록이라 격리 프로필로 바꿀 수 없다. 지우고 다시 등록한다"}, ensure_ascii=False))
        return 2
    if a.patterns and has_flag(args, BLOCKED):
        print(json.dumps({"status": "error", "step": "blocked", "message": "차단 패턴이 있는 등록에는 허용 패턴을 함께 쓸 수 없다"}, ensure_ascii=False))
        return 2
    new_args, added, already = add_patterns(args, a.patterns)
    new_args, isolated_added, profile_removed = ensure_isolated(new_args)
    new_args, https_off_added = ensure_https_upgrades_off(new_args)
    out = {"scope": scope, "project": project, "added": added, "already": already,
           "isolated_added": isolated_added, "https_upgrade_off_added": https_off_added,
           "profile_removed": profile_removed, "args": new_args}
    if not added and not isolated_added and not https_off_added:
        print(json.dumps({"status": "noop", **out}, ensure_ascii=False))
        return 0
    if a.dry_run:
        print(json.dumps({"status": "dry-run", **out}, ensure_ascii=False))
        return 0

    new_entry = {**entry, "args": new_args}
    cwd = project or os.path.expanduser("~")
    if not os.path.isdir(cwd):
        # 공식 CLI 는 로컬 범위를 실행 디렉토리로 고른다. 지워진 프로젝트에는 다시 등록할 수 없다
        print(json.dumps({"status": "error", "step": "cwd", "message": f"등록 디렉토리가 없다: {cwd}"}, ensure_ascii=False))
        return 2
    rc, msg = run_cli(["claude", "mcp", "remove", a.server, "-s", scope], cwd)
    if rc != 0:
        print(json.dumps({"status": "error", "step": "remove", "message": msg}, ensure_ascii=False))
        return 2
    rc, msg = run_cli(["claude", "mcp", "add-json", a.server, json.dumps(new_entry), "-s", scope], cwd)
    if rc != 0:
        # 지운 등록을 원래 값으로 되돌린다
        rrc, _ = run_cli(["claude", "mcp", "add-json", a.server, json.dumps(entry), "-s", scope], cwd)
        out = {"status": "error", "step": "add", "message": msg, "restored": rrc == 0}
        if rrc != 0:
            out["original"] = entry
        print(json.dumps(out, ensure_ascii=False))
        return 2
    if added and existing_patterns(args):
        out["restore"] = restore_command(scope, project, a.server, added)
    elif added:
        # 더하기 전 허용 패턴이 없었으면 복구가 마지막 패턴 걷기라 거부된다. 그때는 복구 명령을 내지 않는다
        out["restore_note"] = "더하기 전 허용 패턴이 없어 복구 명령을 내지 않는다. 허용 패턴이 0개면 이동 제한이 없다"
    print(json.dumps({"status": "ok", **out, "next": "/mcp → " + a.server + " → Reconnect"}, ensure_ascii=False))
    return 0


def reregister(server, scope, project, entry, new_args):
    """같은 범위에 새 인자로 다시 등록한다. 실패하면 원래 등록으로 되돌린다. (종료 코드, 오류 출력 또는 None)"""
    cwd = project or os.path.expanduser("~")
    if not os.path.isdir(cwd):
        return 2, {"status": "error", "step": "cwd", "message": f"등록 디렉토리가 없다: {cwd}"}
    rc, msg = run_cli(["claude", "mcp", "remove", server, "-s", scope], cwd)
    if rc != 0:
        return 2, {"status": "error", "step": "remove", "message": msg}
    rc, msg = run_cli(["claude", "mcp", "add-json", server, json.dumps({**entry, "args": new_args}), "-s", scope], cwd)
    if rc != 0:
        rrc, _ = run_cli(["claude", "mcp", "add-json", server, json.dumps(entry), "-s", scope], cwd)
        out = {"status": "error", "step": "add", "message": msg, "restored": rrc == 0}
        if rrc != 0:
            out["original"] = entry
        return 2, out
    return 0, None


def remove(a, conf):
    """--remove: 작업 동안 더한 허용 패턴을 걷어 등록을 되돌린다 (#1147)"""
    scope, project, entry = find_entry(conf, a.project, a.server, a.user)
    if not entry:
        print(json.dumps({"status": "error", "message": f"{a.server} 등록을 찾지 못했다 (로컬 · 사용자 범위)"}, ensure_ascii=False))
        return 2
    args = entry.get("args", [])
    new_args, removed = remove_patterns(args, a.remove)
    out = {"scope": scope, "project": project, "removed": removed,
           "missing": [p for p in a.remove if p not in removed], "args": new_args}
    if not removed:
        # 걷은 패턴이 없으면 등록을 건드리지 않는다. https 전환 끄기를 다른 이유로 둔 등록도 그대로 둔다
        print(json.dumps({"status": "noop", **{**out, "args": args}}, ensure_ascii=False))
        return 0
    if not existing_patterns(new_args):
        # 허용 패턴이 하나도 없으면 DevTools MCP 는 이동을 제한하지 않는다. 복구가 접근을 넓히면 안 된다
        print(json.dumps({"status": "error", "step": "last-pattern",
                          "message": "허용 패턴을 모두 걷으면 이동 제한이 사라진다. 마지막 패턴은 걷지 않는다"},
                         ensure_ascii=False))
        return 1
    if new_args == args:
        print(json.dumps({"status": "noop", **out}, ensure_ascii=False))
        return 0
    if a.dry_run:
        print(json.dumps({"status": "dry-run", **out}, ensure_ascii=False))
        return 0
    rc, err = reregister(a.server, scope, project, entry, new_args)
    if err:
        print(json.dumps(err, ensure_ascii=False))
        return rc
    print(json.dumps({"status": "ok", **out, "next": "/mcp → " + a.server + " → Reconnect"}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
