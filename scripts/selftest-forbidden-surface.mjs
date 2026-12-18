#!/usr/bin/env node
/**
 * selftest-forbidden-surface.mjs — 공유 표면 쓰기의 금지 표현 가드 자체 점검 (#1442 · #1534).
 *
 * pre-tool-use.mjs 는 이슈 · PR 본문 · 댓글 · 리뷰(gh · gh api · 오버레이 도구)의 본문을 금지 표현 사전과 대조해 막는다.
 * 막을 때만 드러나는 가드라 표면 판별이나 본문 추출이 무너지면 금지 표현이 신호 없이 전송된다.
 * 전문가 경유 기록은 #1534 에서 없앴다. 그 기록 · 캐시가 다시 생기지 않는지도 본다.
 *
 * 사용: node scripts/selftest-forbidden-surface.mjs
 */
import { spawnSync } from 'child_process';
import { mkdtempSync, mkdirSync, writeFileSync, existsSync, rmSync } from 'fs';
import { join, dirname } from 'path';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';

const here = dirname(fileURLToPath(import.meta.url));
const hook = join(here, 'pre-tool-use.mjs');
const BAD = '## 요약\n\n대상 3종을 고친다\n';
const GOOD = '## 요약\n\n대상 이미지 셋을 고친다\n';
const CODE_ONLY = '## 요약\n\n`3종` 표기는 쓰지 않는다\n\n```\n대상 3종\n```\n';
const HEADER = '[ops-agent 금지 표현 · 차단]';

let failed = 0;
function check(name, cond, detail) {
  console.log(`${cond ? 'ok  ' : 'FAIL'} ${name}`);
  if (!cond) { failed++; if (detail) console.log(`     ${String(detail).slice(0, 400)}`); }
}

function newHome() {
  const home = mkdtempSync(join(tmpdir(), 'forbidden-surface-'));
  mkdirSync(join(home, 'work', 'my-repo'), { recursive: true });
  return home;
}

function runHook(home, { tool = 'Bash', input, env = {} }) {
  const payload = { tool_name: tool, tool_input: input, session_id: 's1', cwd: join(home, 'work', 'my-repo'), transcript_path: join(home, 't.jsonl') };
  writeFileSync(payload.transcript_path, '');
  return spawnSync('node', [hook], {
    input: JSON.stringify(payload),
    encoding: 'utf8',
    cwd: home,
    env: {
      ...process.env,
      HOME: home,
      OPS_AGENT_CONFIDENTIAL_DISABLE: '',
      OPS_AGENT_WHAT_GUARD_DISABLE: '1',
      OPS_AGENT_ACTION_GATE_DISABLE: '1',
      OPS_AGENT_FINAL_CHECK_DISABLE: '1',
      OPS_AGENT_FLOW_ENTRY_DISABLE: '1',
      OPS_AGENT_BODY_LINT_DISABLE: '1',
      OPS_AGENT_FORBIDDEN_WORDS_DISABLE: '',
      ...env,
    },
  });
}

const denied = res => /"permissionDecision":"deny"/.test(res.stdout || '') && (res.stdout || '').includes(HEADER);

