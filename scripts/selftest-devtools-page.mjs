#!/usr/bin/env node
/**
 * selftest-devtools-page.mjs — DevTools MCP 페이지 열기 · 이동 직전 차단 자체 점검 (#1548).
 *
 * `scripts/devtools-page-rules.mjs` · `pre-tool-use.mjs` 의 연결을 고쳤으면 실행한다. 차단은 발동할 때만 드러나
 * 무너지면 격리 컨텍스트로 창이 다시 늘거나 허용 밖 주소가 열려도 신호가 없다.
 * 임시 설정 파일(CLAUDE_CONFIG_JSON)에 로컬 · 사용자 범위 등록을 만들어 훅을 돌린다.
 *
 * 사용: node scripts/selftest-devtools-page.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { spawnSync } from 'child_process';
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { dirname, join } from 'path';
import { fileURLToPath } from 'url';

const here = dirname(fileURLToPath(import.meta.url));
const hook = join(here, 'pre-tool-use.mjs');
let failed = 0;
const report = (ok, name, want, got) => {
  if (!ok) failed++;
  console.log(`${ok ? '  OK' : '  XX'}  ${name} — want ${want}, got ${got}`);
};

const base = realpathSync(mkdtempSync(join(tmpdir(), 'devtools-page-')));
const proj = join(base, 'proj');
const sub = join(proj, 'sub', 'deep');
const nested = join(proj, 'nested');
const nestedDeep = join(nested, 'deep');
const kebab = join(base, 'kebab');
const other = join(base, 'other');
const none = join(base, 'none');
for (const d of [sub, other, none, nestedDeep, kebab]) mkdirSync(d, { recursive: true });

const reg = (...patterns) => ({ type: 'stdio', command: 'npx', args: ['-y', 'chrome-devtools-mcp', '--isolated', ...patterns.flatMap((p) => ['--allowedUrlPattern', p])] });
const conf = {
  projects: {
    [proj]: { mcpServers: { 'chrome-devtools': reg('https://*.example.com/*', 'http://127.0.0.1:*/*'), 'chrome-devtools-en': reg('https://en.example.org/*') } },
    [none]: { mcpServers: { 'chrome-devtools': { type: 'stdio', command: 'npx', args: ['-y', 'chrome-devtools-mcp', '--isolated'] } } },
    [nested]: { mcpServers: { 'chrome-devtools': reg('https://nested.example.io/*') } },
    [kebab]: { mcpServers: { 'chrome-devtools': { type: 'stdio', command: 'npx', args: ['-y', 'chrome-devtools-mcp', '--isolated', '--allowed-url-pattern', 'https://kebab.example.io/*', '--allowedUrlPattern', 'wss://kebab.example.io/*'] } } },
  },
  mcpServers: { 'chrome-devtools': { type: 'stdio', command: 'npx', args: ['-y', 'chrome-devtools-mcp', '--isolated', '--allowedUrlPattern=https://user.example.net/*'] } },
};
const confPath = join(base, 'claude.json');
writeFileSync(confPath, JSON.stringify(conf));

// 바깥 세션의 시작 디렉토리가 섞이지 않게 지운다. 사례마다 필요하면 넘긴다
const baseEnv = { ...process.env };
delete baseEnv.CLAUDE_PROJECT_DIR;

// 실행 중인 MCP 는 ps 로 찾는다. 이 컴퓨터의 진짜 프로세스가 섞이지 않게 가짜 ps 를 PATH 앞에 둔다.
// $PPID 는 ps 를 부른 훅이고, 900 이 세션(claude), 그 자식이 MCP 다
const bin = join(base, 'bin');
mkdirSync(bin);
writeFileSync(join(bin, 'ps'), '#!/bin/sh\n[ -n "$FAKE_PS_FAIL" ] && exit 1\necho "$PPID 900 node hook"\necho "900 1 claude"\nprintf "%s\\n" "$FAKE_PS"\n');
chmodSync(join(bin, 'ps'), 0o755);
baseEnv.PATH = `${bin}:${process.env.PATH}`;
const mcp = (pid, ppid, ...patterns) => `${pid} ${ppid} npm exec chrome-devtools-mcp@1.9.0 --isolated ${patterns.map((p) => `--allowedUrlPattern ${p}`).join(' ')}`;

