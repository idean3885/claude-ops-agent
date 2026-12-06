/**
 * access-targets-rules.mjs — 접근 대상 허용 목록 판정 (#1327).
 *
 * 클러스터 · 원격 호스트 · DB 를 겨냥한 Bash 명령을 사용자가 등록한 대상과 허용 범위 안에서만 통과시킨다.
 * 조회도 대상이다. 운영 환경은 조회만 해도 접근 기록이 남고, 고객 영역은 여러 곳에 흩어져 있어
 * 금지 목록은 하나를 빠뜨리면 지울 수 없는 기록이 남는다. 허용 목록은 빠뜨려도 한 번 막히고 등록으로 넓힌다.
 * 흐름은 레포 허용 목록(repo-allowlist-rules.mjs)과 같다: 목록 파일 · 파일 없으면 판정 안 함 · 목록 파일 쓰기 차단.
 *
 * 목록 파일: ~/.claude/ops-agent/access-targets.local.json (테스트는 OPS_AGENT_ACCESS_TARGETS 로 경로를 바꾼다)
 *   { "kube": [ { "kubeconfig": "~/.kube/config-a" | "context": "ctx-a", "mode": "all" | "scoped",
 *                 "namespaces": ["ns1"], "clusterResources": ["nodes"] } ],
 *     "ssh":  [ { "host": "bastion.example.com" } ],
 *     "db":   [ { "host": "db.example.com", "mode": "all" | "scoped", "schemas": ["app"] } ] }
 *   어느 항목이든 "stopped": { "since": "2026-11-25", "reason": "DB · 노드 전체 중지", "source": "<근거 자산>" } 를 두면
 *   그 대상을 겨냥한 명령은 범위 · 긴급 갈래와 무관하게 실행 전에 거절한다 (#1338). 꺼진 대상에 접속을 시도하지 않고 차선책으로 넘어가게 한다
 * 예시는 templates/access-targets.example.json.
 *
 * 훅은 매 도구 호출마다 돈다. 하위 프로세스를 띄우지 않고 파일만 읽는다 (kubeconfig 의 current-context 줄).
 */
import { readFileSync, readdirSync, realpathSync } from 'fs';
import { isAbsolute, join, resolve } from 'path';
import { homedir } from 'os';
import { segmentsOf, tokenize } from './repo-allowlist-rules.mjs';

export const ACCESS_TARGETS_FILE_RE = /(?:^|[\\/])access-targets(?:\.local)?\.json$/;
export const DENY_HEADER = '[ops-agent 접근 대상 허용 목록 · 차단]';
export const EMERGENCY_SCOPE = 'access-emergency';
const REGISTER_SCRIPT_RE = /(?:^|\/)access-targets[\w.-]*\.sh$/;
const LIST_DISPLAY = '~/.claude/ops-agent/access-targets.local.json';
// 긴급 갈래 개방 명령. `on` 은 열려 있던 갈래를 대체하므로, 이 개방 뒤에도 필요한 갈래(지금 열린 갈래 ·
// 같은 명령이 이어서 거칠 한시 권한 갈래)를 함께 싣는다. 따로 열면 앞 갈래가 닫혀 사람이 개방 명령을 다시 친다 (#1418).
const emergencyCmd = (carry = []) =>
  `\`! bash ~/.claude/ops-agent/current/scripts/action-gate-allow.sh on ${[EMERGENCY_SCOPE, ...carry.filter(s => s !== EMERGENCY_SCOPE)].join(',')}\``;

const REASON_TEXT = { unlisted: '등록되지 않은 대상', outside: '허용 범위 밖', unscoped: '범위 미지정', stopped: '중지된 대상' };
const KIND_TEXT = { kube: '클러스터', ssh: '원격 호스트', db: 'DB' };

export function accessTargetsPath() {
  return process.env.OPS_AGENT_ACCESS_TARGETS || join(homedir(), '.claude', 'ops-agent', 'access-targets.local.json');
}

