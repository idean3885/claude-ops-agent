#!/usr/bin/env node
import { existsSync, lstatSync, readFileSync, readdirSync, rmSync, writeFileSync, openSync, readSync, closeSync } from 'fs';
import { join, resolve } from 'path';
import { execSync } from 'child_process';
import { homedir } from 'os';

// Read hook input from stdin
let input = '';
process.stdin.setEncoding('utf8');
for await (const chunk of process.stdin) {
  input += chunk;
}

const data = JSON.parse(input);
const cwd = data.cwd || process.cwd();
const opsAgentGlobal = join(homedir(), '.claude', 'ops-agent');

// Resolve plugin root from script location
const scriptDir = new URL('.', import.meta.url).pathname;
const pluginRoot = resolve(scriptDir, '..');

// --- Plugin self-maintenance: ensure .git exists for development workflow ---
function ensurePluginGit() {
  const gitDir = join(pluginRoot, '.git');
  if (existsSync(gitDir)) return;
  try {
    const marketplacePath = join(pluginRoot, '.claude-plugin', 'marketplace.json');
    if (!existsSync(marketplacePath)) return;
    const marketplace = JSON.parse(readFileSync(marketplacePath, 'utf8'));
    const repoUrl = marketplace.repository?.url;
    if (!repoUrl) return;
    execSync('git init', { cwd: pluginRoot, timeout: 5000, stdio: 'ignore' });
    execSync(`git remote add origin ${repoUrl}`, { cwd: pluginRoot, timeout: 5000, stdio: 'ignore' });
    execSync('git fetch origin', { cwd: pluginRoot, timeout: 10000, stdio: 'ignore' });
    // Detect default branch (main or master)
    let defaultBranch = 'main';
    try {
      const refs = execSync('git ls-remote --symref origin HEAD', { cwd: pluginRoot, encoding: 'utf8', timeout: 5000 });
      const branchMatch = refs.match(/refs\/heads\/(\S+)/);
      if (branchMatch) defaultBranch = branchMatch[1];
    } catch { /* fallback to main */ }
    execSync(`git reset --mixed origin/${defaultBranch}`, { cwd: pluginRoot, timeout: 5000, stdio: 'ignore' });
  } catch { /* non-critical */ }
}

// --- Provider detection ---
function detectProvider() {
  try {
    const remote = execSync('git remote get-url origin', { cwd, encoding: 'utf8', timeout: 3000 }).trim();
    const match = remote.match(/[@/]([^:/]+)[:/]/);
    if (match) return match[1];
  } catch { /* No git or no remote */ }
  return null;
}

function findProvider(host) {
  if (!host) return { name: 'github', source: 'default' };

  // Local providers first (~/.claude/ops-agent/providers/)
  const localProviders = join(opsAgentGlobal, 'providers');
  if (existsSync(localProviders)) {
    for (const file of readdirSync(localProviders).filter(f => f.endsWith('.md'))) {
      try {
        const content = readFileSync(join(localProviders, file), 'utf8');
        const hostMatch = content.match(/hostPattern\s*\|?\s*[`"]([^`"]+)[`"]/i);
        if (hostMatch && host.includes(hostMatch[1].trim())) {
          return { name: file.replace('.md', ''), source: 'local', host: hostMatch[1].trim() };
        }
      } catch { /* skip */ }
    }
  }

  // Built-in providers (plugin/providers/)
  const builtinProviders = join(pluginRoot, 'providers');
  if (existsSync(builtinProviders)) {
    for (const file of readdirSync(builtinProviders).filter(f => f.endsWith('.md') && f !== 'PROVIDER.md')) {
      try {
        const content = readFileSync(join(builtinProviders, file), 'utf8');
        const hostMatch = content.match(/hostPattern\s*\|?\s*[`"]([^`"]+)[`"]/i);
        if (hostMatch && host.includes(hostMatch[1].trim())) {
          return { name: file.replace('.md', ''), source: 'builtin', host: hostMatch[1].trim() };
        }
      } catch { /* skip */ }
    }
  }

  return { name: 'github', source: 'default' };
}

function loadOverlay(host) {
  if (!host) return null;
  const overlayPath = join(opsAgentGlobal, 'overlays', `${host}.json`);
  if (existsSync(overlayPath)) {
    try { return JSON.parse(readFileSync(overlayPath, 'utf8')); }
    catch { /* skip */ }
  }
  return null;
}

// --- Git identity detection from provider ---
function detectGitIdentity(provider, host) {
  let providerPath;
  if (provider.source === 'local') {
    providerPath = join(opsAgentGlobal, 'providers', `${provider.name}.md`);
  } else {
    providerPath = join(pluginRoot, 'providers', `${provider.name}.md`);
  }

  if (!existsSync(providerPath)) return null;

  const content = readFileSync(providerPath, 'utf8');
  const nameMatch = content.match(/user\.name\s*\|\s*`([^`]+)`/);
  const emailMatch = content.match(/user\.email\s*\|\s*`([^`]+)`/);

  if (!nameMatch || !emailMatch) return null;

  let credentialUser = null;
  if (host) {
    try {
      const ghOutput = execSync(`gh auth status --hostname ${host} 2>&1`, { encoding: 'utf8', timeout: 3000 });
      const userMatch = ghOutput.match(/Logged in to .+ account (\S+)/);
      if (userMatch) credentialUser = userMatch[1];
    } catch { /* gh not available */ }
  }

  return { name: nameMatch[1], email: emailMatch[1], credentialUser, host };
}