// 한 케이스 = 새 HOME. files 를 작업 위치에 쓰고 명령을 실행한 뒤 막혔는지 본다.
function surfaceCase(name, { files = {}, command, tool, input, env, overlay }, wantDeny, wantText) {
  const home = newHome();
  try {
    for (const [f, body] of Object.entries(files)) writeFileSync(join(home, 'work', 'my-repo', f), body);
    if (overlay) {
      mkdirSync(join(home, '.claude', 'ops-agent'), { recursive: true });
      writeFileSync(join(home, '.claude', 'ops-agent', 'route-surfaces.local.json'), overlay);
    }
    const res = runHook(home, { tool, input: input || { command }, env });
    const ok = denied(res) === wantDeny && (!wantText || (res.stdout || '').includes(wantText));
    check(name, ok, res.stdout || res.stderr);
    return { home, res };
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 표면별 본문 추출 ───
surfaceCase('PR 생성 본문 파일의 금지 표현을 막는다', { files: { 'body.md': BAD }, command: 'gh pr create --title t --body-file body.md' }, true, '「3종」');
surfaceCase('금지 표현이 없으면 통과한다', { files: { 'body.md': GOOD }, command: 'gh pr create --title t --body-file body.md' }, false);
surfaceCase('코드 · 인라인 코드 안의 금지 표현은 대조하지 않는다', { files: { 'body.md': CODE_ONLY }, command: 'gh pr create --title t --body-file body.md' }, false);
surfaceCase('이슈 댓글 인자 본문(--body)을 막는다', { command: 'gh issue comment 1 --body "대상 3종을 고친다"' }, true);
surfaceCase('이슈 본문 편집(-F)을 막는다', { files: { 'b.md': BAD }, command: 'gh issue edit 1 -F b.md' }, true);
surfaceCase('히어닥 본문을 막는다', { command: "gh pr comment 1 --body-file - <<'EOF'\n대상 3종을 고친다\nEOF" }, true);
surfaceCase('PR 리뷰 본문을 막는다', { command: 'gh pr review 1 --comment --body "대상 3종"' }, true);
surfaceCase('gh api 댓글 본문(-f body=)을 막는다', { command: 'gh api repos/o/r/issues/1/comments -f body="대상 3종"' }, true);
surfaceCase('gh api 리뷰 입력 파일(--input)의 body 를 막는다', { files: { 'r.json': JSON.stringify({ body: '대상 3종' }) }, command: 'gh api repos/o/r/pulls/3/reviews --input r.json' }, true);
surfaceCase('셸 변수로 넘긴 본문은 대조하지 않는다', { command: 'gh pr comment 1 --body "$BODY"' }, false);
surfaceCase('도움말 인자는 쓰기가 아니다', { command: 'gh pr comment --help --body "대상 3종"' }, false);
surfaceCase('cd 뒤 상대 경로 본문 파일도 그 위치에서 읽는다', { files: { 'body.md': BAD }, command: 'cd /nonexistent-dir-x && gh pr create --body-file body.md' }, false);

// ─── 오버레이 표면 ───
const OVERLAY = JSON.stringify({ surfaces: [{ name: 'doc-publish', tool: '^Bash$', pattern: '\\bdoc-cli\\s+publish\\b', bodyFile: 'body-file' },
  { name: 'mcp-doc', tool: '^mcp__doc__', pattern: 'publish', body: 'content' }] });
surfaceCase('오버레이 Bash 표면의 본문 파일을 막는다', { files: { 'body.md': BAD }, overlay: OVERLAY, command: 'doc-cli publish --body-file body.md' }, true);
surfaceCase('오버레이 MCP 표면의 본문 필드를 막는다', { overlay: OVERLAY, tool: 'mcp__doc__publish', input: { content: '대상 3종', action: 'publish' } }, true);
{
  const r = surfaceCase('깨진 오버레이는 알림 한 줄을 내고 내장 표면만 본다', { files: { 'body.md': BAD }, overlay: '{', command: 'gh pr create --body-file body.md' }, true);
  check('깨진 오버레이 알림', /route-surfaces\.local\.json/.test(r.res.stdout || ''), r.res.stdout);
}

// ─── 비활성 · 경유 기록 제거 ───
surfaceCase('OPS_AGENT_FORBIDDEN_WORDS_DISABLE=1 이면 막지 않는다', { files: { 'body.md': BAD }, command: 'gh pr create --body-file body.md', env: { OPS_AGENT_FORBIDDEN_WORDS_DISABLE: '1' } }, false);
{
  const home = newHome();
  try {
    writeFileSync(join(home, 'work', 'my-repo', 'body.md'), GOOD);
    runHook(home, { input: { command: 'gh pr create --body-file body.md' } });
    runHook(home, { input: { command: 'git push origin main' } });
    const base = join(home, '.claude', 'ops-agent');
    check('전문가 경유 캐시를 남기지 않는다', !existsSync(join(base, '.cache', 'expert-route')));
    check('전문가 경유 기록 파일이 없다', !existsSync(join(base, 'metrics', `expert-route-${new Date().toISOString().slice(0, 7)}.jsonl`)));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

console.log(failed ? `\n실패 ${failed}건` : '\n전부 통과');
process.exit(failed ? 1 : 0);
