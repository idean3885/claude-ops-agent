/**
 * worktree-only-rules.mjs — 워크트리 전용 레포의 main 워킹 카피 편집 · 커밋 판정 (#1542). pre-tool-use.mjs 가 쓴다.
 *
 * 여러 세션이 main 워킹 카피 하나를 같이 고치면 다른 세션의 커밋이 섞이고, 머지 뒤 동기화가 남의 커밋까지 다시 쌓는다
 * (2026-12-18 사례). 레포가 `.ops-agent/worktree-only` 로 선언하면 main 워킹 카피(저장소 본체의 작업 트리)의
 * 파일 편집과 커밋을 막는다. 워크트리(git worktree) 안은 통과한다. 깃이 무시하는 로컬 파일은 레포의 산출물이 아니라 막지 않는다.
 *
 * 표지 파일의 첫 줄(# 주석 · 빈 줄 제외)은 그 레포에서 워크트리를 만드는 명령이다. 차단 메시지가 그대로 보인다.
 * 셸로 파일을 고치는 길(sed -i · 리다이렉션)은 보지 않는다. 커밋을 막으므로 그렇게 고친 것도 main 에 쌓이지 않는다.
 */
import { execFileSync } from 'child_process';
import { existsSync, readFileSync } from 'fs';
import { dirname, isAbsolute, join, relative, resolve } from 'path';

export const MARKER = '.ops-agent/worktree-only';

// main 에 이력을 쌓는 git 하위 명령. pull · fetch · merge 는 동기화 스크립트가 쓰는 자리라 막지 않는다
const HISTORY_SUBCOMMANDS = new Set(['commit', 'cherry-pick', 'revert', 'am']);

const git = (cwd, args) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000 }).trim();

/** 경로에서 위로 올라가며 표지 파일이 있는 디렉토리를 찾는다. 없는 경로는 있는 조상부터 본다 */
function markedRoot(path) {
  let dir = resolve(path);
  while (!existsSync(dir)) {
    const up = dirname(dir);
    if (up === dir) return null;
    dir = up;
  }
  for (;;) {
    if (existsSync(join(dir, MARKER))) return dir;
    const up = dirname(dir);
    if (up === dir) return null;
    dir = up;
  }
}

/** 표지가 있는 main 워킹 카피면 { root, howTo } . 워크트리 · 표지 없음 · git 아님이면 null */
function mainCopyOf(path) {
  const root = markedRoot(path);
  if (!root) return null;
  let gitDir;
  let commonDir;
  try {
    [gitDir, commonDir] = git(root, ['rev-parse', '--path-format=absolute', '--git-dir', '--git-common-dir']).split('\n');
  } catch {
    return null;
  }
  if (!gitDir || gitDir !== commonDir) return null;
  const howTo = readFileSync(join(root, MARKER), 'utf8').split('\n').map(l => l.trim()).find(l => l && !l.startsWith('#')) || '';
  return { root, howTo };
}

function ignored(root, path) {
  try {
    git(root, ['check-ignore', '-q', '--', relative(root, resolve(path))]);
    return true;
  } catch {
    return false;
  }
}

/** 편집 도구가 고치는 파일 경로 */
function editedPaths(toolName, toolInput) {
  const input = toolInput || {};
  if (/^(?:Write|Edit|MultiEdit)$/.test(toolName)) return input.file_path ? [input.file_path] : [];
  if (toolName === 'NotebookEdit') return input.notebook_path ? [input.notebook_path] : [];
  return [];
}

/**
 * 셸 명령을 단순 명령의 낱말 목록으로 나눈다. 따옴표 안의 구분자(&& ; | 줄바꿈)와 히어닥 본문은 명령으로 읽지 않는다.
 * 서브셸 · 묶음의 괄호와 예약어는 낱말에서 걷는다. 판정용 근사라 셸 문법 전체를 다루지 않는다.
 */