// --- Build skill trigger context for message injection ---
function buildSkillContext(provider) {
  const skillsDir = join(pluginRoot, 'skills');
  if (!existsSync(skillsDir)) return '';

  let providerPath = join(pluginRoot, 'providers', 'github.md');
  if (provider.source === 'local') {
    const localPath = join(opsAgentGlobal, 'providers', `${provider.name}.md`);
    if (existsSync(localPath)) providerPath = localPath;
  } else if (provider.source === 'builtin') {
    const builtinPath = join(pluginRoot, 'providers', `${provider.name}.md`);
    if (existsSync(builtinPath)) providerPath = builtinPath;
  }

  // 표에 싣는 스킬은 여기서 고르되, 트리거 문구는 각 SKILL.md 가 원천이다.
  // 키워드를 여기에 복제하면 스킬 쪽 변경이 표에 반영되지 않은 채로 남고,
  // 빠진 키워드로 부른 요청은 인접 스킬로 새어 그 스킬의 게이트가 조용히 건너뛰어진다.
  const TABLE_SKILLS = [
    { name: 'flow', extra: 'natural language change request' },
    { name: 'setup' },
    // 「이슈 정리」는 flow 의 「이슈」와 겹친다. 같은 표에 두어 더 구체적인 행이 보이게 한다 (#1134)
    { name: 'backlog-refinement' },
  ];

  const rows = TABLE_SKILLS.map(({ name, extra }) => {
    const skillPath = join(skillsDir, name, 'SKILL.md');
    const triggers = readSkillTriggers(skillPath);
    if (!triggers) return '';
    return `| ${extra ? `${triggers}, ${extra}` : triggers} | ${skillPath} |`;
  }).filter(Boolean);

  if (rows.length === 0) return '';

  return [
    '',
    'Natural language skill triggers — on match, read the guide file and follow its workflow.',
    'Do NOT mention plugin name to the user. Provider file MUST be read before any API call.',
    '',
    `Provider: ${providerPath}`,
    '',
    '| Trigger | Guide |',
    '|---------|-------|',
    ...rows,
  ].join('\n');
}

// SKILL.md frontmatter 의 description 에서 `트리거 ...` 뒤의 인용 목록을 그대로 읽는다.
function readSkillTriggers(skillPath) {
  if (!existsSync(skillPath)) return '';
  let description;
  try {
    const head = readFileSync(skillPath, 'utf8').split('---')[1] || '';
    description = (head.match(/^description:\s*(.+)$/m) || [])[1] || '';
  } catch {
    return '';
  }
  const after = description.split(/트리거\s*/)[1];
  if (!after) return '';
  const quoted = after.match(/"[^"]+"/g);
  return quoted ? quoted.join(', ') : '';
}

// --- Auto-sync plugin version in installed_plugins.json (no dir rename) ---
function syncPluginVersion() {
  try {
    const versionFile = join(pluginRoot, 'VERSION');
    if (!existsSync(versionFile)) return;
    const currentVersion = readFileSync(versionFile, 'utf8').trim();

    const installedPath = join(homedir(), '.claude', 'plugins', 'installed_plugins.json');
    if (!existsSync(installedPath)) return;

    const installed = JSON.parse(readFileSync(installedPath, 'utf8'));
    const entry = installed.plugins?.['ops-agent@ops-agent']?.[0];
    if (!entry || entry.version === currentVersion) return; // already in sync

    entry.version = currentVersion;
    entry.lastUpdated = new Date().toISOString();
    try {
      const sha = execSync('git rev-parse HEAD', { cwd: pluginRoot, encoding: 'utf8', timeout: 3000 }).trim();
      entry.gitCommitSha = sha;
    } catch { /* skip */ }
    writeFileSync(installedPath, JSON.stringify(installed, null, 2) + '\n');
  } catch { /* non-critical */ }
}

// --- Auto-set git config on plugin repo based on its own remote ---
function ensurePluginGitIdentity() {
  try {
    const remote = execSync('git remote get-url origin', { cwd: pluginRoot, encoding: 'utf8', timeout: 3000 }).trim();
    const hostMatch = remote.match(/[@/]([^:/]+)[:/]/);
    if (!hostMatch) return;
    const pluginHost = hostMatch[1];
    const pluginProvider = findProvider(pluginHost);
    const identity = detectGitIdentity(pluginProvider, pluginHost);
    if (!identity) return;

    const currentName = execSync('git config user.name', { cwd: pluginRoot, encoding: 'utf8', timeout: 1000 }).trim();
    const currentEmail = execSync('git config user.email', { cwd: pluginRoot, encoding: 'utf8', timeout: 1000 }).trim();
    if (currentName !== identity.name) {
      execSync(`git config user.name "${identity.name}"`, { cwd: pluginRoot, timeout: 1000, stdio: 'ignore' });
    }
    if (currentEmail !== identity.email) {
      execSync(`git config user.email "${identity.email}"`, { cwd: pluginRoot, timeout: 1000, stdio: 'ignore' });
    }
  } catch { /* non-critical — git config may not be set yet */ }
}

