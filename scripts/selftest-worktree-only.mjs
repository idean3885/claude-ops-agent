#!/usr/bin/env node
/**
 * selftest-worktree-only.mjs — 워크트리 전용 레포의 main 워킹 카피 편집 · 커밋 차단 자체 점검 (#1542).
 *
 * `scripts/worktree-only-rules.mjs` · `pre-tool-use.mjs` 의 연결을 고쳤으면 실행한다. 차단은 발동할 때만 드러나
 * 무너지면 main 에 다른 세션의 작업이 다시 섞여도 신호가 없다.
 * 임시 저장소에 main 과 워크트리를 실제로 만들어 훅을 돌린다.
 *
 * 사용: node scripts/selftest-worktree-only.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { execFileSync, spawnSync } from 'child_process';
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from 'fs';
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
const git = (cwd, ...args) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });

const base = realpathSync(mkdtempSync(join(tmpdir(), 'worktree-only-')));
const main = join(base, 'repo');
const plain = join(base, 'plain');
for (const dir of [main, plain]) {
  mkdirSync(dir, { recursive: true });
  git(dir, 'init', '-q', '-b', 'main');
  git(dir, 'config', 'user.email', 't@example.com');
  git(dir, 'config', 'user.name', 't');
  writeFileSync(join(dir, 'a.md'), 'a\n');
}
mkdirSync(join(main, '.ops-agent'));
writeFileSync(join(main, '.ops-agent', 'worktree-only'), '# 워크트리를 만드는 명령\nscripts/new-worktree.sh <이름>\n');
writeFileSync(join(main, '.gitignore'), 'local.json\n.claude/worktrees/\n');
for (const dir of [main, plain]) {
  git(dir, 'add', '-A');
  git(dir, 'commit', '-q', '-m', 'init');
}
const wt = join(main, '.claude', 'worktrees', 'w1');
git(main, 'worktree', 'add', '-q', wt, '-b', 'w1', 'main');

function run(name, toolName, toolInput, cwd, want, env = {}) {
  const res = spawnSync('node', [hook], {
    input: JSON.stringify({ tool_name: toolName, tool_input: toolInput, cwd, session_id: 'selftest', tool_use_id: 'now' }),
    encoding: 'utf8', timeout: 30000,
    env: { ...process.env, HOME: base, OPS_AGENT_FLOW_ENTRY_DISABLE: '1', OPS_AGENT_FORBIDDEN_WORDS_DISABLE: '1', ...env },
  });
  let hs = {};
  try { hs = JSON.parse((res.stdout || '').trim()).hookSpecificOutput || {}; } catch { /* 출력 없음 */ }
  const reason = hs.permissionDecisionReason || '';
  const got = hs.permissionDecision === 'deny' && reason.includes('워크트리 전용') ? 'deny' : 'pass';
  report(got === want, name, want, got);
  return reason;
}

