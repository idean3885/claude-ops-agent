/**
 * devtools-page-rules.mjs — DevTools MCP 페이지 열기 · 이동 직전 판정 (#1548). pre-tool-use.mjs 가 쓴다.
 *
 * 세션 격리는 등록의 `--isolated` 가 맡는다(세션마다 MCP 서버가 임시 프로필로 브라우저를 따로 띄움).
 * `new_page` 에 `isolatedContext` 를 주면 같은 브라우저에 새 브라우저 컨텍스트, 곧 새 창이 하나 더 생긴다.
 * 허용 URL 밖 주소는 MCP 가 페이지를 연 뒤에 막아 빈 창이 남는다. 절차 문서(docs/browser.md)는 이 둘을 정하지만
 * 문서를 건너뛰고 바로 호출하면 지켜지지 않아 호출 직전에 막는다.
 *
 * 허용 URL 은 MCP 와 같은 자리에서 읽는다: 세션 시작 디렉토리(호출자가 CLAUDE_PROJECT_DIR 을 넘김, 없으면 cwd)에서 위로 올라가며 그 서버를 로컬 범위로 등록한 가장 가까운
 * 프로젝트, 없으면 사용자 범위 등록(devtools-allow.py 의 find_entry 와 같은 순서). 대조는 MCP 와 같은 해석기(URLPattern)로 한다.
 * 등록을 찾지 못했거나 허용 패턴이 없으면 판정하지 않는다(MCP 도 막지 않는다).
 *
 * 등록이 허용해도 실행 중인 MCP 는 시작할 때 읽은 목록만 안다. 허용 명령 뒤 다시 연결하지 않고 열면 매번 막히므로,
 * 이 세션이 띄운 MCP 의 실행 인자까지 대조한다 (#1597).
 */
import { execFileSync } from 'child_process';
import { existsSync, readFileSync } from 'fs';
import { homedir } from 'os';
import { dirname, join, resolve } from 'path';

const TOOL = /^mcp__(chrome-devtools(?:-[a-z0-9]+)?)__(new_page|navigate_page)$/;
// devtools-allow.py 의 FLAGS 와 같은 두 표기
const FLAGS = ['--allowedUrlPattern', '--allowed-url-pattern'];
const ALLOW_CMD = 'python3 ~/.claude/ops-agent/current/scripts/devtools-allow.py';

function configPath() {
  return process.env.CLAUDE_CONFIG_JSON || join(homedir(), '.claude.json');
}

/** 가장 가까운 로컬 범위 등록, 없으면 사용자 범위 등록. { dir, args } 또는 null */
export function findRegistration(conf, start, server) {
  const projects = conf.projects || {};
  let d = resolve(start || '.');
  for (;;) {
    const entry = ((projects[d] || {}).mcpServers || {})[server];
    if (entry) return { dir: d, args: entry.args || [] };
    const up = dirname(d);
    if (up === d) break;
    d = up;
  }
  const entry = (conf.mcpServers || {})[server];
  return entry ? { dir: null, args: entry.args || [] } : null;
}

export function patternsOf(args) {
  const out = [];
  args.forEach((a, i) => {
    for (const f of FLAGS) {
      if (a === f && i + 1 < args.length) out.push(args[i + 1]);
      else if (a.startsWith(f + '=')) out.push(a.slice(f.length + 1));
    }
  });
  return out;
}

function allowed(url, patterns) {
  return patterns.some((p) => {
    try { return new URLPattern(p).test(url); } catch { return false; }
  });
}

/**
 * 이 세션이 띄운 DevTools MCP 마다 시작할 때 읽은 허용 패턴. 찾지 못하면 빈 배열.
 * 훅과 MCP 는 같은 세션 프로세스 아래에 있어, 훅의 조상을 부모로 둔 것만 본다. 다른 세션의 MCP 는 섞이지 않는다.
 */