const expandHome = p => (p === '~' ? homedir() : p.startsWith('~/') ? join(homedir(), p.slice(2)) : p);
const hasShellExpr = t => /[$`*?]/.test(t);
const tildePath = p => { const h = homedir(); return p.startsWith(h + '/') ? '~' + p.slice(h.length) : p; };
// 실제 경로로 맞춘다. 없는 파일은 펼친 절대 경로 그대로 둔다.
function realPath(p, cwd) {
  const e = expandHome(p);
  const abs = isAbsolute(e) ? e : resolve(cwd || process.cwd(), e);
  try { return realpathSync(abs); } catch { return abs; }
}

// mode 가 all 이 아니면 범위로 본다. 빠뜨린 mode 가 전체 허용으로 읽히면 허용 목록이 금지 목록처럼 샌다.
const modeOf = m => (m === 'all' ? 'all' : 'scoped');
const strSet = xs => new Set((Array.isArray(xs) ? xs : []).map(String));
// 중지 표시는 사유가 있어야 한다. 사유 없는 표시는 무엇을 피해 갈지 알려 주지 못해 표시로 보지 않는다
const stoppedOf = e => (e.stopped && typeof e.stopped === 'object' && typeof e.stopped.reason === 'string' && e.stopped.reason
  ? { since: String(e.stopped.since || ''), reason: e.stopped.reason, source: String(e.stopped.source || '') } : null);
const stoppedDetail = st => [st.since && `${st.since} 부터`, st.reason, st.source && `근거 ${st.source}`].filter(Boolean).join(' · ');

export function loadAccessTargets(path = accessTargetsPath()) {
  let raw;
  try { raw = readFileSync(path, 'utf8'); } catch { return null; }
  const j = JSON.parse(raw); // 깨진 목록은 조용히 무시하지 않는다. 호출부가 오류로 알린다
  const arr = xs => (Array.isArray(xs) ? xs.filter(x => x && typeof x === 'object') : []);
  return {
    kube: arr(j.kube).map(e => ({
      kubeconfig: typeof e.kubeconfig === 'string' && e.kubeconfig ? realPath(e.kubeconfig) : null,
      context: typeof e.context === 'string' && e.context ? e.context : null,
      mode: modeOf(e.mode),
      namespaces: strSet(e.namespaces),
      clusterResources: strSet(e.clusterResources),
      stopped: stoppedOf(e),
    })).filter(e => e.kubeconfig || e.context),
    ssh: arr(j.ssh).filter(e => typeof e.host === 'string' && e.host).map(e => ({ host: e.host.toLowerCase(), stopped: stoppedOf(e) })),
    db: arr(j.db).filter(e => typeof e.host === 'string' && e.host).map(e => ({
      host: e.host.toLowerCase(), mode: modeOf(e.mode), schemas: strSet(e.schemas), stopped: stoppedOf(e),
    })),
  };
}

// ─── 등록 안내 ───

function toolkitRoots() {
  const env = process.env.OPS_AGENT_TOOLKIT_ROOTS;
  if (env !== undefined) return env.split(':').filter(Boolean);
  return [join(homedir(), '.claude', 'toolkits')];
}

/** 설치된 등록 스크립트(<루트>/<저장소>/scripts/access-targets*.sh) 경로들. 없으면 빈 배열. */
export function findRegisterScripts(roots = toolkitRoots()) {
  const found = [];
  for (const root of roots) {
    let kits = [];
    try { kits = readdirSync(root); } catch { continue; }
    for (const kit of kits.sort()) {
      const dir = join(root, kit, 'scripts');
      let names = [];
      try { names = readdirSync(dir); } catch { continue; }
      for (const n of names.sort()) if (REGISTER_SCRIPT_RE.test(n)) found.push(join(dir, n));
    }
  }
  return found;
}

/** 차단 안내의 두 길: 등록 · 긴급 갈래. 설치된 등록 스크립트가 있으면 목록 파일 대신 그 명령을 안내한다. */
export function registerHint(scripts = findRegisterScripts(), carry = []) {
  const register = scripts.length
    ? `사용자가 설치된 등록 명령으로 대상 · 범위를 등록합니다(인자는 그 스크립트 사용법을 따릅니다): ${scripts.map(p => `\`! bash ${tildePath(p)}\``).join(' · ')}`
    : `사용자가 목록 파일(${LIST_DISPLAY})에 대상 · 범위를 등록합니다. 어시스턴트는 그 파일을 쓰지 않고 조회만 합니다.`;
  return '두 길이 있고 실행은 사용자가 합니다. 어시스턴트는 아래를 제시하고 기다립니다.\n'
    + `  1. ${register}\n`
    + (carry.length
      ? `  2. 긴급 조회면 ${emergencyCmd(carry)} (all 에 포함되지 않습니다. 이미 열린 갈래와 이 명령이 이어서 거칠 한시 권한 갈래(${carry.join(',')})를 함께 담아 이 한 줄로 모두 열립니다. 함께 열면 개방 시간은 30분입니다)`
      : `  2. 긴급 조회면 ${emergencyCmd()} (기본 15분, all 에 포함되지 않습니다. 쓰기 · exec 는 기존 한시 권한 갈래를 따로 거칩니다)`);
}

/** 등록 스크립트(access-targets*.sh)를 조회(list) 밖의 인자로 실행하는 Bash 명령인지. */
export function runsRegisterScript(command) {
  for (const seg of segmentsOf(command || '')) {
    const words = seg.filter(t => typeof t === 'string');
    let i = 0;
    while (i < words.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(words[i]) || /^(?:sudo|env|command|exec|time|nohup|bash|sh|zsh)$/.test(words[i]))) i++;
    if (i < words.length && REGISTER_SCRIPT_RE.test(words[i]) && words[i + 1] !== 'list') return true;
  }
  return false;
}

// ─── 명령 해석 ───

const ASSIGN_RE = /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/s;

// 세그먼트 앞의 대입 · sudo · env 같은 감싸는 명령을 떼어 { env, words } 로 돌려준다.
function unwrap(words) {
  const env = {};
  const w = words.slice();
  for (;;) {
    let m;
    if (w.length && (m = w[0].match(ASSIGN_RE))) { env[m[1]] = m[2]; w.shift(); continue; }
    if (w[0] === 'sudo') {
      w.shift();
      while (w.length && w[0].startsWith('-')) { const o = w.shift(); if (/^-[ugCDhpRrt]$/.test(o)) w.shift(); }
      continue;
    }
    if (w[0] === 'env') {
      w.shift();
      while (w.length && w[0].startsWith('-')) { const o = w.shift(); if (/^(?:-u|--unset|-C|--chdir)$/.test(o)) w.shift(); }
      continue;
    }
    if (/^(?:command|exec|time|nohup)$/.test(w[0] || '')) { w.shift(); continue; }
    break;
  }
  return { env, words: w };
}

/**
 * getopt 모양 해석. shortValue 는 값을 받는 한 글자 옵션, optionalValue 는 붙여 쓸 때만 값을 받는 옵션(mysql -p),
 * longValue 는 `--x y` 처럼 다음 낱말을 값으로 받는 긴 옵션이다. { opts: [[이름, 값]], pos } 를 돌려준다.
 */
function getopt(args, shortValue, longValue, optionalValue = '') {
  const opts = [];
  const pos = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') { pos.push(...args.slice(i + 1)); break; }
    if (a.startsWith('--')) {
      const eq = a.indexOf('=');
      if (eq > 0) opts.push([a.slice(0, eq), a.slice(eq + 1)]);
      else if (longValue.has(a)) opts.push([a, args[++i] ?? '']);
      else opts.push([a, true]);
      continue;
    }
    if (a.startsWith('-') && a.length > 1) {
      for (let k = 1; k < a.length; k++) {
        const c = a[k];
        const rest = a.slice(k + 1);
        if (shortValue.includes(c)) { opts.push(['-' + c, rest || (args[++i] ?? '')]); break; }
        if (optionalValue.includes(c)) { opts.push(['-' + c, rest || true]); break; }
        opts.push(['-' + c, true]);
      }
      continue;
    }
    pos.push(a);
  }
  return { opts, pos };
}

const optValues = (opts, ...names) => opts.filter(([n]) => names.includes(n)).map(([, v]) => v).filter(v => typeof v === 'string');

// ─── kube ───

// kubectl 의 값을 받는 플래그. 리소스 위치 인자를 찾는 데만 쓴다. 모르는 플래그가 값을 삼키면 리소스를 못 찾아 막는 쪽으로 간다.
const KUBECTL_VALUE_FLAGS = new Set([
  '-n', '--namespace', '--context', '--cluster', '--user', '--kubeconfig', '-o', '--output', '-l', '--selector',
  '--field-selector', '-f', '--filename', '-k', '--kustomize', '-s', '--server', '--token', '--as', '--as-group', '--as-uid',
  '--cache-dir', '--request-timeout', '-c', '--container', '--sort-by', '-L', '--label-columns', '--template',
  '--since', '--since-time', '--tail', '--certificate-authority', '--client-certificate', '--client-key',
  '--tls-server-name', '-v', '--v', '--chunk-size', '--for', '--timeout', '--type', '--field-manager', '--subresource', '--raw',
]);
// 클러스터에 닿지 않는 하위 명령. 로컬 설정 · 도움말만 다룬다
const KUBECTL_LOCAL = new Set(['config', 'completion', 'help', 'plugin', 'kustomize', 'options']);

function parseKubectl(args) {
  const flags = {};
  const pos = [];
  let allNs = false;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') break;
    let name = a;
    let val;
    const eq = a.indexOf('=');
    if (a.startsWith('--') && eq > 0) { name = a.slice(0, eq); val = a.slice(eq + 1); }
    else if (/^-[A-Za-z]./.test(a) && !a.startsWith('--')) {
      // -nfoo · -n=foo
      name = a.slice(0, 2);
      if (KUBECTL_VALUE_FLAGS.has(name)) val = a.slice(2).replace(/^=/, '');
      else name = a;
    }
    if (name === '-A' || name === '--all-namespaces') { allNs = val === undefined || val !== 'false'; continue; }
    if (a.startsWith('-')) {
      if (KUBECTL_VALUE_FLAGS.has(name)) {
        if (val === undefined) val = args[++i];
        (flags[name] ||= []).push(val ?? '');
      }
      continue;
    }
    pos.push(a);
  }
  const last = (...ns) => { for (const n of ns) if (flags[n]) return flags[n][flags[n].length - 1]; return undefined; };
  return {
    verb: pos[0], resource: pos[1],
    kubeconfig: last('--kubeconfig'), context: last('--context'), namespace: last('-n', '--namespace'), allNs,
    clientOnly: pos[0] === 'version' && args.some(x => x === '--client' || x === '--client=true'),
  };
}

// kubeconfig 파일에서 current-context 값. 없거나 비었으면 null. YAML 전체를 해석하지 않고 그 줄만 본다.
function currentContextOf(file) {
  let text;
  try { text = readFileSync(file, 'utf8'); } catch { return null; }
  const m = text.match(/^current-context:[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#]*))[ \t]*(?:#.*)?$/m);
  const v = m && (m[1] ?? m[2] ?? m[3]);
  return v ? v : null;
}

/** kubectl 세그먼트의 대상: { files, contextFile, context, why }. 해석하지 못한 자리는 why 에 남긴다. */
function kubeTarget(k, kubeconfigEnv, cwd) {
  let list;
  if (k.kubeconfig !== undefined) list = [k.kubeconfig];
  else if (kubeconfigEnv) list = kubeconfigEnv.split(':').filter(Boolean);
  else list = ['~/.kube/config'];
  if (list.some(hasShellExpr)) return { files: [], context: null, why: '해석 불가(셸 표현)', raw: list.join(':') };
  const files = list.map(p => realPath(p, cwd));
  if (k.context !== undefined) {
    if (hasShellExpr(k.context) || !k.context) return { files, context: null, why: '해석 불가(셸 표현)' };
    return { files, contextFile: files[0], context: k.context };
  }
  // kubectl 병합 규칙: current-context 를 가진 첫 파일의 값이 쓰인다
  for (const f of files) {
    const c = currentContextOf(f);
    if (c) return { files, contextFile: f, context: c };
  }
  return { files, context: null, why: 'current-context 없음' };
}

function kubeLabel(t) {
  const file = t.contextFile || t.files[0];
  return `context ${t.context ?? '(알 수 없음)'} (kubeconfig ${file ? tildePath(file) : t.raw || '?'})`;
}

// 항목 대조: context 키는 실효 컨텍스트로, kubeconfig 키는 그 컨텍스트를 준 파일 경로로. 둘 다 있으면 둘 다 맞아야 한다.
function matchKube(list, t) {
  return list.kube.find(e => (!e.context || e.context === t.context) && (!e.kubeconfig || e.kubeconfig === t.contextFile)) || null;
}

function judgeKube(list, k, t) {
  const id = kubeLabel(t);
  if (!t.context) return { kind: 'kube', id, reason: 'unlisted', detail: `실효 컨텍스트를 알 수 없음 · ${t.why}` };
  const e = matchKube(list, t);
  if (!e) return { kind: 'kube', id, reason: 'unlisted', detail: `kubectl ${k.verb || ''}`.trim() };
  if (e.stopped) return { kind: 'kube', id, reason: 'stopped', detail: stoppedDetail(e.stopped) };
  if (e.mode === 'all') return null;
  const resources = (k.resource || '').split(',').filter(Boolean).map(r => r.split('/')[0]);
  if (resources.length && resources.every(r => e.clusterResources.has(r))) return null;
  if (k.allNs) return { kind: 'kube', id, reason: 'unscoped', detail: `-A · kubectl ${k.verb || ''}`.trim() };
  if (k.namespace === undefined || k.namespace === '') return { kind: 'kube', id, reason: 'unscoped', detail: `네임스페이스 지정 없음 · kubectl ${k.verb || ''}`.trim() };
  if (!e.namespaces.has(k.namespace)) return { kind: 'kube', id, reason: 'outside', detail: `네임스페이스 ${k.namespace} · kubectl ${k.verb || ''}`.trim() };
  return null;
}

// ─── ssh · scp · sftp ───

const SSH_SHORT_VALUE = 'BbcDEeFIiJLlmOoPpQRSWw';
const SCP_SHORT_VALUE = 'cDFiJlOoPSX';
const SFTP_SHORT_VALUE = 'BbcDFiJlOoPRSsX';

// [user@]host[:port|:path] · ssh://[user@]host[:port] → 소문자 host
function hostOf(dest) {
  let s = String(dest);
  const url = s.match(/^(?:ssh|scp|sftp):\/\/(?:[^@/]*@)?(\[[^\]]+\]|[^/:]+)/i);
  if (url) return url[1].replace(/^\[|\]$/g, '').toLowerCase();
  s = s.replace(/^[^@]*@/, '');
  const v6 = s.match(/^\[([^\]]+)\]/);
  if (v6) return v6[1].toLowerCase();
  return s.split(':')[0].toLowerCase();
}

const jumpHosts = v => String(v).split(',').map(x => x.trim()).filter(Boolean).filter(x => x.toLowerCase() !== 'none').map(hostOf);

// -o 옵션 하나에서 거쳐 가는 호스트. ProxyJump 는 목록, ProxyCommand 는 그 안의 ssh 목적지.
function hostsFromOption(o) {
  const m = String(o).match(/^\s*([A-Za-z]+)\s*(?:=|\s)\s*(.*)$/s);
  if (!m) return [];
  const key = m[1].toLowerCase();
  if (key === 'proxyjump') return jumpHosts(m[2]);
  if (key === 'proxycommand') {
    const seg = segmentsOf(m[2])[0] || [];
    const { words } = unwrap(seg.filter(t => typeof t === 'string'));
    if ((words[0] || '').replace(/^.*\//, '') === 'ssh') return sshHosts('ssh', words.slice(1));
  }
  return [];
}

/** ssh · scp · sftp 인자에서 닿는 호스트를 모두 뽑는다. */
function sshHosts(cmd, args) {
  const shortValue = cmd === 'ssh' ? SSH_SHORT_VALUE : cmd === 'scp' ? SCP_SHORT_VALUE : SFTP_SHORT_VALUE;
  const { opts, pos } = getopt(args, shortValue, new Set());
  const hosts = [];
  for (const v of optValues(opts, '-J')) hosts.push(...jumpHosts(v));
  for (const v of optValues(opts, '-o')) hosts.push(...hostsFromOption(v));
  if (cmd === 'ssh' || cmd === 'sftp') {
    if (pos[0]) hosts.push(hostOf(pos[0]));
  } else {
    for (const p of pos) {
      if (/^scp:\/\//i.test(p)) { hosts.push(hostOf(p)); continue; }
      // 원격 경로는 [user@]host:path. 슬래시가 콜론보다 앞이면 로컬 경로다
      const colon = p.indexOf(':');
      const slash = p.indexOf('/');
      if (colon > 0 && (slash < 0 || colon < slash)) hosts.push(hostOf(p));
    }
  }
  return hosts.filter(Boolean);
}

// ─── DB ───

const MYSQL_SHORT_VALUE = 'uPSehD';
const MYSQL_LONG_VALUE = new Set(['--host', '--database', '--user', '--port', '--socket', '--execute', '--protocol', '--login-path',
  '--defaults-file', '--defaults-extra-file', '--default-character-set', '--init-command', '--tee']);
const PSQL_SHORT_VALUE = 'cdfhUpvoLTFRP';
const PSQL_LONG_VALUE = new Set(['--command', '--dbname', '--file', '--host', '--username', '--port', '--set', '--variable',
  '--output', '--log-file', '--table-attr', '--field-separator', '--record-separator', '--pset']);

// libpq 연결 문자열(key=value …) 또는 URI 에서 host · dbname
function parseConninfo(s) {
  const out = { hosts: [], dbs: [] };
  const uri = String(s).match(/^postgres(?:ql)?:\/\/(?:[^@/]*@)?([^/?]*)(?:\/([^?]*))?/i);
  if (uri) {
    for (const h of uri[1].split(',').filter(Boolean)) out.hosts.push(h.startsWith('[') ? h.replace(/^\[([^\]]+)\].*$/, '$1') : h.split(':')[0]);
    if (uri[2]) out.dbs.push(decodeURIComponent(uri[2]));
    const q = String(s).match(/[?&]host=([^&]*)/);
    if (q) out.hosts.push(...decodeURIComponent(q[1]).split(','));
    const d = String(s).match(/[?&]dbname=([^&]*)/);
    if (d) out.dbs.push(decodeURIComponent(d[1]));
    return out;
  }
  for (const t of tokenize(String(s)).filter(x => typeof x === 'string')) {
    const m = t.match(/^(\w+)\s*=(.*)$/);
    if (!m) continue;
    if (m[1] === 'host') out.hosts.push(...m[2].split(','));
    if (m[1] === 'dbname') out.dbs.push(m[2]);
  }
  return out;
}

const isConninfo = s => /^postgres(?:ql)?:\/\//i.test(s) || /=/.test(s);

/** DB 클라이언트 인자에서 { hosts, dbs }. 소켓 경로(/로 시작)는 호스트가 아니다. */
function dbTarget(cmd, args) {
  const hosts = [];
  const dbs = [];
  if (cmd === 'psql') {
    const { opts, pos } = getopt(args, PSQL_SHORT_VALUE, PSQL_LONG_VALUE);
    hosts.push(...optValues(opts, '-h', '--host').flatMap(h => h.split(',')));
    const dbArgs = [...optValues(opts, '-d', '--dbname'), ...(pos[0] !== undefined ? [pos[0]] : [])];
    for (const d of dbArgs) {
      if (isConninfo(d)) { const c = parseConninfo(d); hosts.push(...c.hosts); dbs.push(...c.dbs); } else dbs.push(d);
    }
  } else {
    const { opts, pos } = getopt(args, MYSQL_SHORT_VALUE, MYSQL_LONG_VALUE, 'p');
    hosts.push(...optValues(opts, '-h', '--host'));
    dbs.push(...optValues(opts, '-D', '--database'));
    if (pos[0] !== undefined) dbs.push(pos[0]);
  }
  return {
    hosts: hosts.map(h => h.trim()).filter(h => h && !h.startsWith('/')).map(h => h.toLowerCase()),
    dbs: dbs.filter(Boolean),
  };
}

function judgeDb(list, cmd, host, dbs) {
  const id = host;
  if (hasShellExpr(host)) return { kind: 'db', id, reason: 'unlisted', detail: `해석 불가(셸 표현) · ${cmd}` };
  const e = list.db.find(x => x.host === host);
  if (!e) return { kind: 'db', id, reason: 'unlisted', detail: cmd };
  if (e.stopped) return { kind: 'db', id, reason: 'stopped', detail: stoppedDetail(e.stopped) };
  if (e.mode === 'all') return null;
  if (!dbs.length) return { kind: 'db', id, reason: 'unscoped', detail: `데이터베이스 지정 없음 · ${cmd}` };
  const out = dbs.find(d => !e.schemas.has(d));
  if (out) return { kind: 'db', id, reason: 'outside', detail: `데이터베이스 ${out} · ${cmd}` };
  return null;
}

// ─── 판정 ───

/**
 * Bash 명령의 첫 위반 { kind, id, reason, detail }. 통과면 null.
 * hookEnv 는 훅 프로세스 환경(KUBECONFIG 기본값), cwd 는 상대 경로 기준이다.
 */
export function findAccessViolation(list, command, cwd, hookEnv = process.env) {
  if (!list) return null;
  let curCwd = cwd;
  // 앞 세그먼트의 대입 · export 는 뒤 세그먼트에 이어진다
  const shellVars = {};
  for (const seg of segmentsOf(command || '')) {
    const strs = [];
    for (let i = 0; i < seg.length; i++) {
      if (typeof seg[i] === 'object') { i++; continue; } // 리다이렉트와 그 대상
      strs.push(seg[i]);
    }
    const { env, words } = unwrap(strs);
    if (!words.length) { Object.assign(shellVars, env); continue; }
    const cmd = words[0].replace(/^.*\//, '');
    const args = words.slice(1);
    if (cmd === 'export' || cmd === 'declare' || cmd === 'typeset') {
      for (const a of args) { const m = a.match(ASSIGN_RE); if (m) shellVars[m[1]] = m[2]; }
      continue;
    }
    if (cmd === 'unset') { for (const a of args) delete shellVars[a]; continue; }
    if (cmd === 'cd') {
      const a = args.find(x => !x.startsWith('-'));
      if (a && !hasShellExpr(a)) curCwd = realPath(a, curCwd);
      continue;
    }
    const vars = { ...shellVars, ...env };

    if (cmd === 'kubectl') {
      const k = parseKubectl(args);
      if (!k.verb || KUBECTL_LOCAL.has(k.verb) || k.clientOnly) continue;
      const kubeconfigEnv = 'KUBECONFIG' in vars ? vars.KUBECONFIG : hookEnv.KUBECONFIG;
      const v = judgeKube(list, k, kubeTarget(k, kubeconfigEnv, curCwd));
      if (v) return v;
      continue;
    }
    if (cmd === 'ssh' || cmd === 'scp' || cmd === 'sftp') {
      for (const h of sshHosts(cmd, args)) {
        if (hasShellExpr(h)) return { kind: 'ssh', id: h, reason: 'unlisted', detail: `해석 불가(셸 표현) · ${cmd}` };
        const e = list.ssh.find(x => x.host === h);
        if (!e) return { kind: 'ssh', id: h, reason: 'unlisted', detail: cmd };
        if (e.stopped) return { kind: 'ssh', id: h, reason: 'stopped', detail: stoppedDetail(e.stopped) };
      }
      continue;
    }
    if (cmd === 'mysql' || cmd === 'mariadb' || cmd === 'psql') {
      const { hosts, dbs } = dbTarget(cmd, args);
      for (const h of hosts) { const v = judgeDb(list, cmd, h, dbs); if (v) return v; }
    }
  }
  return null;
}

/**
 * DB 호스트가 중지 표시된 대상이면 위반 { kind, id, reason: 'stopped', detail }. 아니면 null.
 * 셸 명령을 거치지 않는 조회 도구(db-query)가 접속 전에 부른다.
 */
export function stoppedDbViolation(list, host) {
  if (!list || typeof host !== 'string' || !host) return null;
  const e = list.db.find(x => x.host === host.toLowerCase());
  return e && e.stopped ? { kind: 'db', id: e.host, reason: 'stopped', detail: stoppedDetail(e.stopped) } : null;
}

/** 위반을 차단 안내로. */
export function denyMessage(v, carry = []) {
  if (v.reason === 'stopped') {
    return `${DENY_HEADER} ${KIND_TEXT[v.kind]} ${v.id}: ${REASON_TEXT.stopped}입니다 (${v.detail}).\n`
      + '꺼진 대상이라 실행하지 않습니다. 가동 중인 다른 환경이나 남아 있는 기록에서 같은 답을 얻는 차선책을 찾습니다. 대상이 다시 켜졌으면 목록의 stopped 를 지웁니다.\n';
  }
  return `${DENY_HEADER} ${KIND_TEXT[v.kind]} ${v.id}: ${REASON_TEXT[v.reason]}입니다 (${v.detail}).\n`
    + '등록되지 않은 대상과 허용 범위 밖은 조회도 작업 대상이 아닙니다. 요청이 정말 이 대상 · 범위를 가리키는지 사용자에게 확인합니다.\n'
    + registerHint(undefined, carry);
}