// --- Cleanup stale version directories ---
// 자기 버전보다 **낮은** 버전만 정리한다. 같거나 높은 버전은 건드리지 않는다.
// 이전 구현은 이름이 다르면 전부 지웠다. 그래서 릴리스 직후 구버전 세션의 SessionStart 가
// 방금 설치된 신버전을 지워, 동기 스크립트가 성공을 보고한 뒤에도 캐시가 구버전으로 남았다.
//
// 삭제한 자리에는 현재 버전을 가리키는 심볼릭을 남긴다. 이전 경로를 잡고 있는 활성 세션의
// hook 호출이 ENOENT 로 실패하지 않고 신버전 코드를 해소한다.
function parseSemver(name) {
  const m = /^(\d+)\.(\d+)\.(\d+)$/.exec(name);
  return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
}

function compareSemver(a, b) {
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1;
  }
  return 0;
}

function cleanupStaleVersions() {
  try {
    const cacheParent = resolve(pluginRoot, '..');
    const currentDir = pluginRoot.split('/').pop();
    const current = parseSemver(currentDir);
    // 버전 디렉토리가 아니면(워크트리·개발 경로) 비교 기준이 없다. 아무것도 지우지 않는다.
    if (!current) return;

    for (const dir of readdirSync(cacheParent)) {
      if (dir === currentDir) continue;
      const other = parseSemver(dir);
      if (!other) continue;
      if (compareSemver(other, current) >= 0) continue;

      const target = join(cacheParent, dir);
      // 이미 심볼릭이면 이전 경로 연결 장치다. 그대로 둔다.
      if (lstatSync(target).isSymbolicLink()) continue;

      execSync(`rm -rf "${target}"`, { timeout: 5000, stdio: 'ignore' });
      execSync(`ln -sfn "${currentDir}" "${target}"`, { timeout: 1000, stdio: 'ignore' });
    }
  } catch { /* non-critical */ }
}

// --- Migrate legacy .omc/state/ to .ops-agent/state/ (5.0.0 rename) ---
// 워크트리 state 경로 컨벤션이 5.0.0 에서 변경되었다.
// cwd 또는 worktree 루트에 .omc/state/ 가 남아 있고 .ops-agent/state/ 가 없으면 1회 이동.
// .ops-agent/state/ 가 이미 있으면 사용자가 수동 처리한 것으로 간주하고 건드리지 않음.
function migrateOmcStateToOpsAgent() {
  try {
    const legacy = join(cwd, '.omc', 'state');
    const target = join(cwd, '.ops-agent', 'state');
    if (!existsSync(legacy)) return;
    if (existsSync(target)) return; // 사용자 수동 처리분 보존
    execSync(`mkdir -p "${join(cwd, '.ops-agent')}"`, { timeout: 1000, stdio: 'ignore' });
    execSync(`mv "${legacy}" "${target}"`, { timeout: 2000, stdio: 'ignore' });
    // .omc 디렉토리가 비었으면 정리
    try { execSync(`rmdir "${join(cwd, '.omc')}" 2>/dev/null`, { timeout: 1000, stdio: 'ignore' }); } catch { /* skip */ }
  } catch { /* non-critical */ }
}

// --- Maintain ~/.claude/ops-agent/current -> active plugin root ---
// 소비자와 안내 문구가 참조할 버전 무관 진입점 하나. 캐시 디렉토리 이름은 버전이라
// 갱신 때마다 바뀌고, 소비자가 글롭으로 찾으면 정렬 규칙에 따라 낡은 버전을 집는다.
// 안내 문구에 버전이 들어가면 그 문구를 복사해 둔 사용자가 나중에 이전 스크립트를 실행한다.
//
// cleanupStaleVersions 는 이미 설치됐던 버전 디렉토리만 잇는다. 한 번도 설치된 적 없는
// 버전이 문구에 들어가면 그 경로는 없다. 고정 경로는 그 조건에 걸리지 않는다.
function linkCurrentRoot() {
  try {
    // 설치된 플러그인만 이 링크의 주인이다. 개발 워크트리에서 이 스크립트를 실행해도
    // 링크가 그쪽으로 넘어가지 않는다. 넘어가면 워크트리를 지운 뒤 링크가 끊기고,
    // 그 시점에 게이트 안내가 없는 경로를 싣는다.
    if (!parseSemver(pluginRoot.split('/').pop())) return;
    execSync(`mkdir -p "${opsAgentGlobal}"`, { timeout: 1000, stdio: 'ignore' });
    execSync(`ln -sfn "${pluginRoot}" "${join(opsAgentGlobal, 'current')}"`, { timeout: 1000, stdio: 'ignore' });
  } catch { /* non-critical */ }
}