function runningPatterns() {
  let text;
  try { text = execFileSync('ps', ['-axww', '-o', 'pid=,ppid=,command='], { encoding: 'utf8', timeout: 3000, maxBuffer: 16 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] }); } catch { return []; }
  const procs = new Map();
  for (const line of text.split('\n')) {
    const m = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line);
    if (m) procs.set(m[1], { ppid: m[2], command: m[3] });
  }
  const ancestors = new Set();
  for (let pid = String(process.pid); procs.has(pid) && !ancestors.has(pid) && pid !== '1'; pid = procs.get(pid).ppid) ancestors.add(pid);
  return [...procs.values()]
    .filter((p) => ancestors.has(p.ppid) && p.command.includes('chrome-devtools-mcp'))
    .map((p) => patternsOf(p.command.split(/\s+/)))
    .filter((patterns) => patterns.length > 0);
}

/**
 * 막을 사유 또는 null.
 * @param {string} toolName
 * @param {object} toolInput
 * @param {string} cwd 등록을 찾기 시작할 디렉토리. 세션 시작 디렉토리를 넘긴다 (#1550)
 * @param {object} [conf] 설정 (테스트용. 없으면 설정 파일을 읽는다)
 */
export function devtoolsPageViolation(toolName, toolInput, cwd, conf) {
  const m = TOOL.exec(toolName || '');
  if (!m) return null;
  const [, server, tool] = m;
  const input = toolInput || {};

  if (tool === 'new_page' && input.isolatedContext) {
    return '[ops-agent DevTools · 격리 컨텍스트 차단] 세션 격리는 등록의 --isolated 가 이미 맡는다. '
      + 'isolatedContext 를 주면 같은 브라우저에 새 창이 하나 더 생긴다. '
      + 'isolatedContext 없이 연다. 시작 때 생긴 빈 탭(about:blank)이 있으면 새 페이지 대신 navigate_page 로 그 탭에서 이동한다 (docs/browser.md)';
  }

  const url = tool === 'new_page' ? input.url : ((input.type || 'url') === 'url' ? input.url : null);
  if (typeof url !== 'string' || !/^(?:https?|wss?):\/\//i.test(url)) return null;

  if (!conf) {
    const p = configPath();
    if (!existsSync(p)) return null;
    try { conf = JSON.parse(readFileSync(p, 'utf8')); } catch { return null; }
  }
  const reg = findRegistration(conf, cwd, server);
  if (!reg) return null;
  const patterns = patternsOf(reg.args);
  if (patterns.length === 0) return null;
  if (allowed(url, patterns)) {
    const running = runningPatterns();
    if (running.length === 0 || running.some((ps) => allowed(url, ps))) return null;
    return `[ops-agent DevTools · 다시 연결 전] ${url} 은 허용 목록에 들어갔지만 실행 중인 ${server} 가 아직 읽지 않았다. 열면 막힌다. `
      + `사용자에게 다시 연결(/mcp → ${server} → Reconnect)만 요청하고, 연결했다는 답을 받은 뒤에 연다. 허용 명령은 이미 실행됐으니 다시 요청하지 않는다 (docs/browser.md)`;
  }

  let suggest;
  try { const u = new URL(url); suggest = `${u.protocol}//${u.host}/*`; } catch { return null; }
  const project = reg.dir ? ` --project ${reg.dir}` : '';
  const serverOpt = server === 'chrome-devtools' ? '' : ` --server ${server}`;
  return `[ops-agent DevTools · 허용 URL 밖] ${url} 은 이 세션의 ${server} 허용 URL 에 없다. 열면 MCP 가 막고 빈 창이 남는다. `
    + `사용자에게 아래 한 줄과 다시 연결(/mcp → ${server} → Reconnect)을 한 번에 요청한다 (docs/browser.md):\n`
    + `! ${ALLOW_CMD}${project}${serverOpt} '${suggest}'`;
}