const reason = run('main 의 추적 파일 편집은 차단', 'Edit', { file_path: join(main, 'a.md'), old_string: 'a', new_string: 'b' }, main, 'deny');
report(reason.includes('scripts/new-worktree.sh <이름>'), '차단 메시지에 표지 파일의 워크트리 명령을 싣는다', true, reason.includes('scripts/new-worktree.sh'));
run('main 에 새 파일 쓰기는 차단 (없는 디렉토리 포함)', 'Write', { file_path: join(main, 'new', 'deep', 'b.md'), content: 'x' }, main, 'deny');
run('main 의 노트북 편집은 차단', 'NotebookEdit', { notebook_path: join(main, 'n.ipynb'), new_source: 'x' }, main, 'deny');
run('상대 경로 편집도 cwd 기준으로 본다', 'Edit', { file_path: 'a.md', old_string: 'a', new_string: 'b' }, main, 'deny');
run('워크트리 안 편집은 통과', 'Edit', { file_path: join(wt, 'a.md'), old_string: 'a', new_string: 'b' }, wt, 'pass');
run('main 의 깃이 무시하는 로컬 파일은 통과', 'Write', { file_path: join(main, 'local.json'), content: '{}' }, main, 'pass');
run('표지 없는 레포는 통과', 'Edit', { file_path: join(plain, 'a.md'), old_string: 'a', new_string: 'b' }, plain, 'pass');
run('main 에서 git commit 은 차단', 'Bash', { command: 'git commit -q -m x' }, main, 'deny');
run('main 에서 cherry-pick 은 차단', 'Bash', { command: 'git cherry-pick abc' }, main, 'deny');
run('cd 로 main 에 들어가 커밋하면 차단', 'Bash', { command: `cd ${main} && git commit -m x` }, base, 'deny');
run('git -C main commit 은 차단', 'Bash', { command: `git -C ${main} commit -m x` }, base, 'deny');
run('워크트리에서 git commit 은 통과', 'Bash', { command: 'git commit -q -m x' }, wt, 'pass');
run('main 에서 조회 · 동기화(git status · pull)는 통과', 'Bash', { command: 'git status && git pull --ff-only' }, main, 'pass');
run('main 에서 커밋 메시지에만 낱말이 있으면 통과', 'Bash', { command: 'echo "git commit" > /dev/null' }, main, 'pass');
run('main 의 MultiEdit 는 차단', 'MultiEdit', { file_path: join(main, 'a.md'), edits: [{ old_string: 'a', new_string: 'b' }] }, main, 'deny');
run('main 에서 revert 는 차단', 'Bash', { command: 'git revert --no-edit abc' }, main, 'deny');
run('main 에서 am 은 차단', 'Bash', { command: 'git am p.patch' }, main, 'deny');
run('main 에서 merge (동기화)는 통과', 'Bash', { command: 'git merge --ff-only origin/main' }, main, 'pass');
run('서브셸 괄호 안 cd 로 main 에 들어가 커밋하면 차단', 'Bash', { command: `(cd ${main} && git commit -m x)` }, wt, 'deny');
run('따옴표 안 구분자 뒤의 낱말은 명령이 아니다', 'Bash', { command: 'echo "a && git commit -m x"; gh issue view 1 --json body' }, main, 'pass');
run('히어닥 본문의 낱말은 명령이 아니다', 'Bash', { command: "cat > n.md <<'EOF'\nfix: a; git commit\nEOF" }, main, 'pass');
run('따옴표로 감싼 경로의 cd 도 따라간다', 'Bash', { command: `cd "${main}" && git commit -m x` }, wt, 'deny');
// 히어닥이 아닌 << 는 뒤 줄을 건너뛰지 않는다 (2회차 지적)
run('히어 스트링(<<<) 뒤 줄의 커밋은 차단', 'Bash', { command: 'cat <<< hello\ngit commit -m x' }, main, 'deny');
run('따옴표 안 << 뒤 줄의 커밋은 차단', 'Bash', { command: 'echo "a << b"\ngit commit -m x' }, main, 'deny');
run('산술 << 뒤 줄의 커밋은 차단', 'Bash', { command: 'echo $((1<<n))\ngit commit -m x' }, main, 'deny');
run('히어닥이 끝난 뒤 줄의 커밋은 차단', 'Bash', { command: "cat > n.md <<'EOF'\n본문\nEOF\ngit commit -m x" }, main, 'deny');
// 서브셸 안의 cd 는 괄호 밖으로 이어지지 않는다
run('서브셸에서 워크트리로 cd 한 뒤 바깥(main) 커밋은 차단', 'Bash', { command: `(cd ${wt} && true); git commit -m x` }, main, 'deny');
run('서브셸에서 main 으로 cd 한 뒤 바깥(워크트리) 커밋은 통과', 'Bash', { command: `(cd ${main} && true); git commit -m x` }, wt, 'pass');
// 예약어 뒤의 명령도 본다
run('if … then 안의 커밋은 차단', 'Bash', { command: 'if true; then git commit -m x; fi' }, main, 'deny');
run('{ } 묶음 안의 커밋은 차단', 'Bash', { command: '{ git commit -m x; }' }, main, 'deny');
run('for … do 안의 커밋은 차단', 'Bash', { command: 'for f in a; do git commit -m x; done' }, main, 'deny');
run('비활성 변수가 켜져 있으면 통과', 'Edit', { file_path: join(main, 'a.md'), old_string: 'a', new_string: 'b' }, main, 'pass', { OPS_AGENT_WORKTREE_ONLY_DISABLE: '1' });

rmSync(base, { recursive: true, force: true });
console.log(failed ? `실패 ${failed}건` : '전부 통과');
process.exit(failed ? 1 : 0);