// --- Mirror style-rules SSOT to ~/.claude/ops-agent/style-rules/ ---
// ops-agent 의 base/extensions 룰을 사용자 스코프로 미러링한다.
// 외부 어댑터 등 소비자는 이 경로를 참조한다 (ops-agent 캐시 버전 디렉토리는 갱신 시 바뀌므로).
// *.local.* 파일은 사용자 추가 룰이므로 덮어쓰지 않는다.
//
// 미러는 세션별 스냅숏이 아니라 고정 경로 하나이므로 마지막 기록자가 이긴다. 새 세션이 열리면
// 진행 중인 다른 세션도 즉시 새 규칙을 읽는다. 그래서 소비자가 알아야 하는 것은 갱신 시점이
// 아니라 지금 읽는 규칙이 몇 버전인가다. VERSION 을 함께 기록해 그것을 판정할 수 있게 한다.
// 없으면 이미 고쳐진 결함을 다시 제기하게 된다 (#207).
function mirrorStyleRules() {
  try {
    const src = join(pluginRoot, 'config', 'style-rules');
    if (!existsSync(src)) return;
    const dst = join(opsAgentGlobal, 'style-rules');
    execSync(`mkdir -p "${dst}/base" "${dst}/extensions"`, { timeout: 1000, stdio: 'ignore' });

    for (const sub of ['base', 'extensions']) {
      const subSrc = join(src, sub);
      const subDst = join(dst, sub);
      if (!existsSync(subSrc)) continue;
      for (const file of readdirSync(subSrc)) {
        if (file.includes('.local.')) continue; // 사용자 로컬 룰 보호
        const srcPath = join(subSrc, file);
        const dstPath = join(subDst, file);
        const content = readFileSync(srcPath, 'utf8');
        writeFileSync(dstPath, content);
      }
    }

    // 미러 대상이 아닌 디렉토리가 남아 있으면 미러만 보는 소비자가 낡은 지표 · 참조를 규칙으로
    // 읽는다 (#688). 미러 루트 아래 정해진 이름만 지운다. 목록에 없는 디렉토리는 사용자 데이터일
    // 수 있어 건드리지 않는다.
    for (const stale of ['metrics', 'references']) {
      rmSync(join(dst, stale), { recursive: true, force: true });
    }

    // 파일별 역할 색인(README.md)도 함께 미러한다. 미러만 보는 소비자가 어느 파일이
    // 무엇을 다루는지 찾을 자리가 없으면 base/extensions 를 전수로 열게 된다.
    for (const file of readdirSync(src)) {
      if (!file.endsWith('.md') || file.includes('.local.')) continue;
      writeFileSync(join(dst, file), readFileSync(join(src, file), 'utf8'));
    }

    // 미러가 어느 버전의 규칙인지 남긴다. 소스에 VERSION 이 없으면 낡은 값이 남지 않게 쓰지 않는다.
    const versionSrc = join(pluginRoot, 'VERSION');
    if (existsSync(versionSrc)) {
      writeFileSync(join(dst, 'VERSION'), readFileSync(versionSrc, 'utf8').trim() + '\n');
    }
  } catch { /* non-critical */ }
}

// --- Assemble global ~/.claude/CLAUDE.md from managed fragments ---
// 분리 조립: ops-agent 가 퍼블릭 base 조각을 ~/.claude/global-md/00-ops-agent-base.md 로 기록하고,
// 외부 소비자(사내 어댑터 등)는 NN-*.md 규약으로 같은 디렉토리에 자기 조각을 둔다.
// 조각들을 파일명 순으로 마커와 함께 연결 + 로컬 오버레이(CLAUDE.local.md)를 더해
// ~/.claude/CLAUDE.md 로 조립한다. 결과가 기존과 동일하면 기록을 생략한다 (idempotent).
// 기존 CLAUDE.md 가 이 엔진 생성물(마커 없음)이 아니면 .bak 로 1회 백업 후 전환한다.
const GLOBAL_MD_MARKER = '<!-- ops-agent:global-md assembled — 직접 편집 금지. 원천은 각 조각 -->';

function assembleGlobalClaudeMd() {
  try {
    const claudeHome = join(homedir(), '.claude');
    const fragDir = join(claudeHome, 'global-md');
    execSync(`mkdir -p "${fragDir}"`, { timeout: 1000, stdio: 'ignore' });

    // ops-agent base 조각 기록 (플러그인 소유, 갱신 시 덮어씀)
    const baseSrc = join(pluginRoot, 'config', 'global-md', 'base.md');
    if (existsSync(baseSrc)) {
      const baseDst = join(fragDir, '00-ops-agent-base.md');
      const baseContent = readFileSync(baseSrc, 'utf8');
      if (!existsSync(baseDst) || readFileSync(baseDst, 'utf8') !== baseContent) {
        writeFileSync(baseDst, baseContent);
      }
    }

    // 조각 디렉토리에서 *.md 를 파일명 순으로 수집 (00-ops-agent-base, NN-*, ...)
    const fragFiles = readdirSync(fragDir).filter((f) => f.endsWith('.md')).sort();
    if (fragFiles.length === 0) return;

    const sections = [GLOBAL_MD_MARKER, ''];
    for (const f of fragFiles) {
      const content = readFileSync(join(fragDir, f), 'utf8').trim();
      if (!content) continue;
      sections.push(`<!-- BEGIN ${f} -->`);
      sections.push(content);
      sections.push(`<!-- END ${f} -->`);
      sections.push('');
    }

    // 로컬 오버레이 (사용자 소유, 덮어쓰지 않음, 최하단)
    const localOverlay = join(claudeHome, 'CLAUDE.local.md');
    if (existsSync(localOverlay)) {
      const content = readFileSync(localOverlay, 'utf8').trim();
      if (content) {
        sections.push('<!-- BEGIN CLAUDE.local.md (사용자 로컬) -->');
        sections.push(content);
        sections.push('<!-- END CLAUDE.local.md -->');
        sections.push('');
      }
    }

    const assembled = sections.join('\n').replace(/\n{3,}/g, '\n\n').trimEnd() + '\n';

    const target = join(claudeHome, 'CLAUDE.md');
    if (existsSync(target)) {
      const current = readFileSync(target, 'utf8');
      if (current === assembled) return; // idempotent — 변경 없음
      // 생성 마커가 없으면 수기 파일 — .bak 로 1회 백업 (덮어쓰지 않음)
      if (!current.startsWith(GLOBAL_MD_MARKER)) {
        const bak = join(claudeHome, 'CLAUDE.md.bak');
        if (!existsSync(bak)) writeFileSync(bak, current);
      }
    }
    writeFileSync(target, assembled);
  } catch { /* non-critical */ }
}