export function simpleCommands(command) {
  const text = String(command || '');
  const commands = [];
  let words = [];
  let word = '';
  let quote = '';
  let quoted = false;
  let arithmetic = 0; // $(( … )) 안. 그 안의 << 는 비트 이동이다
  const heredocs = []; // 이 줄이 끝나면 건너뛸 히어닥 종료 낱말
  const endWord = () => { if (word || quoted) words.push(word); word = ''; quoted = false; };
  const endCommand = () => { endWord(); if (words.length) commands.push(words); words = []; };
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quote) {
      if (c === quote) quote = '';
      else if (c === '\\' && quote === '"' && i + 1 < text.length) word += text[++i];
      else word += c;
      continue;
    }
    if (c === '"' || c === "'") { quote = c; quoted = true; continue; }
    if (c === '\\' && i + 1 < text.length) { word += text[++i]; continue; }
    if (text.startsWith('$((', i)) { arithmetic++; word += '$(('; i += 2; continue; }
    if (arithmetic) {
      if (text.startsWith('))', i)) { arithmetic--; word += '))'; i++; } else word += c;
      continue;
    }
    // 히어닥: 따옴표 · 산술 밖의 << (<<< 히어 스트링이 아님) 뒤의 종료 낱말. 줄이 끝나면 본문을 건너뛴다
    if (text.startsWith('<<', i) && text[i + 2] !== '<' && text[i - 1] !== '<') {
      const doc = text.slice(i).match(/^<<-?\s*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/);
      if (doc) { heredocs.push(doc[2]); endWord(); i += doc[0].length - 1; continue; }
    }
    if (c === '\n' && heredocs.length) {
      endCommand();
      let at = i + 1;
      while (heredocs.length && at <= text.length) {
        const end = text.indexOf('\n', at);
        const line = text.slice(at, end === -1 ? text.length : end);
        if (line.trim() === heredocs[0]) heredocs.shift();
        at = end === -1 ? text.length + 1 : end + 1;
      }
      i = at - 2;
      continue;
    }
    // 서브셸 괄호는 구분자이자 표지다. 안의 cd 는 괄호 밖으로 이어지지 않는다
    if (c === '(' || c === ')') { endCommand(); commands.push([c]); continue; }
    if (';\n|&'.includes(c)) { endCommand(); continue; }
    if (c === ' ' || c === '\t') { endWord(); continue; }
    word += c;
  }
  endCommand();
  const RESERVED = new Set(['!', '{', '}', 'if', 'then', 'elif', 'else', 'fi', 'do', 'done', 'while', 'until', 'time']);
  return commands.map(ws => {
    if (ws.length === 1 && (ws[0] === '(' || ws[0] === ')')) return ws;
    let k = 0;
    while (k < ws.length && RESERVED.has(ws[k])) k++;
    return ws.slice(k);
  }).filter(ws => ws.length);
}

/** 명령에서 이력을 쌓는 git 호출이 도는 디렉토리들. cd 와 git -C 를 따라간다 */
export function historyDirs(command, cwd) {
  const dirs = [];
  let here = cwd;
  const outer = [];
  for (const simple of simpleCommands(command)) {
    if (simple.length === 1 && simple[0] === '(') { outer.push(here); continue; }
    if (simple.length === 1 && simple[0] === ')') { if (outer.length) here = outer.pop(); continue; }
    const words = [...simple];
    while (words.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[0])) words.shift();
    if (!words.length) continue;
    const unquote = w => w.replace(/^~(?=\/|$)/, process.env.HOME || '~');
    if (words[0] === 'cd' && words[1]) {
      const to = unquote(words[1]);
      here = isAbsolute(to) ? to : resolve(here, to);
      continue;
    }
    if (words[0] !== 'git') continue;
    let at = here;
    let i = 1;
    while (i < words.length && words[i].startsWith('-')) {
      if (words[i] === '-C' && words[i + 1]) {
        const to = unquote(words[i + 1]);
        at = isAbsolute(to) ? to : resolve(at, to);
        i += 2;
      } else if (words[i] === '-c' && words[i + 1]) {
        i += 2;
      } else {
        i += 1;
      }
    }
    if (HISTORY_SUBCOMMANDS.has(words[i])) dirs.push(at);
  }
  return dirs;
}

const message = (what, copy) => '[ops-agent 워크트리 전용 · 차단] 이 레포는 main 워킹 카피를 직접 고치지 않습니다 '
  + `(${MARKER}, #1542). 여러 세션이 main 하나를 같이 고치면 다른 세션의 작업이 섞입니다.\n`
  + `막은 것: ${what}\n`
  + `워크트리를 만들어 그 안에서 고치고 커밋합니다${copy.howTo ? `:\n  ${copy.howTo}` : '.'}\n`
  + '깃이 무시하는 로컬 파일은 막지 않습니다. 비활성: 사람이 세션 환경에서 OPS_AGENT_WORKTREE_ONLY_DISABLE=1 (명령 앞 대입은 차단)';

/** 막을 이유. 막지 않으면 null */
export function worktreeOnlyViolation(toolName, toolInput, cwd) {
  for (const path of editedPaths(toolName, toolInput)) {
    const full = isAbsolute(path) ? path : resolve(cwd || process.cwd(), path);
    const copy = mainCopyOf(full);
    if (copy && !ignored(copy.root, full)) return message(`main 워킹 카피의 파일 편집 ${full}`, copy);
  }
  if (toolName === 'Bash') {
    for (const dir of historyDirs((toolInput || {}).command, cwd || process.cwd())) {
      const copy = mainCopyOf(dir);
      if (copy) return message(`main 워킹 카피(${copy.root})에서 이력을 쌓는 git 명령`, copy);
    }
  }
  return null;
}
