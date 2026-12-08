// changelog-guard-rules.mjs — 체인지로그 누락 가드의 판정 (#1451).
//
// Why: `Unreleased` 에 쌓고 머지 때 릴리즈를 끊는 레포에서, 항목 없이 머지된 PR 은 릴리즈 워크플로가
// 성공으로 끝나도 버전을 끊지 않는다. 설치본이 낡은 채 남고 머지 후 동기의 안내 한 줄로만 드러났다.
// 규칙 문장과 PR 체크리스트로는 막히지 않아 PR 생성 시점에 판정한다.
//
// 대상: HEAD 의 CHANGELOG.md 에 `## [Unreleased]` 제목이 있는 레포. 없으면 판정하지 않는다.
// 통과: 머지 베이스 대비 HEAD 의 Unreleased 절에 새 항목 줄이 있다, 또는 PR 본문에 `체인지로그 없음: <사유>` 줄이 있다.
// 기준 브랜치나 머지 베이스를 구하지 못하면 통과시키지 않는다(판정하지 못한 상태를 통과와 같은 모양으로 두지 않는다).

import { execFileSync } from 'child_process';
import { readFileSync } from 'fs';
import { resolve as resolvePath } from 'path';

export const EXEMPT_LINE_RE = /^체인지로그 없음:\s*\S/m;

// Unreleased 절의 항목 줄(글머리 `*` · `-`)을 모은다. 절은 다음 `## ` 제목 앞에서 끝난다.
export function unreleasedEntries(text) {
  const lines = String(text || '').split('\n');
  const start = lines.findIndex(l => /^## \[Unreleased\]/.test(l));
  if (start < 0) return null;
  const out = new Set();
  for (let i = start + 1; i < lines.length; i++) {
    if (/^## /.test(lines[i])) break;
    if (/^\s*[*-]\s+\S/.test(lines[i])) out.add(lines[i].trim());
  }
  return out;
}

function git(root, args) {
  return execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 3000 });
}

function unquote(t) {
  if (t.length >= 2 && ((t[0] === '"' && t.endsWith('"')) || (t[0] === "'" && t.endsWith("'")))) return t.slice(1, -1);
  return t;
}

// `gh pr create` 한 세그먼트의 기준 브랜치와 본문을 읽는다.
export function parsePrCreate(seg, cwd) {
  const toks = (seg.match(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\S+/g) || []).map(unquote);
  let base = null;
  let body = null;
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    const eq = t.startsWith('--') ? t.indexOf('=') : -1;
    const name = eq > 0 ? t.slice(0, eq) : t;
    const val = eq > 0 ? t.slice(eq + 1) : toks[i + 1];
    if (name === '--base' || name === '-B') { base = val ?? null; if (eq < 0) i++; }
    else if (name === '--body' || name === '-b') { body = val ?? ''; if (eq < 0) i++; }
    else if (name === '--body-file' || name === '-F') {
      try { body = readFileSync(resolvePath(cwd, val), 'utf8'); } catch { body = ''; }
      if (eq < 0) i++;
    }
  }
  return { base, body };
}

// 반환: null(통과 · 대상 아님) 또는 { reason }.
export function changelogVerdict({ root, seg, cwd }) {
  let headText;
  try { headText = git(root, ['show', 'HEAD:CHANGELOG.md']); } catch { return null; }
  const head = unreleasedEntries(headText);
  if (!head) return null;

  const { base: baseArg, body } = parsePrCreate(seg, cwd || root);
  if (body && EXEMPT_LINE_RE.test(body)) return null;

  let base = baseArg;
  if (!base) {
    try { base = git(root, ['symbolic-ref', '--short', 'refs/remotes/origin/HEAD']).trim().replace(/^origin\//, ''); }
    catch { base = 'main'; }
  }
  let mergeBase;
  try { mergeBase = git(root, ['merge-base', `origin/${base}`, 'HEAD']).trim(); }
  catch { return { reason: `기준 브랜치 origin/${base} 와의 머지 베이스를 구하지 못해 체인지로그 항목을 판정하지 못했습니다. fetch 뒤 다시 만듭니다.` }; }
  let before = new Set();
  try { before = unreleasedEntries(git(root, ['show', `${mergeBase}:CHANGELOG.md`])) || new Set(); } catch { /* 베이스에 파일이 없으면 모든 항목이 새 것이다 */ }

  for (const e of head) if (!before.has(e)) return null;
  return { reason: `이 브랜치는 CHANGELOG.md 의 Unreleased 에 새 항목을 더하지 않았습니다. 항목 없이 머지되면 릴리즈 워크플로가 버전을 끊지 않습니다.` };
}