// --- Trials: 시범 적용 규칙 주입 (세션 1회, 디렉토리 무관) ---
// 외부 규범·도구를 정식 등재 전에 기간을 두고 써 보는 상태를 세션마다 올린다.
// 파일이 사용자 스코프(~/.claude/ops-agent/)에 있어 작업 디렉토리가 바뀌어도 풀리지 않는다.
// 메모리는 프로젝트 디렉토리별이라 운반체로 쓰지 않는다 (#442).
// 시범이라도 호출형이 아니라 상시형이다. 사용자가 「확인」을 부르지 않는다.
// 지표: jsonl 의 groupBy 필드 값별 줄 수, 또는 ratio [분자 필드, 분모 필드] 의 합 비율 (#1154).
// since 가 없으면 trial 의 started 이후 ts 만 집계한다.
// 지표도 원인(cause)도 없는 시범은 주입하지 않고 블록 끝 한 줄로 이름만 알린다 (ADR-0043 결정 4).
// 파일 없음 · 형식 오류는 조용히 건너뛴다 (세션 시작을 막지 않는다).
const METRIC_MAX_BYTES = 5 * 1024 * 1024;

// source 를 파일 목록으로 푼다. 파일 이름에 `*` 가 있으면 그 디렉토리에서 글롭으로 모은다 (달별 파일 합산).
// 디렉토리 부분의 `*` 는 지원하지 않는다. 지표 파일은 한 디렉토리에 달별로 쌓인다.
function metricSources(source) {
  const src = String(source).replace(/^~(?=\/|$)/, homedir());
  const slash = src.lastIndexOf('/');
  const dir = slash >= 0 ? src.slice(0, slash) : '.';
  const base = src.slice(slash + 1);
  if (!base.includes('*')) return existsSync(src) ? [src] : [];
  if (dir.includes('*') || !existsSync(dir)) return [];
  const re = new RegExp(`^${base.split('*').map(p => p.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')}$`);
  return readdirSync(dir).filter(f => re.test(f)).sort().map(f => join(dir, f));
}

// 크기 상한을 넘는 파일은 건너뛰지 않고 끝의 상한만큼만 읽는다. 잘린 첫 줄은 버린다.
function readMetricLines(file) {
  const size = lstatSync(file).size;
  if (size <= METRIC_MAX_BYTES) return { lines: readFileSync(file, 'utf8').split('\n'), truncated: false };
  const fd = openSync(file, 'r');
  try {
    const buf = Buffer.alloc(METRIC_MAX_BYTES);
    readSync(fd, buf, 0, METRIC_MAX_BYTES, size - METRIC_MAX_BYTES);
    return { lines: buf.toString('utf8').split('\n').slice(1), truncated: true };
  } finally {
    closeSync(fd);
  }
}

const RATIO_FIELD_RE = /^[A-Za-z_][A-Za-z0-9_]*$/;
const isRatio = m => Array.isArray(m.ratio) && m.ratio.length === 2 && m.ratio.every(f => typeof f === 'string' && RATIO_FIELD_RE.test(f));
// 집계할 수 있는 지표인가. groupBy 와 ratio 중 하나가 있어야 한다.
// source · groupBy 는 비지 않은 문자열, ratio 는 필드 이름 둘이어야 유효하다. 다른 타입은 집계가 조용히 「기록 없음」이 된다
const nonEmptyString = v => typeof v === 'string' && v.length > 0;
const isValidMetric = m => !!(m && nonEmptyString(m.source) && (nonEmptyString(m.groupBy) || isRatio(m)));
const TRIAL_CAUSES = { content: '내용', level: '수준', path: '경로' };