function run(name, toolName, toolInput, cwd, want, mark, env = {}) {
  const res = spawnSync('node', [hook], {
    input: JSON.stringify({ tool_name: toolName, tool_input: toolInput, cwd, session_id: 'selftest', tool_use_id: 'now' }),
    encoding: 'utf8', timeout: 30000,
    env: { ...baseEnv, HOME: base, CLAUDE_CONFIG_JSON: confPath, OPS_AGENT_FLOW_ENTRY_DISABLE: '1', OPS_AGENT_FORBIDDEN_WORDS_DISABLE: '1', ...env },
  });
  let hs = {};
  try { hs = JSON.parse((res.stdout || '').trim()).hookSpecificOutput || {}; } catch { /* 출력 없음 */ }
  const reason = hs.permissionDecisionReason || '';
  const got = hs.permissionDecision === 'deny' && reason.includes(mark) ? 'deny' : 'pass';
  report(got === want, name, want, got);
  return reason;
}

const ISO = '격리 컨텍스트 차단';
const OUT = '허용 URL 밖';
const NP = 'mcp__chrome-devtools__new_page';
const NAV = 'mcp__chrome-devtools__navigate_page';

run('isolatedContext 를 준 new_page 는 차단', NP, { url: 'https://a.example.com/', isolatedContext: 's1' }, proj, 'deny', ISO);
run('isolatedContext 는 허용 URL 과 무관하게 차단 (등록 없는 디렉토리)', NP, { url: 'https://x.test/', isolatedContext: 's1' }, base, 'deny', ISO);
run('허용 URL 안의 new_page 는 통과', NP, { url: 'https://a.example.com/x' }, proj, 'pass', OUT);
run('하위 디렉토리도 가장 가까운 로컬 등록을 쓴다', NP, { url: 'https://a.example.com/x' }, sub, 'pass', OUT);
const r = run('허용 URL 밖 new_page 는 차단', NP, { url: 'https://docs.other.com/page?q=1' }, sub, 'deny', OUT);
report(r.includes(`--project ${proj}`) && r.includes("'https://docs.other.com/*'"), '차단 메시지에 등록 디렉토리와 호스트 패턴을 담은 허용 명령을 싣는다', true, r.includes(`--project ${proj}`) && r.includes("'https://docs.other.com/*'"));
report(r.includes('Reconnect'), '차단 메시지에 다시 연결 안내를 싣는다', true, r.includes('Reconnect'));
run('허용 URL 밖 navigate_page 도 차단', NAV, { type: 'url', url: 'https://docs.other.com/' }, proj, 'deny', OUT);
run('type 없는 navigate_page 의 url 도 본다', NAV, { url: 'https://docs.other.com/' }, proj, 'deny', OUT);
run('뒤로 · 새로고침은 통과', NAV, { type: 'reload' }, proj, 'pass', OUT);
run('포트 와일드카드 http 패턴 안은 통과', NP, { url: 'http://127.0.0.1:4173/' }, proj, 'pass', OUT);
run('about:blank 는 통과', NAV, { type: 'url', url: 'about:blank' }, proj, 'pass', OUT);
const en = run('서버 이름별 등록을 쓴다 (-en 서버)', 'mcp__chrome-devtools-en__new_page', { url: 'https://a.example.com/' }, proj, 'deny', OUT);
report(en.includes('--server chrome-devtools-en'), '기본 아닌 서버는 허용 명령에 --server 를 싣는다', true, en.includes('--server chrome-devtools-en'));
run('로컬 등록이 없으면 사용자 범위 등록을 쓴다 (= 형식 인자)', NP, { url: 'https://user.example.net/a' }, other, 'pass', OUT);
const u = run('사용자 범위 등록 밖은 차단', NP, { url: 'https://docs.other.com/' }, other, 'deny', OUT);
report(!u.includes('--project'), '사용자 범위 등록이면 --project 를 싣지 않는다', true, !u.includes('--project'));
run('허용 패턴이 없는 등록은 판정하지 않는다', NP, { url: 'https://docs.other.com/' }, none, 'pass', OUT);
run('가장 가까운 로컬 등록을 쓴다 (조상 등록의 패턴은 보지 않음)', NP, { url: 'https://a.example.com/x' }, nestedDeep, 'deny', OUT);
run('가장 가까운 로컬 등록의 패턴은 통과', NP, { url: 'https://nested.example.io/x' }, nestedDeep, 'pass', OUT);
run('케밥 표기 허용 패턴도 읽는다', NP, { url: 'https://kebab.example.io/x' }, kebab, 'pass', OUT);
run('두 표기가 섞인 등록 밖은 차단', NP, { url: 'https://docs.other.com/' }, kebab, 'deny', OUT);
run('wss 허용 패턴 안은 통과', NAV, { url: 'wss://kebab.example.io/socket' }, kebab, 'pass', OUT);
run('ws · wss 도 허용 밖이면 차단', NAV, { url: 'wss://docs.other.com/socket' }, kebab, 'deny', OUT);
run('ws 도 허용 밖이면 차단', NAV, { url: 'ws://docs.other.com/socket' }, kebab, 'deny', OUT);
run('어느 범위에도 등록이 없는 서버는 판정하지 않는다', 'mcp__chrome-devtools-ja__new_page', { url: 'https://docs.other.com/' }, proj, 'pass', OUT);
const moved = run('작업 디렉토리를 옮겨도 세션 시작 디렉토리의 등록을 쓴다', NP, { url: 'https://user.example.net/a' }, other, 'deny', OUT, { CLAUDE_PROJECT_DIR: proj });
report(moved.includes(`--project ${proj}`), '옮긴 뒤 안내 명령의 --project 는 시작 디렉토리 등록', true, moved.includes(`--project ${proj}`));
run('시작 디렉토리 등록 안의 주소는 옮긴 디렉토리와 무관하게 통과', NP, { url: 'https://a.example.com/x' }, other, 'pass', OUT, { CLAUDE_PROJECT_DIR: proj });
// 다시 연결하기 전 (#1597): 등록에는 있지만 실행 중인 MCP 는 시작할 때 읽은 목록만 안다
const OLD = '다시 연결 전';
const page = { url: 'https://a.example.com/x' };
const stale = run('등록에만 있고 실행 중인 MCP 가 아직 읽지 않은 주소는 차단', NP, page, proj, 'deny', OLD, { FAKE_PS: mcp(901, 900, 'https://before.test/*') });
report(stale.includes('/mcp → chrome-devtools → Reconnect') && !stale.includes('devtools-allow.py'), '다시 연결만 안내하고 허용 명령은 다시 싣지 않는다', true, stale.includes('/mcp → chrome-devtools → Reconnect') && !stale.includes('devtools-allow.py'));
run('navigate_page 도 같다', NAV, page, proj, 'deny', OLD, { FAKE_PS: mcp(901, 900, 'https://before.test/*') });
run('다시 연결해 새 목록을 읽었으면 통과', NP, page, proj, 'pass', OLD, { FAKE_PS: mcp(902, 900, 'https://before.test/*', 'https://*.example.com/*') });
run('다른 세션의 MCP 는 보지 않는다', NP, page, proj, 'pass', OLD, { FAKE_PS: `800 1 claude\n${mcp(801, 800, 'https://before.test/*')}` });
run('언어별 서버 가운데 하나라도 읽었으면 통과', NP, page, proj, 'pass', OLD, { FAKE_PS: `${mcp(901, 900, 'https://before.test/*')}\n${mcp(903, 900, 'https://*.example.com/*')}` });
run('허용 패턴 없이 실행 중이면 판정하지 않는다', NP, page, proj, 'pass', OLD, { FAKE_PS: '901 900 npm exec chrome-devtools-mcp@1.9.0 --isolated' });
run('실행 중인 MCP 가 없으면 판정하지 않는다', NP, page, proj, 'pass', OLD);
run('ps 가 실패하면 판정하지 않는다', NP, page, proj, 'pass', OLD, { FAKE_PS_FAIL: '1' });
run('등록에도 없는 주소는 허용 명령부터 안내한다', NP, { url: 'https://docs.other.com/' }, proj, 'deny', OUT, { FAKE_PS: mcp(901, 900, 'https://before.test/*') });
run('DevTools 가 아닌 도구는 통과', 'mcp__other__new_page', { url: 'https://docs.other.com/', isolatedContext: 'x' }, proj, 'pass', ISO);
run('비활성 플래그면 통과', NP, { url: 'https://a.example.com/', isolatedContext: 's1' }, proj, 'pass', ISO, { OPS_AGENT_DEVTOOLS_PAGE_DISABLE: '1' });
run('설정 파일이 없으면 허용 URL 은 판정하지 않는다', NP, { url: 'https://docs.other.com/' }, proj, 'pass', OUT, { CLAUDE_CONFIG_JSON: join(base, 'missing.json') });

console.log(failed ? `FAIL ${failed}` : 'PASS');
process.exit(failed ? 1 : 0);
