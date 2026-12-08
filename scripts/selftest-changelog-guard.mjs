#!/usr/bin/env node
// selftest-changelog-guard.mjs — 체인지로그 누락 가드 (#1451) 를 실제 훅 진입점으로 시험한다.
// 임시 원격(bare) · 클론 레포를 만들고, 브랜치 상태마다 `gh pr create` 가 막히는지 본다.

import { spawnSync, execFileSync } from 'child_process';
import { mkdtempSync, writeFileSync, mkdirSync } from 'fs';
import { join, dirname } from 'path';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';

const hook = join(dirname(fileURLToPath(import.meta.url)), 'pre-tool-use.mjs');
const home = mkdtempSync(join(tmpdir(), 'clg-home-'));
let failed = 0;

const git = (cwd, ...args) => execFileSync('git', ['-C', cwd, '-c', 'user.name=t', '-c', 'user.email=t@example.com', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });

function makeRepo(changelog) {
  const bare = mkdtempSync(join(tmpdir(), 'clg-bare-'));
  execFileSync('git', ['init', '-q', '--bare', '-b', 'main', bare]);
  const repo = mkdtempSync(join(tmpdir(), 'clg-repo-'));
  execFileSync('git', ['clone', '-q', bare, repo], { stdio: 'ignore' });
  git(repo, 'checkout', '-q', '-b', 'main');
  mkdirSync(join(repo, '.ops-agent'));
  writeFileSync(join(repo, '.ops-agent', 'repo-type.json'), '{"type": "storage", "allow": ["skip-draft"]}');
  writeFileSync(join(repo, 'CHANGELOG.md'), changelog);
  git(repo, 'add', '.');
  git(repo, 'commit', '-q', '-m', 'init');
  git(repo, 'push', '-q', 'origin', 'main');
  git(repo, 'remote', 'set-head', 'origin', 'main');
  git(repo, 'checkout', '-q', '-b', 'feat/1');
  return repo;
}

const CL_EMPTY = '# Changelog\n\n## [Unreleased]\n\n## [1.0.0] - 2026-01-01\n\n### Fixed\n* 처음 (#1)\n';
const CL_OLD_ENTRY = '# Changelog\n\n## [Unreleased]\n\n### Fixed\n* 이전 항목 (#2)\n\n## [1.0.0] - 2026-01-01\n';

function commitChangelog(repo, text, msg = 'change') {
  writeFileSync(join(repo, 'CHANGELOG.md'), text);
  git(repo, 'commit', '-q', '-am', msg);
}
function commitOther(repo) {
  writeFileSync(join(repo, 'a.txt'), String(Math.random()));
  git(repo, 'add', 'a.txt');
  git(repo, 'commit', '-q', '-m', 'other');
}

function run(cwd, command) {
  const r = spawnSync('node', [hook], {
    input: JSON.stringify({ tool_name: 'Bash', cwd, session_id: 'clg', tool_input: { command } }),
    encoding: 'utf8',
    env: { ...process.env, HOME: home, OPS_AGENT_ACTION_GATE_ALLOW: '1', OPS_AGENT_FINAL_CHECK_DISABLE: '1', OPS_AGENT_FLOW_ENTRY_DISABLE: '1', OPS_AGENT_EXPERT_ROUTE_DISABLE: '1' },
  });
  try {
    const o = JSON.parse((r.stdout || '').trim());
    return o.hookSpecificOutput?.permissionDecisionReason || '';
  } catch { return ''; }
}
const blocked = reason => reason.includes('체인지로그 가드');
const CREATE = 'gh pr create --base main --title "x" --body "y"';

const cases = [];

// 1. 새 항목 없음 → 차단
{ const r = makeRepo(CL_EMPTY); commitOther(r); cases.push(['항목 없는 브랜치는 막는다', blocked(run(r, CREATE))]); }
// 2. 새 항목 있음 → 통과
{ const r = makeRepo(CL_EMPTY); commitChangelog(r, CL_EMPTY.replace('## [Unreleased]\n', '## [Unreleased]\n\n### Fixed\n* 새 항목 (#3)\n')); cases.push(['새 항목이 있으면 통과', !blocked(run(r, CREATE))]); }
// 3. 본문 파일의 예외 줄 → 통과
{ const r = makeRepo(CL_EMPTY); commitOther(r); const f = join(r, '..', `body-${Date.now()}.md`); writeFileSync(f, '## What\n\n* 문서\n\n체인지로그 없음: 내부 문서만 바꾼다\n'); cases.push(['본문 파일의 예외 줄이면 통과', !blocked(run(r, `gh pr create --base main --title "x" --body-file ${f}`))]); }
// 4. 인라인 본문의 예외 줄 → 통과
{ const r = makeRepo(CL_EMPTY); commitOther(r); cases.push(['인라인 본문의 예외 줄이면 통과', !blocked(run(r, 'gh pr create --base main --title "x" --body "체인지로그 없음: 테스트만"'))]); }
// 5. 사유 없는 예외 줄 → 차단
{ const r = makeRepo(CL_EMPTY); commitOther(r); cases.push(['사유 없는 예외 줄은 막는다', blocked(run(r, 'gh pr create --base main --title "x" --body "체인지로그 없음:"'))]); }
// 6. Unreleased 가 없는 레포 → 판정하지 않음
{ const r = makeRepo('# Changelog\n\n## [1.0.0]\n* a\n'); commitOther(r); cases.push(['Unreleased 없는 레포는 판정하지 않는다', !blocked(run(r, CREATE))]); }
// 7. 기준 브랜치가 릴리즈를 끊어 Unreleased 를 비웠어도, 베이스에 이미 있던 항목은 새 항목으로 치지 않는다
{
  const r = makeRepo(CL_OLD_ENTRY);
  commitOther(r);
  git(r, 'checkout', '-q', 'main');
  commitChangelog(r, CL_EMPTY, 'release');
  git(r, 'push', '-q', 'origin', 'main');
  git(r, 'checkout', '-q', 'feat/1');
  cases.push(['머지 베이스에 있던 항목은 새 항목이 아니다', blocked(run(r, CREATE))]);
}
// 8. 기준 브랜치를 구할 수 없음 → 판정 불가로 차단
{ const r = makeRepo(CL_EMPTY); commitOther(r); const reason = run(r, 'gh pr create --base nope --title "x" --body "y"'); cases.push(['기준 브랜치를 못 구하면 판정 불가로 막는다', blocked(reason) && reason.includes('판정하지 못했습니다')]); }
// 9. PR 생성이 아닌 명령은 보지 않는다
{ const r = makeRepo(CL_EMPTY); commitOther(r); cases.push(['PR 생성이 아니면 보지 않는다', !blocked(run(r, 'gh pr view 1'))]); }

for (const [name, ok] of cases) {
  if (!ok) failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}`);
}
if (failed) { console.error(`체인지로그 가드: ${failed}건 실패`); process.exit(1); }
console.log('체인지로그 가드: 전부 통과');