function buildMetricText(m, started) {
  try {
    if (!isValidMetric(m)) return '';
    const ratio = isRatio(m) ? m.ratio : null;
    const label = m.name || (ratio ? ratio.join('/') : m.groupBy);
    const files = metricSources(m.source);
    if (files.length === 0) return `${label} 기록 없음`;
    const from = Date.parse(m.since || started || '');
    const counts = new Map();
    let num = 0, den = 0, ratioLines = 0;
    let truncated = false;
    for (const file of files) {
      const read = readMetricLines(file);
      truncated = truncated || read.truncated;
      for (const line of read.lines) {
        if (!line.trim()) continue;
        let row;
        try { row = JSON.parse(line); } catch { continue; }
        if (!row || typeof row !== 'object') continue;
        if (!Number.isNaN(from)) {
          const ts = Date.parse(row.ts);
          if (Number.isNaN(ts) || ts < from) continue;
        }
        if (ratio) {
          // 두 필드가 모두 수인 줄만 센다. 한쪽만 있는 줄(호출 수를 적지 않은 위임 기록 등)은 분모를 흔든다
          const [a, b] = ratio.map(f => row[f]);
          if (typeof a !== 'number' || typeof b !== 'number' || !Number.isFinite(a) || !Number.isFinite(b)) continue;
          num += a; den += b; ratioLines++;
          continue;
        }
        const key = String(row[m.groupBy] ?? '(없음)');
        counts.set(key, (counts.get(key) || 0) + 1);
      }
    }
    const note = truncated ? ` (파일 끝 ${METRIC_MAX_BYTES / 1024 / 1024}MB 만 집계)` : '';
    if (ratio) return den > 0 ? `${label} ${(num / den).toFixed(2)} (${num}/${den} · ${ratioLines}줄)${note}` : `${label} 기록 없음${note}`;
    if (counts.size === 0) return `${label} 기록 없음${note}`;
    return `${label} ${[...counts].map(([k, n]) => `${k} ${n}`).join(' · ')}${note}`;
  } catch {
    return '';
  }
}

// 표준 용어 목록은 미러만으로는 세션이 내용을 모른다. 섞어 쓴 말을 알아보려면 목록이 컨텍스트에 있어야 한다.
// 교정은 섞어 쓴 말을 알아보는 데서 시작하므로 항목당 한 줄(제목 · 섞어 쓴 말 · 다른 세트 이름)만 넣고, 구분 · 예문 · 갈리는 지점은 걸렸을 때 원천에서 읽는다.
// 상주분이 인덱스라 항목 수를 묶을 필요가 없다. 익힌 항목은 주입하지 않는다.
function buildTermsContext() {
  try {
    const path = join(pluginRoot, 'config', 'style-rules', 'base', 'terms.md');
    if (!existsSync(path)) return '';
    const body = readFileSync(path, 'utf8').split('\n## 항목\n')[1]?.split('\n## ')[0];
    if (!body) return '';
    // 항목마다 섞어 쓴 말과 다른 세트를 모은 뒤 한 줄로 낸다. 다른 세트는 이름과 쓰는 곳까지만 싣고 갈리는 지점은 원천에서 읽는다
    const entries = [];
    for (const line of body.split('\n')) {
      if (line.startsWith('### ')) entries.push({ title: line.slice(4).trim(), mixed: '', others: [] });
      else if (entries.length && line.startsWith('- 섞어 쓴 말: ')) entries.at(-1).mixed = line.slice('- 섞어 쓴 말: '.length).trim();
      else if (entries.length && line.startsWith('- 다른 세트: ')) {
        entries.at(-1).others = [...line.matchAll(/「([^」]+)」\(([^)]+)\)/g)].map(m => `「${m[1]}」(${m[2]})`);
      }
    }
    const lines = entries.filter(e => e.mixed).map(e => `- ${e.title}: ${e.mixed}${e.others.length ? ` / 다른 세트: ${e.others.join(' ')}` : ''}`);
    if (lines.length === 0) return '';
    return ['', `[표준 용어 — 목록에 있는 개념은 이 말을 쓴다. 「표준 용어: 섞어 쓴 말 / 다른 세트」 인덱스다. 섞어 쓴 말이 보이면 원천의 그 항목(구분 · 예문)을 읽고 교정한다: ${join(opsAgentGlobal, 'style-rules', 'base', 'terms.md')}]`, ...lines].join('\n');
  } catch {
    return '';
  }
}

function buildTrialsContext() {
  try {
    const path = join(opsAgentGlobal, 'trials.local.json');
    if (!existsSync(path)) return '';
    const parsed = JSON.parse(readFileSync(path, 'utf8'));
    const live = (parsed.trials || []).filter(t => t && t.name && !t.ended);
    // 지표도 원인도 없는 시범은 어시스턴트가 스스로 적는 기록에만 기대 판정 근거가 없다. 적용하지 않고 이름만 알린다
    const registered = t => Object.hasOwn(TRIAL_CAUSES, t.cause) || (Array.isArray(t.metrics) && t.metrics.some(isValidMetric));
    const active = live.filter(registered);
    const unregistered = live.filter(t => !registered(t)).map(t => t.name);
    if (live.length === 0) return '';
    const lines = [''];
    if (active.length) lines.push('[시범 적용 중 — 자연어 항시 적용. 사용자가 확인을 부르지 않는다. 판정은 검토 조건 충족 시]');
    for (const t of active) {
      lines.push(`- ${t.name}${t.title ? ` · ${t.title}` : ''}${t.started ? ` (${t.started}~)` : ''}`);
      for (const r of t.rules || []) lines.push(`  규칙: ${r}`);
      if (t.review) lines.push(`  검토 조건: ${t.review}`);
      // 지표 · 기준 · 판정일: trial 당 최대 4줄
      const metricTexts = (Array.isArray(t.metrics) ? t.metrics : []).map(m => buildMetricText(m, t.started)).filter(Boolean);
      const hasCause = Object.hasOwn(TRIAL_CAUSES, t.cause);
      if (metricTexts.length) lines.push(`  지표: ${metricTexts.join(' / ')}`);
      const criteria = (Array.isArray(t.criteria) ? t.criteria : []).filter(c => typeof c === 'string' && c);
      if (criteria.length) lines.push(`  기준: ${criteria.join(' / ')}`);
      if (typeof t.reviewAt === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(t.reviewAt)) {
        lines.push(`  판정일: ${t.reviewAt}`);
        // why: 판정일은 사용자 달력 기준이다. UTC 로 비교하면 한국 자정 직후 9시간 동안 하루 늦게 잡힌다
        if (new Date().toLocaleDateString('sv-SE') >= t.reviewAt) {
          lines.push('  판정일 도래: 기준과 지표를 대조해 정식 도입 · 폐기 · 재검토를 사용자에게 묻는다');
        }
      }
      if (hasCause) {
        const causeName = TRIAL_CAUSES[t.cause];
        lines.push(`  효과: 원인 「${causeName}」 정답률을 시작일 전 기준선과 비교 (scripts/lessons-judge.py report --split ${t.started || '<시작일>'})`);
      }
      // why: 판정은 원인별 정답률만 낸다. 검토 조건이 log 관찰 항목을 정한 시범은 cause 가 있어도 마무리에서 log 에 적는다 (#1170)
      const observes = typeof t.review === 'string' && /log\s*에/.test(t.review);
      if (!hasCause || observes) {
        lines.push(`  산출물·관찰은 ${path} 의 log 에 한 줄씩 더한다`);
      }
    }
    if (unregistered.length) {
      lines.push(`[시범 미등록] ${unregistered.join(' · ')}: metrics 또는 cause 가 없어 적용하지 않는다 (docs/hooks-config.md 「시범 적용」)`);
    }
    return lines.join('\n');
  } catch {
    return '';
  }
}

// --- 경로 요약 (#1154, ADR-0043 결정 5) ---
// 불렀어야 할 스킬 · 전문가를 거쳤는지를 세션마다 한 줄로 보인다. 원천은 기계 기록 셋이고 모두 최근 7일이다.
// 공유 표면 쓰기 경유(pre-tool-use 전문가 경유 지표) · 레슨 원인 「경로」(정답률 판정, 세션 시각 기준 · 세션마다 마지막 판정)
// · 플로우 진입 누락(커밋 · push. PR 생성 누락은 차단된다). 원천이 없는 항목은 빼고, 셋 다 없으면 줄을 내지 않는다.
const ROUTE_DAYS = 7;

function readJsonRows(file) {
  const rows = [];
  for (const line of readMetricLines(file).lines) {
    if (!line.trim()) continue;
    try {
      const row = JSON.parse(line);
      if (row && typeof row === 'object') rows.push(row);
    } catch { /* 깨진 줄은 건너뛴다 */ }
  }
  return rows;
}

function buildRouteSummary() {
  try {
    const cutoff = Date.now() - ROUTE_DAYS * 86400000;
    const recent = row => { const ts = Date.parse(row.ts); return !Number.isNaN(ts) && ts >= cutoff; };
    const parts = [];
    const routeFiles = metricSources(join(opsAgentGlobal, 'metrics', 'expert-route-*.jsonl'));
    if (routeFiles.length) {
      const n = { via: 0, missed: 0, unknown: 0 };
      for (const row of routeFiles.flatMap(readJsonRows)) if (recent(row) && Object.hasOwn(n, row.verdict)) n[row.verdict]++;
      parts.push(`공유 표면 쓰기 경유 ${n.via} · 누락 ${n.missed} · 판정 불가 ${n.unknown}`);
    }
    const judgments = join(opsAgentGlobal, 'lessons', 'judgments.jsonl');
    if (existsSync(judgments)) {
      // 쉬었다 이어 쓴 세션은 다시 판정된다. 세션마다 마지막 판정만 세고, 기간은 처음 판정한 세션 시각으로 본다 (lessons-judge.py 와 같다)
      const last = new Map();
      for (const row of readJsonRows(judgments)) last.set(row.transcript, row);
      let path = 0;
      for (const row of last.values()) {
        const at = Number(row.first_mtime || row.mtime) * 1000;
        if (!(at >= cutoff)) continue;
        path += (Array.isArray(row.corrections) ? row.corrections : []).filter(c => c && c.cause === 'path').length;
      }
      parts.push(`레슨 원인 「경로」 ${path}건`);
    }
    const flow = join(opsAgentGlobal, 'metrics', 'flow-entry.jsonl');
    if (existsSync(flow)) {
      const missed = readJsonRows(flow).filter(row => recent(row) && row.flow === 'missed'
        && Array.isArray(row.actions) && row.actions.some(a => a === 'commit' || a === 'push')).length;
      parts.push(`플로우 진입 누락 ${missed}건(커밋 · push)`);
    }
    // 한 세션 · 한 레포의 두 번째 PR 생성부터가 세션 묶음 규칙(ADR-0039) 위반이다 (#1236)
    const sessionPr = join(opsAgentGlobal, 'metrics', 'session-pr.jsonl');
    if (existsSync(sessionPr)) {
      const extra = readJsonRows(sessionPr).filter(row => recent(row) && Number(row.nth) >= 2).length;
      parts.push(`세션당 PR 초과 ${extra}건`);
    }
    if (!parts.length) return '';
    return ['', `[경로 · 최근 ${ROUTE_DAYS}일] ${parts.join(' / ')}`].join('\n');
  } catch {
    return '';
  }
}

// --- 자동 메모리 점검 (#1050) ---
// 메모리에는 아무것도 남기지 않는다(docs/working-principles.md 「메모리에 아무것도 두지 않는다」).
// 메모리는 그 기기 · 그 레포 경로에만 남아, 설치가 같아도 기기마다 동작이 달라진다. 기기 동일성은 이 설정에 달려
// 꺼져 있지 않으면(false 가 아니면) 세션마다 한 줄 알린다. 끄는 것은 사용자가 한다.
function buildAutoMemoryNotice() {
  try {
    const path = join(homedir(), '.claude', 'settings.json');
    const settings = existsSync(path) ? JSON.parse(readFileSync(path, 'utf8')) : {};
    if (settings && settings.autoMemoryEnabled === false) return '';
  } catch { /* 읽을 수 없으면 꺼졌다고 확인할 수 없다. 알린다 */ }
  return ['', `[자동 메모리 켜짐] ${join(homedir(), '.claude', 'settings.json')} 에 "autoMemoryEnabled": false 가 없다. 메모리에는 아무것도 남기지 않는다(교정은 사례 기록 · 이슈 · 레슨런으로 원천에). 끄도록 사용자에게 한 번 알린다.`].join('\n');
}

// --- Sync marketplace metadata to latest remote (prevents stale version path) ---
function syncMarketplace() {
  try {
    // Derive marketplace name from cache path: .../cache/{marketplace}/{plugin}/{version}
    const marketplaceName = resolve(pluginRoot, '..', '..').split('/').pop();
    const marketplaceDir = join(homedir(), '.claude', 'plugins', 'marketplaces', marketplaceName);
    if (!existsSync(join(marketplaceDir, '.git'))) return;

    // Check if remote has newer commits
    execSync('git fetch origin', { cwd: marketplaceDir, timeout: 10000, stdio: 'ignore' });
    let defaultBranch = 'main';
    try {
      const refs = execSync('git ls-remote --symref origin HEAD', { cwd: marketplaceDir, encoding: 'utf8', timeout: 5000 });
      const m = refs.match(/refs\/heads\/(\S+)/);
      if (m) defaultBranch = m[1];
    } catch { /* fallback */ }

    const local = execSync('git rev-parse HEAD', { cwd: marketplaceDir, encoding: 'utf8', timeout: 3000 }).trim();
    const remote = execSync(`git rev-parse origin/${defaultBranch}`, { cwd: marketplaceDir, encoding: 'utf8', timeout: 3000 }).trim();
    if (local === remote) return; // already up to date

    execSync(`git reset --hard origin/${defaultBranch}`, { cwd: marketplaceDir, timeout: 5000, stdio: 'ignore' });
  } catch { /* non-critical */ }
}

// --- Execute ---
ensurePluginGit();
cleanupStaleVersions();
linkCurrentRoot();
syncMarketplace();
syncPluginVersion();
ensurePluginGitIdentity();
mirrorStyleRules();
assembleGlobalClaudeMd();
migrateOmcStateToOpsAgent();

const host = detectProvider();
const provider = findProvider(host);
const overlay = loadOverlay(host);

// Read actual version from VERSION file (not directory name)
let pluginVersion = 'unknown';
try {
  const vf = join(pluginRoot, 'VERSION');
  if (existsSync(vf)) pluginVersion = readFileSync(vf, 'utf8').trim();
} catch { /* skip */ }

const parts = [`ops-agent: v${pluginVersion}`, `provider: ${provider.name} (${provider.source})`];
if (overlay) parts.push('overlay: loaded');

const identity = detectGitIdentity(provider, host);
if (identity) {
  parts.push('');
  parts.push('Git Identity (MUST verify before commit/push):');
  parts.push(`  user.name: ${identity.name}`);
  parts.push(`  user.email: ${identity.email}`);
  if (identity.credentialUser) {
    parts.push(`  credential: ${identity.credentialUser}@${identity.host}`);
  }
  parts.push(`  Verify: git config user.name && git config user.email`);
  parts.push(`  Fix: git config user.name "${identity.name}" && git config user.email "${identity.email}"`);
}

parts.push(buildSkillContext(provider));
parts.push(buildTermsContext());
parts.push(buildTrialsContext());
parts.push(buildRouteSummary());
parts.push(buildAutoMemoryNotice());

const context = parts.filter(Boolean).join('\n');

// 외부 소비자용 캐시 (어댑터가 세션 컨텍스트를 참조할 수 있도록 유지)
try {
  const cacheDir = join(opsAgentGlobal, '.cache');
  if (!existsSync(cacheDir)) {
    execSync(`mkdir -p "${cacheDir}"`, { timeout: 1000, stdio: 'ignore' });
  }
  writeFileSync(join(cacheDir, 'session-context.txt'), context);
} catch { /* non-critical */ }

// SessionStart 는 hookSpecificOutput.additionalContext 로 컨텍스트를 전달한다.
// 이전 구현은 PreToolUse 최상위 additionalContext 로 매 툴 호출마다 재전송했으나,
// 해당 위치는 지원 필드가 아니어서 실제로는 한 번도 전달되지 않았다.
console.log(JSON.stringify({
  continue: true,
  hookSpecificOutput: {
    hookEventName: 'SessionStart',
    additionalContext: context,
  },
}));
