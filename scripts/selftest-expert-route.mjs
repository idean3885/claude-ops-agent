#!/usr/bin/env node
/**
 * selftest-expert-route.mjs — 전문가 경유 가드 자체 점검 (#1154 · #1400, ADR-0043 결정 2).
 *
 * `pre-tool-use.mjs` 를 고쳤으면 이것을 돌린다. 가드는 막을 때만 드러나 판정이 무너져도 신호가 없다.
 * 특히 메인 세션이 스스로 쓴 판정 표식이나 전문가 파일을 직접 읽은 것을 「경유」로 세면, 고치려던 원인(메인 단독 판정)이
 * 남은 채로 쓰기가 통과한다.
 *
 * 임시 HOME 에서 훅을 실제로 실행하고 지표 파일을 읽는다. 사용자의 지표 · 캐시를 건드리지 않는다.
 *
 * 사용: node scripts/selftest-expert-route.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { probe as probeTool } from './expert-route-probe.mjs';
const probe = probeTool;
import { spawnSync, execFileSync } from 'child_process';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, appendFileSync, existsSync, readFileSync, readdirSync, statSync, symlinkSync } from 'fs';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';
import { bodyHash } from './body-hash.mjs';
import { createHash } from 'crypto';

// 차단 판정을 검사하려고 켠다. 기본값은 기록만 한다 (#1492). 기본값 시험은 맨 끝에 있다.
process.env.OPS_AGENT_EXPERT_ROUTE_BLOCK = '1';

const here = dirname(fileURLToPath(import.meta.url));
const hook = join(here, 'pre-tool-use.mjs');
const TC = '/p/ops-agent/9.0.0/experts/tech-comm.md';

// ─── 대화 기록 줄 ───
const line = o => JSON.stringify(o);
const assistantUse = (name, input, id = `toolu_${name}_${Math.random().toString(36).slice(2, 8)}`) =>
  line({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id, name, input }] } });
const agentCall = (id, prompt, background = false) =>
  assistantUse('Agent', { description: '판정', subagent_type: 'general-purpose', run_in_background: background, prompt }, id);
const TC_PROMPT = `당신은 기술 커뮤니케이션 전문가입니다. 먼저 ${TC} 를 읽고 판정 모드로 아래 초안을 판정하세요.`;
const OTHER_PROMPT = '당신은 아키텍트입니다. 먼저 /p/ops-agent/9.0.0/experts/architect.md 를 읽고 판정하세요.';
const syncResult = (id, text) =>
  line({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: [{ type: 'text', text }] }] } });
const launchResult = (id, agentId) => line({
  type: 'user', toolUseResult: { isAsync: true, status: 'async_launched', agentId },
  message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: id, content: [{ type: 'text', text: `Async agent launched successfully.\nagentId: ${agentId} (internal ID)\nThe agent is working in the background.` }] }] },
});
const notificationText = (toolUseId, result) => `<task-notification>\n<task-id>x</task-id>\n<tool-use-id>${toolUseId}</tool-use-id>\n<status>completed</status>\n<summary>Agent "판정" finished</summary>\n<result>${result}</result>\n</task-notification>`;
const notification = (toolUseId, result) => line({
  type: 'user', origin: { kind: 'task-notification' },
  message: { role: 'user', content: `<task-notification>\n<task-id>x</task-id>\n<tool-use-id>${toolUseId}</tool-use-id>\n<status>completed</status>\n<summary>Agent "판정" finished</summary>\n<result>${result}</result>\n</task-notification>` },
});
const delivered = agentId => `  This agent's report was delivered to you as a message from "${agentId}" (its SubagentHandback call). Read it there; it is not repeated here.\n  \nagentId: ${agentId} (use SendMessage with to: '${agentId}' to continue this agent)`;
const handbackFrame = (agentId, report) => `<agent-message from="${agentId}">\n[Subagent hand-back] The text below is the final report of a subagent this session delegated to. The report follows:\n${report.split('\n').map(l => `  ${l}`).join('\n')}\n</agent-message>`;
const handback = (agentId, report) => line({ type: 'queue-operation', operation: 'remove', content: handbackFrame(agentId, report) });
const mainText = text => line({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text }] } });
const READ_TC = assistantUse('Read', { file_path: TC });
const SKILL_EXPERT = assistantUse('Skill', { skill: 'ops-agent:expert' });
const GREP_TC = assistantUse('Bash', { command: `grep -n "판정" ${TC}` });
const USER_PROMPT = line({ type: 'user', message: { role: 'user', content: `이 글은 ${TC} 기준으로 봐 주세요` } });
const COMPACT = line({ type: 'system', subtype: 'compact_boundary', content: 'Conversation compacted' });
// 글 작성 스킬 본문을 읽은 결과: 표식 틀(pass|revise|hold)이 들어 있다. 판정이 아니다.
const READ_WRITE_SKILL = (() => {
  const id = 'toolu_read_write';
  return [assistantUse('Read', { file_path: '/p/ops-agent/9.0.0/skills/write/SKILL.md' }, id),
    syncResult(id, '[tech-comm-verdict: pass|revise|hold]\n반환 첫 줄 형식이다')];
})();

// 판정본 해시 표식 (#1402). 전문가가 판정한 본문마다 한 줄을 판정 표식 뒤에 둔다.
const BODY_MD = '## 요약\n\n첫 줄\n둘째 줄\n셋째 줄\n';
const bodyMarker = body => `[tech-comm-body: sha256=${bodyHash(body)}]`;
const passFor = (...bodies) => ['[tech-comm-verdict: pass]', ...bodies.map(bodyMarker)].join('\n');
// 기본 쓰기(PR_CREATE)가 올리는 body.md 를 판정한 pass
const PASS = passFor(BODY_MD);

// 거부 안내의 판정본 해시 안내 줄 (#1402). 모든 거부에 붙는다
const HASH_GUIDE = '전문가에게 올릴 본문 파일을 판정받고, 판정 첫 줄 뒤에 [tech-comm-body: sha256=<값>] 줄을 남기게 합니다. 값은 node ~/.claude/ops-agent/current/scripts/body-hash.mjs <본문 파일> 이 냅니다.';

let failed = 0;
function check(name, cond, detail) {
  if (cond) { console.log(`ok   ${name}`); return; }
  failed++;
  console.log(`FAIL ${name}${detail ? ` — ${detail}` : ''}`);
}

// 본문 파일은 임시 HOME(훅 프로세스 작업 위치)과 훅 입력의 작업 위치(work/my-repo) 둘 다에 둔다.
// 판정본 대조는 훅 입력의 작업 위치 기준으로 읽고(#1402), 본문 줄 수 등 기존 판정은 훅 프로세스 작업 위치 기준이다
function writeBoth(home, name, text) {
  writeFileSync(join(home, name), text);
  if (existsSync(join(home, 'work', 'my-repo'))) writeFileSync(join(home, 'work', 'my-repo', name), text);
}

function newHome() {
  const home = mkdtempSync(join(tmpdir(), 'expert-route-'));
  mkdirSync(join(home, 'work', 'my-repo'), { recursive: true });
  writeBoth(home, 'body.md', BODY_MD);
  writeFileSync(join(home, 'work', 'my-repo', 'm.graphql'), 'mutation($id: ID!) { addComment(input: {subjectId: $id, body: "hi"}) { clientMutationId } }');
  writeBoth(home, 'review.json', JSON.stringify({ body: '가\n나\n다', path: 'a.md', line: 1 }));
  return home;
}

function runHook(home, { tool = 'Bash', input, transcript, session = 's1', agentId, toolUseId, env = {} }) {
  const payload = { tool_name: tool, tool_input: input, session_id: session, cwd: join(home, 'work', 'my-repo') };
  if (toolUseId) payload.tool_use_id = toolUseId;
  if (transcript) payload.transcript_path = transcript;
  if (agentId) { payload.agent_id = agentId; payload.agent_type = 'general-purpose'; }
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
      OPS_AGENT_EXPERT_ROUTE_DISABLE: '',
      // 호출자의 기록 자리를 물려받으면 기록이 임시 HOME 밖에 쌓여 검사가 엉뚱한 자리를 읽는다
      OPS_AGENT_EXPERT_ROUTE_DIR: '',
      ...env,
    },
  });
}

const metricsDir = home => join(home, '.claude', 'ops-agent', 'metrics');
function records(home) {
  const dir = metricsDir(home);
  if (!existsSync(dir)) return [];
  return readdirSync(dir).filter(f => /^expert-route-\d{4}-\d{2}\.jsonl$/.test(f))
    .flatMap(f => readFileSync(join(dir, f), 'utf8').trim().split('\n').filter(Boolean).map(l => JSON.parse(l)));
}

const PR_CREATE = 'gh pr create --draft --base main --title "문서 구조 변경" --body-file body.md';

// 한 케이스 = 새 HOME · 새 세션. lines 를 대화 기록으로 쓰고 PR 생성을 실행한 뒤 마지막 기록을 본다.
function scenario(name, lines, want, opts = {}) {
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, lines.map(l => l + '\n').join(''));
    const res = runHook(home, { input: { command: opts.command || PR_CREATE }, transcript, ...opts });
    check(`${name}: 가드 내부 오류 없음`, !/가드 내부 오류/.test(res.stdout || ''), (res.stdout || '').slice(0, 200));
    const recs = records(home);
    if (want === null) { check(name, recs.length === 0, `기록 ${JSON.stringify(recs)}`); return; }
    const last = recs[recs.length - 1] || {};
    const diff = Object.entries(want).filter(([k, v]) => last[k] !== v);
    check(name, recs.length === 1 && diff.length === 0, `받은 값 ${JSON.stringify(last)}`);
    // 기록의 blocked 와 훅의 거부가 같다. 기록만 막힘으로 남기고 쓰기를 통과시키는 결함을 잡는다
    if ('blocked' in want) check(`${name}: 거부 ${want.blocked ? '있음' : '없음'}`, /"permissionDecision":"deny"/.test(res.stdout || '') === want.blocked, (res.stdout || '').slice(0, 200));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 경유 판정 ───
scenario('흔적이 없으면 누락으로 막는다', [USER_PROMPT.replace(TC, '문서')],
  { verdict: 'missed', trace: 'none', surface: 'pr-create', stale: false, scope: 'self', blocked: true });
scenario('전문가 호출 결과 첫 줄이 판정 표식이면 경유 (동기 결과)',
  [agentCall('t1', TC_PROMPT), syncResult('t1', PASS + '\n결론: 보내도 됩니다')],
  { verdict: 'via', trace: 'agent', stale: false, blocked: false });
// revise · hold 는 경유로 세지 않는다. 전문가 파일 「반환 형식」대로 다시 판정받아 pass 여야 쓴다 (ADR-0043 열린 질문 둘째 항목의 결정)
scenario('마지막 판정이 보류(hold)면 누락으로 막는다',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '[tech-comm-verdict: hold]\n근거 부족')],
  { verdict: 'missed', trace: 'agent', verdictValue: 'hold', blocked: true });
scenario('마지막 판정이 수정 필요(revise)면 누락으로 막는다',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '[tech-comm-verdict: revise]\n두 곳')],
  { verdict: 'missed', trace: 'agent', verdictValue: 'revise', blocked: true });
scenario('revise 뒤 다시 판정받아 pass 면 경유',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '[tech-comm-verdict: revise]'), agentCall('t2', TC_PROMPT), syncResult('t2', PASS)],
  { verdict: 'via', verdictValue: 'pass', blocked: false });
scenario('pass 뒤 다시 받은 판정이 revise 면 마지막 판정을 따라 막는다',
  [agentCall('t1', TC_PROMPT), syncResult('t1', PASS), agentCall('t2', TC_PROMPT), syncResult('t2', '[tech-comm-verdict: revise]')],
  { verdict: 'missed', verdictValue: 'revise', blocked: true });
scenario('백그라운드 호출은 완료 알림의 결과 첫 줄로 본다',
  [agentCall('t1', TC_PROMPT, true), launchResult('t1', 'agA'), notification('t1', PASS + '\n보내도 됩니다')],
  { verdict: 'via', trace: 'agent' });
scenario('결과를 넘김(SubagentHandback)으로 받으면 넘긴 보고의 첫 줄로 본다',
  [agentCall('t1', TC_PROMPT), syncResult('t1', delivered('agB')), handback('agB', PASS + '\n결론')],
  { verdict: 'via', trace: 'agent' });
scenario('백그라운드 호출 + 넘김 보고도 경유',
  [agentCall('t1', TC_PROMPT, true), launchResult('t1', 'agC'), notification('t1', delivered('agC').trim()), handback('agC', PASS)],
  { verdict: 'via', trace: 'agent' });
scenario('전문가 호출이 표식 없이 끝나면 누락으로 막는다 (흔적은 agent)',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '결론: 좋습니다\n[tech-comm-verdict: pass]')],
  { verdict: 'missed', trace: 'agent', blocked: true });
scenario('표식 값이 셋 밖이면 판정이 아니다',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '[tech-comm-verdict: maybe]')],
  { verdict: 'missed', trace: 'agent' });
scenario('메인 텍스트의 표식은 세지 않는다 (호출 결과에 표식 없음)',
  [agentCall('t1', TC_PROMPT), syncResult('t1', '결론만'), mainText(PASS + '\n전문가 판정을 옮깁니다')],
  { verdict: 'missed', trace: 'agent' });
scenario('메인 텍스트에만 표식이 있으면 경유가 아니다',
  [mainText(PASS)],
  { verdict: 'missed', trace: 'none' });
scenario('다른 전문가 호출의 결과 표식은 세지 않는다',
  [agentCall('t1', OTHER_PROMPT), syncResult('t1', PASS)],
  { verdict: 'missed', trace: 'none' });
// 후보 줄 필터(경로 · 표식 글자)를 통과하는 프롬프트여도 전문가 파일을 가리키지 않으면 전문가 호출이 아니다
const MARKER_PROMPT = '당신은 리뷰어입니다. 반환 첫 줄에 [tech-comm-verdict: pass] 형식으로 판정을 쓰세요.';
scenario('표식 형식을 프롬프트에 적은 다른 에이전트 결과는 세지 않는다',
  [agentCall('t1', MARKER_PROMPT), syncResult('t1', PASS)],
  { verdict: 'missed', trace: 'none' });
scenario('표식 형식을 프롬프트에 적은 다른 에이전트의 백그라운드 결과도 세지 않는다',
  [agentCall('t1', MARKER_PROMPT, true), launchResult('t1', 'agE'), notification('t1', PASS)],
  { verdict: 'missed', trace: 'none' });
scenario('다른 에이전트의 넘김 보고 표식은 세지 않는다',
  [agentCall('t1', OTHER_PROMPT), syncResult('t1', delivered('agD')), handback('agD', PASS)],
  { verdict: 'missed', trace: 'none' });
scenario('메인 세션이 전문가 파일을 직접 읽기만 하면 판정 불가(인라인)이고 누락과 같이 막는다',
  [READ_TC, mainText('판정: 통과')],
  { verdict: 'unknown', trace: 'read', reason: 'inline', blocked: true });
scenario('전문가 스킬만 부르면 판정 불가 (어느 전문가인지 모름), 기록만 한다',
  [SKILL_EXPERT],
  { verdict: 'unknown', trace: 'skill', reason: 'expert-unspecified', blocked: false });
scenario('사용자 발화 · grep 으로만 경로가 나오면 흔적이 아니다',
  [USER_PROMPT, GREP_TC],
  { verdict: 'missed', trace: 'none' });
scenario('글 작성 스킬의 표식 틀(pass|revise|hold)은 판정이 아니다',
  READ_WRITE_SKILL,
  { verdict: 'missed', trace: 'none' });
scenario('경유 뒤 압축이 있었으면 afterCompact',
  [agentCall('t1', TC_PROMPT), syncResult('t1', PASS), COMPACT],
  { verdict: 'via', afterCompact: true });
scenario('대화 기록이 없으면 판정 불가, 기록만 한다', [], { verdict: 'unknown', reason: 'no-transcript', trace: 'none', blocked: false },
  { transcript: '/nonexistent/transcript.jsonl' });
scenario('대화 기록 경로가 없는 호출(자체 점검 · 수동 실행)은 세지 않는다', [], null, { transcript: '' });
scenario('예산이 모자라면 판정 불가, 기록만 한다', [agentCall('t1', TC_PROMPT), syncResult('t1', PASS)],
  { verdict: 'unknown', reason: 'budget', blocked: false }, { env: { OPS_AGENT_HOOK_BUDGET_MS: '200' } });

// ─── 실패한 쓰기는 소비를 원래대로 돌린다 (#1447) ───
// PreToolUse 에서 소비한 흔적은 그 호출이 실패로 끝나면(PostToolUseFailure) 소비 전 위치로 돌아간다. 같은 본문을 다시 쓰면 경유다
{
  const failHook = join(dirname(hook), 'post-tool-use-failure.mjs');
  const runFail = (home, id) => spawnSync('node', [failHook], {
    input: JSON.stringify({ hook_event_name: 'PostToolUseFailure', tool_name: 'Bash', tool_use_id: id, error: 'Exit code 1' }),
    encoding: 'utf8', cwd: home, env: { ...process.env, HOME: home, OPS_AGENT_EXPERT_ROUTE_DIR: '' },
  });
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, [agentCall('t1', TC_PROMPT), syncResult('t1', PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: 'gh issue edit 999999 --body-file body.md' }, transcript, toolUseId: 'tu-fail' });
    const res = existsSync(failHook) ? runFail(home, 'tu-fail') : { status: -1 };
    check('실패 훅은 0 으로 끝난다', res.status === 0, `exit ${res.status} ${res.stderr || ''}`);
    appendFileSync(transcript, mainText('이슈 번호가 없어 실패했습니다') + '\n');
    runHook(home, { input: { command: 'gh issue edit 12 --body-file body.md' }, transcript, toolUseId: 'tu-retry' });
    let recs = records(home);
    check('실패한 쓰기 뒤 같은 본문 재시도는 경유', recs[1] && recs[1].verdict === 'via' && recs[1].stale === false, JSON.stringify(recs[1]));
    // 성공한 쓰기는 소비가 남는다: 실패 훅이 오지 않은 호출 뒤에는 누락 · stale
    appendFileSync(transcript, mainText('이슈를 고쳤습니다') + '\n');
    runHook(home, { input: { command: 'gh issue edit 13 --body-file body.md' }, transcript, toolUseId: 'tu-next' });
    recs = records(home);
    check('성공한 쓰기 뒤에는 소비가 남는다', recs[2] && recs[2].verdict === 'missed' && recs[2].stale === true, JSON.stringify(recs[2]));
    check('모르는 호출의 실패는 아무것도 하지 않는다', !existsSync(failHook) || runFail(home, 'tu-unknown').status === 0, '');
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 직전 쓰기보다 앞선 흔적 ───
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, [agentCall('t1', TC_PROMPT), syncResult('t1', PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript });
    appendFileSync(transcript, mainText('PR 을 만들었습니다') + '\n');
    runHook(home, { input: { command: 'gh pr edit 12 --body-file body.md' }, transcript });
    let recs = records(home);
    check('첫 쓰기는 경유', recs[0] && recs[0].verdict === 'via' && recs[0].stale === false, JSON.stringify(recs[0]));
    check('직전 쓰기보다 앞선 판정만 있으면 누락 · stale 로 막는다', recs[1] && recs[1].verdict === 'missed' && recs[1].stale === true
      && recs[1].trace === 'agent' && recs[1].surface === 'pr-edit' && recs[1].blocked === true, JSON.stringify(recs[1]));
    appendFileSync(transcript, [agentCall('t2', TC_PROMPT), syncResult('t2', PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: 'gh pr edit 12 --body-file body.md' }, transcript });
    recs = records(home);
    check('새 판정 뒤 쓰기는 다시 경유 (이 가드가 막은 쓰기는 흔적을 소비하지 않았다)', recs[2] && recs[2].verdict === 'via' && recs[2].stale === false, JSON.stringify(recs[2]));
    // 다른 가드에 막힌 쓰기는 기록하지 않고 흔적도 소비하지 않는다
    appendFileSync(transcript, [agentCall('t3', TC_PROMPT), syncResult('t3', PASS)].map(l => l + '\n').join(''));
    // 제목의 한자는 한글과 붙은 \u5916\u90E8(외부)다. 이 파일을 다루는 셸 명령이 한자 섞임 가드에 걸리지 않게 이스케이프로 둔다.
    const hanDenied = runHook(home, { input: { command: 'gh pr create --base main --title "\u5916\u90E8연동" --body-file body.md' }, transcript });
    check('뒤 가드(한자 섞임)에 막힌 쓰기는 기록하지 않는다', /deny/.test(hanDenied.stdout || '') && /한자 섞임/.test(hanDenied.stdout || '') && records(home).length === 3, `${records(home).length}건`);
    runHook(home, { input: { command: PR_CREATE }, transcript });
    recs = records(home);
    check('막힌 쓰기는 흔적을 소비하지 않는다 (다시 만들면 경유)', recs[3] && recs[3].verdict === 'via' && recs[3].stale === false, JSON.stringify(recs[3]));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// stale 은 앞선 흔적이 판정 결과일 때만 붙인다. 판정을 받은 적이 없으면 흔적 없음과 같은 누락이다 (#1400)
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, SKILL_EXPERT + '\n');
    const first = runHook(home, { input: { command: PR_CREATE }, transcript });
    appendFileSync(transcript, mainText('PR 을 만들었습니다') + '\n');
    const second = runHook(home, { input: { command: 'gh pr edit 12 --body-file body.md' }, transcript });
    const recs = records(home);
    check('직전 쓰기 뒤 전문가 스킬 호출만 있으면 판정 불가로 기록만 한다', recs[0] && recs[0].verdict === 'unknown' && recs[0].reason === 'expert-unspecified' && !/deny/.test(first.stdout || ''), JSON.stringify(recs[0]));
    check('앞선 흔적이 전문가 스킬 호출뿐이면 stale 없이 누락으로 막는다', recs[1] && recs[1].verdict === 'missed' && recs[1].stale === false
      && recs[1].trace === 'none' && /deny/.test(second.stdout || ''), JSON.stringify(recs[1]));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 서브에이전트 ───
function subagentCase(name, parentLines, ownLines, want) {
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    writeFileSync(transcript, parentLines.map(l => l + '\n').join(''));
    if (ownLines) writeFileSync(join(home, 'proj', 'sess', 'subagents', 'agent-op1.jsonl'), ownLines.map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript, session: 'sess', agentId: 'op1' });
    const last = records(home).slice(-1)[0] || {};
    const diff = Object.entries(want).filter(([k, v]) => last[k] !== v);
    check(name, diff.length === 0, `받은 값 ${JSON.stringify(last)}`);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
const VIA = [agentCall('t1', TC_PROMPT), syncResult('t1', PASS)];
subagentCase('서브에이전트는 자기 기록의 흔적을 먼저 본다', [], VIA, { verdict: 'via', scope: 'self', agent: 'op1' });
subagentCase('자기 기록에 흔적이 없으면 상위 기록을 본다', VIA, [mainText('PR 을 씁니다')], { verdict: 'via', scope: 'parent', agent: 'op1' });
subagentCase('둘 다 없으면 자기 기록 기준 누락으로 막는다', [], [mainText('PR 을 씁니다')], { verdict: 'missed', scope: 'self', trace: 'none', blocked: true });
subagentCase('자기 기록을 못 찾으면 상위 기록으로 본다', VIA, null, { verdict: 'via', scope: 'parent' });
// 실무자가 기준을 보려고 전문가 파일을 읽어도 상위 기록의 판정이 가려지지 않는다 (ADR-0043 열린 질문 첫 항목의 결정)
subagentCase('서브에이전트 자기 기록의 전문가 파일 직접 읽기는 흔적이 아니고 상위 기록의 판정을 본다', VIA, [READ_TC], { verdict: 'via', scope: 'parent', blocked: false });
subagentCase('서브에이전트 자기 기록의 직접 읽기뿐이고 상위에 흔적이 없으면 인라인이 아니라 누락으로 막는다', [], [READ_TC], { verdict: 'missed', trace: 'none', blocked: true });
subagentCase('상위 기록(메인 세션)의 직접 읽기는 서브에이전트 쓰기에서도 인라인으로 막는다', [READ_TC], [mainText('PR 을 씁니다')], { verdict: 'unknown', scope: 'parent', reason: 'inline', blocked: true });
// 상위 기록이 예산 안에 다 읽히지 않으면 누락이 아니라 판정 불가다. 흔적 후보 줄로 채운 큰 상위 기록으로 읽기를 늦춘다
{
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    const slow = line({ type: 'user', message: { role: 'user', content: 'agentId: x' } }) + '\n';
    writeFileSync(transcript, VIA.map(l => l + '\n').join('') + slow.repeat(1200000));
    writeFileSync(join(home, 'proj', 'sess', 'subagents', 'agent-op1.jsonl'), mainText('PR 을 씁니다') + '\n');
    runHook(home, { input: { command: PR_CREATE }, transcript, session: 'sess', agentId: 'op1', env: { OPS_AGENT_HOOK_BUDGET_MS: '600' } });
    const last = records(home).slice(-1)[0] || {};
    check('상위 기록을 예산 안에 다 읽지 못하면 판정 불가(budget)', last.verdict === 'unknown' && last.reason === 'budget', JSON.stringify(last));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 표면 판별 ───
scenario('본문 줄 수를 남긴다', [], { surface: 'pr-create', bodyLines: 5 });
scenario('이슈 생성 어댑터는 issue-create', [],
  { surface: 'issue-create', bodyLines: 5 },
  { command: 'bash ~/.claude/ops-agent/current/scripts/gh-issue.sh create --title "x" --body-file body.md --type docs --no-start "백로그"' });
scenario('이슈 본문 편집은 issue-edit', [], { surface: 'issue-edit', bodyLines: 5 }, { command: 'gh issue edit 3 -R o/r -F body.md' });
scenario('PR 본문 편집은 pr-edit (본문 인자)', [], { surface: 'pr-edit', bodyLines: 2 }, { command: 'gh pr edit 3 --body "한 줄\n두 줄"' });
scenario('PR 제목만 편집은 기록하지 않는다', [], null, { command: 'gh pr edit 3 --title "새 제목"' });
scenario('이슈 제목만 편집은 기록하지 않는다', [], null, { command: 'gh issue edit 3 --title "새 제목"' });
// 댓글 · 리뷰도 기술 글이다 (ADR-0043 결정 1 · 2, 전문가 파일 「범위」 표 「이슈 · PR 본문과 댓글(리뷰 포함)」)
scenario('PR 댓글은 pr-comment', [], { surface: 'pr-comment', bodyLines: 5 }, { command: 'gh pr comment 3 --body-file body.md' });
scenario('이슈 댓글은 issue-comment', [], { surface: 'issue-comment', bodyLines: 2 }, { command: 'gh issue comment 3 -R o/r -b "한 줄\n두 줄"' });
scenario('댓글 고치기(마지막 댓글 편집)도 issue-comment', [], { surface: 'issue-comment' }, { command: 'gh issue comment 3 --edit-last --body "고친 댓글"' });
scenario('PR 리뷰 본문은 pr-review', [], { surface: 'pr-review', bodyLines: 5 }, { command: 'gh pr review 3 --comment --body-file body.md' });
scenario('PR 리뷰 본문 단축 인자(-b)도 pr-review', [], { surface: 'pr-review', bodyLines: 1 }, { command: 'gh pr review 3 --request-changes -b "고칠 곳"' });
scenario('본문 없는 리뷰(승인만)는 기록하지 않는다', [], null, { command: 'gh pr review 3 --approve' });
scenario('본문 없는 댓글 명령(마지막 댓글 삭제)은 기록하지 않는다', [], null, { command: 'gh pr comment 3 --delete-last --yes' });
scenario('gh api 이슈 · PR 댓글 작성은 api-comment', [], { surface: 'api-comment', bodyLines: 5 },
  { command: 'gh api repos/o/r/issues/3/comments -F body=@body.md' });
scenario('gh api 댓글 고치기(PATCH)는 api-comment', [], { surface: 'api-comment', bodyLines: 2 },
  { command: 'gh api -X PATCH repos/o/r/issues/comments/99 -f body="첫 줄\n둘째 줄"' });
scenario('gh api 리뷰 작성은 api-review', [], { surface: 'api-review', bodyLines: 1 },
  { command: 'gh api repos/o/r/pulls/3/reviews -f event=COMMENT -f body="리뷰 본문"' });
scenario('gh api 리뷰 댓글 작성(--input 본문)은 api-review', [], { surface: 'api-review', bodyLines: 3 },
  { command: 'gh api --method POST repos/o/r/pulls/3/comments --input review.json' });
scenario('gh api 리뷰 댓글 답글은 api-review', [], { surface: 'api-review' },
  { command: 'gh api repos/o/r/pulls/3/comments/7/replies -f body=네' });
scenario('gh api GraphQL 댓글 mutation 은 api-comment', [], { surface: 'api-comment' },
  { command: `gh api graphql -f query='mutation { addComment(input: {subjectId: "x", body: "y"}) { clientMutationId } }'` });
scenario('gh api GraphQL 리뷰 mutation 은 api-review', [], { surface: 'api-review' },
  { command: `gh api graphql -f query='mutation { addPullRequestReview(input: {pullRequestId: "x", body: "y"}) { clientMutationId } }'` });
scenario('gh api 댓글 읽기(GET)는 기록하지 않는다', [], null, { command: 'gh api repos/o/r/issues/3/comments' });
scenario('gh api 리뷰 읽기(-X GET)는 기록하지 않는다', [], null, { command: 'gh api -X GET repos/o/r/pulls/3/reviews -f per_page=100' });
scenario('gh api GraphQL 조회는 기록하지 않는다', [], null,
  { command: `gh api graphql -f query='query { repository(owner: "o", name: "r") { issue(number: 3) { comments(first: 5) { nodes { body } } } } }'` });
scenario('공유 표면이 아닌 명령은 기록하지 않는다', [], null, { command: 'gh pr view 3 --json body' });

// ─── 레포 문서: 범위 안 md 를 미는 push (push-md, #1400) ───
// 레포 문서는 초고 쓰기(Write · Edit)가 판정보다 먼저 온다. 「판정 뒤 보낸다」를 다른 사람이 읽게 되는 push 시점에 본다 (ADR-0043 결정 2).
// 커밋은 보지 않는다. push 할 커밋들(원격 추적 브랜치 이후)에 범위 안 md 변경이 있으면 표면이고, 그 push 하나가 흔적 하나를 소비한다.
// 변경 기록(CHANGELOG.md)은 커밋 메시지와 같은 장르라 범위 표 밖이다 (전문가 파일 「범위」 「다루지 않는다」).
// 레포는 로컬 bare 원격(origin)을 두고 main 을 민 뒤 feat 브랜치에서 일한다. tracking 이면 feat 도 미리 밀어 원격 추적 브랜치가 있다.
function gitRepo(home, { tracking = true } = {}) {
  const repo = join(home, 'work', 'my-repo');
  const remote = join(home, 'remote.git');
  const git = (...a) => execFileSync('git', a, { cwd: repo, stdio: ['ignore', 'pipe', 'ignore'] }).toString();
  execFileSync('git', ['init', '-q', '--bare', remote], { stdio: 'ignore' });
  git('init', '-q');
  git('config', 'user.email', 't@example.com'); git('config', 'user.name', 't'); git('config', 'commit.gpgsign', 'false');
  writeFileSync(join(repo, 'seed.txt'), 'seed\n'); git('add', '.'); git('commit', '-q', '-m', 'seed');
  git('branch', '-M', 'main');
  git('remote', 'add', 'origin', remote); git('push', '-q', 'origin', 'main'); git('remote', 'set-head', 'origin', 'main');
  git('checkout', '-q', '-b', 'feat');
  if (tracking) git('push', '-q', '-u', 'origin', 'feat');
  const write = (rel, text) => { mkdirSync(dirname(join(repo, rel)), { recursive: true }); writeFileSync(join(repo, rel), text); };
  return {
    repo, git, write,
    commit: (msg = 'x') => { git('add', '-A'); git('commit', '-q', '-m', msg); },
    push: () => git('push', '-q', '-u', 'origin', 'HEAD'),
  };
}
function repoCase(name, fn, opts = {}) {
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, '');
    fn({ home, transcript, r: gitRepo(home, opts), add: lines => appendFileSync(transcript, lines.map(l => l + '\n').join('')) });
  } catch (e) {
    failed++; console.log(`FAIL ${name} — ${e.message}`);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
const denied = res => /"permissionDecision":"deny"/.test(res.stdout || '');
const VIA2 = id => [agentCall(id, TC_PROMPT), syncResult(id, PASS)];

repoCase('md + 코드 push', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('docs/guide.md', '# 안내\n\n첫 줄\n둘째 줄\n');
  r.write('src/a.mjs', 'export {};\n');
  r.commit();
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  const recs = records(home);
  check('범위 안 md 를 미는 push 는 push-md 로 기록하고 경유를 판정한다', recs.length === 1 && recs[0].surface === 'push-md' && recs[0].verdict === 'via' && recs[0].blocked === false && !denied(res), JSON.stringify(recs));
  check('push-md 의 bodyLines 는 미는 커밋들의 md 추가 · 변경 줄 합(코드 줄은 세지 않는다)', recs[0] && recs[0].bodyLines === 4, JSON.stringify(recs[0]));
  check('push-md 는 파일 경로를 남기지 않는다', recs[0] && !JSON.stringify(recs[0]).includes('guide'), JSON.stringify(recs[0]));
});
repoCase('md 커밋', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('a.md', '가\n');
  r.git('add', 'a.md');
  const res = runHook(home, { input: { command: 'git commit -m "docs: a"' }, transcript });
  check('범위 안 md 를 담은 커밋은 기록하지도 막지도 않는다', records(home).length === 0 && !denied(res), JSON.stringify(records(home)));
  r.commit();
  runHook(home, { input: { command: PR_CREATE }, transcript });
  const recs = records(home);
  check('커밋은 흔적을 소비하지 않는다 (뒤 PR 생성이 경유)', recs.length === 1 && recs[0].surface === 'pr-create' && recs[0].verdict === 'via', JSON.stringify(recs));
});
repoCase('같은 판정 뒤 문서 커밋 둘을 push 하나로', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('a.md', '가\n'); r.commit('docs: a');
  add([mainText('커밋했습니다')]);
  r.write('b.md', '나\n'); r.commit('docs: b');
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  const recs = records(home);
  check('같은 판정 뒤 문서 커밋 둘을 push 하나로 밀면 한 줄 · 경유 (커밋의 stale 누락이 없다)', recs.length === 1 && recs[0].verdict === 'via' && recs[0].bodyLines === 2 && !denied(res), JSON.stringify(recs));
});
repoCase('같은 판정 뒤 두 번째 push', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('a.md', '가\n'); r.commit();
  runHook(home, { input: { command: 'git push' }, transcript });
  r.push();
  add([mainText('밀었습니다')]);
  r.write('b.md', '나\n'); r.commit();
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  let recs = records(home);
  check('판정 뒤 첫 push 는 경유', recs[0] && recs[0].verdict === 'via', JSON.stringify(recs[0]));
  check('같은 판정 뒤 두 번째 push 는 누락 · stale 로 막는다', recs[1] && recs[1].surface === 'push-md' && recs[1].verdict === 'missed' && recs[1].stale === true && recs[1].blocked === true && denied(res), JSON.stringify(recs[1]));
  check('거부 사유는 머리 · 전문가를 서브에이전트로 부르라는 안내 한 줄 · 판정본 해시 안내 · 비활성을 담는다',
    /\[ops-agent 전문가 경유 · 차단\]/.test(res.stdout) && /서브에이전트로 불러/.test(res.stdout) && /tech-comm-verdict: pass/.test(res.stdout)
    && res.stdout.includes(HASH_GUIDE) && /OPS_AGENT_EXPERT_ROUTE_DISABLE=1/.test(res.stdout), (res.stdout || '').slice(0, 300));
  add(VIA2('t2'));
  const again = runHook(home, { input: { command: 'git push' }, transcript });
  recs = records(home);
  check('막힌 push 는 판정을 다시 받으면 경유로 통과한다', recs[2] && recs[2].verdict === 'via' && !denied(again), JSON.stringify(recs[2]));
});
repoCase('push 가 흔적을 소비한 뒤 PR 생성', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('a.md', '가\n'); r.commit();
  runHook(home, { input: { command: 'git push' }, transcript });
  r.push();
  add([mainText('PR 을 만듭니다')]);
  const res = runHook(home, { input: { command: PR_CREATE }, transcript });
  const recs = records(home);
  check('push 가 흔적을 소비하면 PR 본문은 따로 판정받아야 한다 (없으면 누락 · stale 로 막는다)', recs[1] && recs[1].surface === 'pr-create' && recs[1].verdict === 'missed' && recs[1].stale === true && denied(res), JSON.stringify(recs));
});
repoCase('push && PR 생성 한 호출', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('d.md', 'x\n'); r.commit();
  const res = runHook(home, { input: { command: 'git push && ' + PR_CREATE }, transcript });
  let recs = records(home);
  check('한 호출의 표면마다 한 줄: push 는 경유, 뒤 PR 생성은 앞 표면이 소비해 누락 · stale 이라 호출 전체를 막는다',
    denied(res) && recs.length === 2 && recs[0].surface === 'push-md' && recs[0].verdict === 'via'
    && recs[1].surface === 'pr-create' && recs[1].verdict === 'missed' && recs[1].stale === true && recs.every(x => x.blocked === true), JSON.stringify(recs));
  check('표면이 여럿인 호출의 거부 사유는 나눠 실행하라는 줄을 담는다', /나눠 실행/.test(res.stdout || ''), (res.stdout || '').slice(0, 300));
  runHook(home, { input: { command: 'git push' }, transcript });
  recs = records(home);
  check('막힌 호출은 앞 표면의 소비도 되돌린다 (push 만 다시 하면 경유)', recs[2] && recs[2].surface === 'push-md' && recs[2].verdict === 'via' && recs[2].blocked === false, JSON.stringify(recs[2]));
});
repoCase('변경 기록 변형 파일만 push', ({ home, transcript, r }) => {
  for (const f of ['changelog.md', 'CHANGELOG.ko.md', 'CHANGELOG.zh-Hant-TW.md', 'docs/CHANGELOG-v2.md', 'CHANGELOG.1.2.md', 'CHANGELOG.old.md', 'CHANGELOG-archive.md', 'changelog/1.2.0.md', 'changelogs/a.md', '.changeset/a.md', 'CHANGES.md', 'HISTORY.md', 'NEWS.md', 'RELEASES.md', 'RELEASE_NOTES.md']) r.write(f, '* 항목\n');
  r.commit();
  runHook(home, { input: { command: 'git push' }, transcript });
  check('언어 · 판 접미와 다른 이름의 변경 기록만 미는 push 는 기록하지 않는다', records(home).length === 0, JSON.stringify(records(home)));
  r.push();
  r.write('docs/changelog-guide.md', '# 변경 기록 쓰는 법\n');
  r.write('docs/history.md', '# 설계 내력\n');
  r.write('history-of.md', '# 내력\n');
  r.write('changes-by-team.md', '# 팀별 변경\n');
  r.commit();
  runHook(home, { input: { command: 'git push' }, transcript });
  const recs = records(home);
  check('이름에 changelog 가 들어간 안내 문서 · 소문자 history · changes 문서는 레포 문서로 센다', recs.length === 1 && recs[0].bodyLines === 4, JSON.stringify(recs));
});
repoCase('코드 · 변경 기록만 push', ({ home, transcript, r }) => {
  r.write('CHANGELOG.md', '## [Unreleased]\n* 항목\n');
  r.write('src/a.mjs', 'export {};\n');
  r.commit();
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  check('코드와 CHANGELOG.md 만 미는 push 는 기록하지도 막지도 않는다', records(home).length === 0 && !denied(res), JSON.stringify(records(home)));
});
repoCase('이미 민 커밋', ({ home, transcript, r }) => {
  r.write('a.md', '가\n'); r.commit(); r.push();
  runHook(home, { input: { command: 'git push' }, transcript });
  check('미는 커밋이 없는 push(원격 추적 브랜치와 같음)는 기록하지 않는다', records(home).length === 0, JSON.stringify(records(home)));
});
repoCase('push 모양', ({ home, r }) => {
  r.write('d.md', 'x\n'); r.commit();
  for (const command of ['git push --dry-run', 'git push -n', 'git push origin --delete old', 'git push origin :old', 'git push --help']) {
    const got = probe(command, r.repo, { HOME: home });
    check(`미는 커밋이 없는 push 는 기록 없음: ${command}`, got.length === 0, JSON.stringify(got));
  }
  for (const command of [
    'git push', 'git push origin feat', 'git push -u origin HEAD', 'git push origin HEAD:feat', 'git push --force-with-lease origin feat',
    `git -C ${r.repo} push`, 'git push 2>&1 | tail -3', "bash -c 'git push'", 'git push -o ci.skip origin feat', 'git status && git push',
    'git push origin :old feat',
  ]) {
    const got = probe(command, r.repo, { HOME: home });
    check(`범위 안 md 를 미는 push 는 모양과 무관하게 push-md: ${JSON.stringify(command)}`, got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === 1, JSON.stringify(got));
  }
});
repoCase('원격 추적 브랜치가 없는 새 브랜치', ({ home, r }) => {
  r.write('docs/new.md', '가\n나\n'); r.commit();
  const got = probe('git push -u origin HEAD', r.repo, { HOME: home });
  check('원격 추적 브랜치가 없으면 원격에 없는 커밋의 md 를 센다', got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === 2, JSON.stringify(got));
}, { tracking: false });
// 기본 브랜치가 아닌 브랜치(릴리즈)에서 갈라 처음 미는 새 브랜치(hotfix)는 그 브랜치에 이미 있는 md 를 세지 않는다 (#1439)
repoCase('기본 브랜치가 아닌 브랜치에서 갈라 처음 미는 새 브랜치', ({ home, r }) => {
  r.git('checkout', '-q', '-b', 'release/1.0', 'main');
  r.write('docs/release-note.md', '가\n나\n다\n'); r.commit('release doc');
  r.git('push', '-q', 'origin', 'release/1.0');
  r.git('checkout', '-q', '-b', 'hotfix/1', 'release/1.0');
  r.write('src/fix.mjs', 'export {};\n'); r.commit('code fix');
  let got = probe('git push -u origin HEAD', r.repo, { HOME: home });
  check('베이스에 이미 있는 md 는 새 브랜치 push 의 범위가 아니다 (코드만 미는 push 는 기록 없음)', got.length === 0, JSON.stringify(got));
  r.write('docs/fix.md', '라\n'); r.commit('fix doc');
  got = probe('git push -u origin HEAD', r.repo, { HOME: home });
  check('새 브랜치 push 는 자기 커밋의 md 만 센다', got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === 1, JSON.stringify(got));
  got = probe('git push origin release/1.0:refs/heads/hotfix/2', r.repo, { HOME: home });
  check('원격에 이미 있는 커밋만 새 브랜치로 미는 push 는 기록하지 않는다', got.length === 0, JSON.stringify(got));
}, { tracking: false });
repoCase('미는 범위를 구하지 못하는 push', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('a.md', '가\n'); r.commit();
  r.git('remote', 'remove', 'origin');
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  let recs = records(home);
  check('원격 추적 브랜치도 기본 브랜치도 구하지 못하면 범위 모름으로 기록만 하고 막지 않는다',
    recs.length === 1 && recs[0].surface === 'push-md' && recs[0].range === 'unknown' && recs[0].bodyLines === null && recs[0].blocked === false && !denied(res), JSON.stringify(recs));
  runHook(home, { input: { command: PR_CREATE }, transcript });
  recs = records(home);
  check('범위를 모르는 push 는 흔적을 소비하지 않는다 (뒤 PR 생성이 경유)', recs[1] && recs[1].surface === 'pr-create' && recs[1].verdict === 'via', JSON.stringify(recs));
  for (const command of ['git push origin "$B"', 'git push --all', 'git push https://example.com/o/r.git feat']) {
    const got = probe(command, r.repo, { HOME: home });
    check(`미는 범위를 글자로 정하지 못하는 push 는 범위 모름: ${command}`, got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === null, JSON.stringify(got));
  }
});
repoCase('md Write · Edit', ({ home, transcript, r, add }) => {
  add(VIA);
  runHook(home, { tool: 'Write', input: { file_path: join(r.repo, 'doc.md'), content: '# 초고\n' }, transcript });
  runHook(home, { tool: 'Edit', input: { file_path: join(r.repo, 'doc.md'), old_string: '초고', new_string: '퇴고' }, transcript });
  check('레포 안 md 를 쓰는 Write · Edit 는 기록하지 않는다 (push 시점에 본다)', records(home).length === 0, JSON.stringify(records(home)));
  r.write('doc.md', '# 퇴고\n'); r.commit();
  runHook(home, { input: { command: 'git push' }, transcript });
  const recs = records(home);
  check('Write · Edit 는 흔적을 소비하지 않는다 (push 가 경유)', recs.length === 1 && recs[0].verdict === 'via' && recs[0].stale === false, JSON.stringify(recs));
});
repoCase('판별 도구', ({ home, r }) => {
  r.write('docs/guide.md', '# 안내\n\n첫 줄\n'); r.commit();
  const md = probe('git push', r.repo, { HOME: home });
  check('판별 도구는 범위 안 md 를 미는 push 를 push-md 와 본문 줄 수로 보인다', md.length === 1 && md[0].surface === 'push-md' && md[0].bodyLines === 3, JSON.stringify(md));
  r.push();
  r.write('src/a.mjs', 'export {};\n'); r.commit();
  const code = probe('git push', r.repo, { HOME: home });
  check('판별 도구는 코드만 미는 push 를 기록 없음으로 보인다', code.length === 0, JSON.stringify(code));
  const pr = probe('gh pr comment 1 --body "한 줄"', r.repo, { HOME: home });
  check('판별 도구는 gh 쓰기의 표면을 보인다', pr.length === 1 && pr[0].surface === 'pr-comment', JSON.stringify(pr));
});
repoCase('대외비 가드 끔', ({ home, transcript, r, add }) => {
  add(VIA);
  r.write('d.md', 'x\n'); r.commit();
  runHook(home, { input: { command: 'git push' }, transcript, env: { OPS_AGENT_CONFIDENTIAL_DISABLE: '1' } });
  check('대외비 가드를 끈 세션에서도 경유를 기록한다', records(home).length === 1, JSON.stringify(records(home)));
});

// ─── 한 호출의 여러 표면 ───
// 표면마다 한 줄씩 남기고, 흔적은 앞 표면부터 소비한다. 뒤 표면이 누락이면 호출 전체가 막히고 소비는 되돌린다.
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, VIA.map(l => l + '\n').join(''));
    const res = runHook(home, { input: { command: 'gh pr comment 3 -b "가" && gh issue comment 4 -b "나\n다"' }, transcript });
    const recs = records(home);
    check('댓글 둘 한 호출: 표면마다 한 줄, 본문 줄 수도 표면마다, 둘째는 누락 · stale 이라 호출 전체를 막는다', denied(res) && recs.length === 2 && recs[0].surface === 'pr-comment' && recs[0].bodyLines === 1
      && recs[1].surface === 'issue-comment' && recs[1].bodyLines === 2 && recs[1].verdict === 'missed' && recs[1].stale === true, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 서브에이전트 한 호출의 둘째 표면 (주장 검증 2회 권장 4) ───
{
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    writeFileSync(transcript, [agentCall('t1', TC_PROMPT), syncResult('t1', passFor('x'))].map(l => l + '\n').join(''));
    writeFileSync(join(home, 'proj', 'sess', 'subagents', 'agent-op1.jsonl'), mainText('댓글을 씁니다') + '\n');
    const res = runHook(home, { input: { command: 'gh pr comment 3 -b x && gh issue comment 4 -b y' }, transcript, session: 'sess', agentId: 'op1' });
    const recs = records(home);
    check('서브에이전트: 상위 흔적을 앞 표면이 소비하면 둘째 표면은 상위 기준 누락 · stale (호출 전체를 막는다)', /deny/.test(res.stdout || '') &&
      recs.length === 2 && recs[0].verdict === 'via' && recs[0].scope === 'parent'
      && recs[1].verdict === 'missed' && recs[1].trace === 'agent' && recs[1].stale === true && recs[1].scope === 'parent', JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 결과 없는 알림 · 보고 없는 넘김 틀 (주장 검증 2회 사소 10) ───
scenario('결과 없는 알림 뒤의 전문가 알림을 본다',
  [agentCall('o1', OTHER_PROMPT, true), agentCall('t1', TC_PROMPT, true),
    line({ type: 'user', message: { role: 'user', content: '<task-notification>\n<tool-use-id>o1</tool-use-id>\n<status>killed</status>\n</task-notification>\n'
      + notificationText('t1', PASS) } })],
  { verdict: 'via', trace: 'agent' });
scenario('보고 없는 넘김 틀 뒤의 전문가 넘김 틀을 본다',
  [agentCall('o1', OTHER_PROMPT), syncResult('o1', delivered('agO')), agentCall('t1', TC_PROMPT), syncResult('t1', delivered('agT')),
    line({ type: 'queue-operation', operation: 'remove', content: '<agent-message from="agO">\n안내만\n</agent-message>\n' + handbackFrame('agT', PASS) })],
  { verdict: 'via', trace: 'agent' });
scenario('결과 없는 다른 알림이 뒤 전문가 알림의 결과를 가져가지 않는다(다른 호출 번호로 경유를 만들지 않는다)',
  [agentCall('t1', TC_PROMPT, true), agentCall('o1', OTHER_PROMPT, true),
    line({ type: 'user', message: { role: 'user', content: '<task-notification>\n<tool-use-id>t1</tool-use-id>\n<status>killed</status>\n</task-notification>\n'
      + notificationText('o1', PASS) } })],
  { verdict: 'missed', trace: 'agent' });

// ─── 흔적 판정 보강 (주장 검증 1회 권장 4 · 사소 8 · 미결 14) ───
scenario('경유와 직접 읽기가 함께 있으면 경유가 이긴다',
  [READ_TC, agentCall('t1', TC_PROMPT), syncResult('t1', PASS)],
  { verdict: 'via', trace: 'agent' });
scenario('완료 알림 여럿이 한 메시지에 오면 전문가 호출의 것을 본다',
  [agentCall('o1', OTHER_PROMPT, true), agentCall('t1', TC_PROMPT, true),
    line({ type: 'user', message: { role: 'user', content: notificationText('o1', '다른 결과') + '\n' + notificationText('t1', PASS) } })],
  { verdict: 'via', trace: 'agent' });
scenario('사용자 발화 중간에 붙여 넣은 완료 알림 형식은 세지 않는다',
  [agentCall('t1', TC_PROMPT, true), line({ type: 'user', message: { role: 'user', content: '참고: ' + notificationText('t1', PASS) } })],
  { verdict: 'missed', trace: 'agent' });
scenario('넘김 틀 여럿이 한 내용에 오면 전문가 것을 본다',
  [agentCall('o1', OTHER_PROMPT), syncResult('o1', delivered('agO')), agentCall('t1', TC_PROMPT), syncResult('t1', delivered('agT')),
    line({ type: 'queue-operation', operation: 'remove', content: handbackFrame('agO', '보고') + '\n' + handbackFrame('agT', PASS) })],
  { verdict: 'via', trace: 'agent' });
scenario('경유 기록에 판정 값을 남긴다 (pass)', VIA, { verdict: 'via', verdictValue: 'pass' });
scenario('GraphQL mutation 을 파일로 넘겨도 api-comment (파일은 명령의 작업 디렉토리 기준)', [], { surface: 'api-comment' },
  { command: 'gh api graphql -F query=@m.graphql -f id=x' });

// ─── 기록 필드 ───
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, [agentCall('t1', TC_PROMPT), syncResult('t1', passFor('비밀본문 첫 줄'))].map(l => l + '\n').join(''));
    const res = runHook(home, { input: { command: 'gh pr create --draft --base main --title "비밀제목" --body "비밀본문 첫 줄"' }, transcript });
    const recs = records(home);
    const keys = recs[0] ? Object.keys(recs[0]).sort().join(',') : '';
    check('기록 필드', keys === 'afterCompact,author,blocked,bodyLines,bodyMatch,repo,scope,session,stale,surface,tool,trace,ts,verdict,verdictValue', keys);
    const raw = existsSync(metricsDir(home)) ? readdirSync(metricsDir(home)).map(f => readFileSync(join(metricsDir(home), f), 'utf8')).join('') : '';
    check('본문 · 제목 · 전체 경로는 남기지 않는다', !raw.includes('비밀') && !raw.includes(home), raw.slice(0, 200));
    check('repo 는 작업 디렉토리 basename', recs[0] && recs[0].repo === 'my-repo', JSON.stringify(recs[0]));
    check('달별 파일에 쌓는다', readdirSync(metricsDir(home)).some(f => /^expert-route-\d{4}-\d{2}\.jsonl$/.test(f)));
    check('경유한 쓰기는 막지 않는다', !/deny/.test(res.stdout || ''), (res.stdout || '').slice(0, 160));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 오버레이 ───
function withOverlay(body, fn) {
  const home = newHome();
  try {
    mkdirSync(join(home, '.claude', 'ops-agent'), { recursive: true });
    writeFileSync(join(home, '.claude', 'ops-agent', 'route-surfaces.local.json'), body);
    writeFileSync(join(home, 'transcript.jsonl'), '');
    return fn(home, join(home, 'transcript.jsonl'));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
const OVERLAY = JSON.stringify({ surfaces: [
  { name: 'doc-page', tool: '^mcp__docs__update_page$', pattern: '"body"', body: 'body' },
  { name: 'doc-cli', tool: '^Bash$', pattern: '^doc-cli\\s+publish\\b' },
] });
withOverlay(OVERLAY, (home, transcript) => {
  runHook(home, { tool: 'mcp__docs__update_page', input: { page_id: '1', body: '가\n나\n다' }, transcript });
  runHook(home, { input: { command: 'doc-cli publish page.md' }, transcript });
  runHook(home, { tool: 'mcp__docs__get_page', input: { page_id: '1' }, transcript });
  runHook(home, { tool: 'mcp__docs__update_page', input: { page_id: '1', title: '제목만' }, transcript });
  const recs = records(home);
  check('오버레이 mcp 표면은 그 이름으로 남긴다', recs[0] && recs[0].surface === 'doc-page' && recs[0].tool === 'mcp__docs__update_page' && recs[0].bodyLines === 3, JSON.stringify(recs[0]));
  check('오버레이 Bash 표면은 그 이름으로 남긴다', recs[1] && recs[1].surface === 'doc-cli' && recs[1].verdict === 'missed', JSON.stringify(recs[1]));
  check('오버레이 패턴에 맞지 않는 호출은 기록하지 않는다', recs.length === 2, `${recs.length}건`);
});
withOverlay('{ "surfaces": [ 깨짐', (home, transcript) => {
  const res = runHook(home, { input: { command: PR_CREATE }, transcript });
  const recs = records(home);
  check('깨진 오버레이: 알림 한 줄', /전문가 경유 지표/.test(res.stdout || '') && /route-surfaces\.local\.json/.test(res.stdout || ''), (res.stdout || '').slice(0, 200));
  check('깨진 오버레이: 내장 표면은 그대로 기록', recs.length === 1 && recs[0].surface === 'pr-create', JSON.stringify(recs));
  const res2 = runHook(home, { tool: 'Read', input: { file_path: '/x' }, transcript });
  check('깨진 오버레이: Bash · mcp 가 아니면 읽지 않는다(알림 없음)', !/전문가 경유 지표/.test(res2.stdout || ''), (res2.stdout || '').slice(0, 200));
});
withOverlay(JSON.stringify({ surfaces: [{ name: 'bad', tool: '^mcp__', pattern: '(' }] }), (home, transcript) => {
  const res = runHook(home, { tool: 'mcp__docs__update_page', input: { body: 'x' }, transcript });
  check('정규식이 틀린 오버레이도 깨진 것으로 알린다', /전문가 경유 지표/.test(res.stdout || '') && records(home).length === 0, (res.stdout || '').slice(0, 200));
});

// ─── 판별 도구: 실제 세션과 같은 설정을 보는가 · CLI ───
// 도구는 HOME 을 바꾸지 않고 경유 지표 자리(OPS_AGENT_EXPERT_ROUTE_DIR)만 돌린다. HOME 을 바꾸면 명령 · git 설정의 `~` 와
// includeIf 조건이 다른 곳으로 풀려 훅과 다른 답을 내고, HOME 을 링크로 비추면 같은 이름의 사용자 파일을 덮어쓴다(#1155 주장 검증 7 · 8회차).
{
  const fakeHome = mkdtempSync(join(tmpdir(), 'probe-real-home-'));
  const env = { HOME: fakeHome };
  // 사용자 HOME 의 파일 목록과 내용. 레포(work/)는 도구가 git diff 로 인덱스 시각 정보를 바꿀 수 있어 뺀다
  const snapshot = dir => {
    const out = [];
    const walk = d => { for (const n of readdirSync(d).sort()) { const f = join(d, n); if (f === join(fakeHome, 'work')) continue; try { if (statSync(f).isDirectory()) walk(f); else out.push(`${f.slice(fakeHome.length)}:${readFileSync(f, 'utf8')}`); } catch { out.push(`${f}:?`); } } };
    walk(dir);
    return out.join('\n');
  };
  // 호출마다 앞뒤를 찍는다. 첫 호출 뒤에 찍으면 첫 호출이 남긴 파일(다른 기능의 기록 · 캐시)은 기준에 들어가 보이지 않는다
  const homeChanges = [];
  const probe = (command, repo, extraEnv) => {
    const before = snapshot(fakeHome);
    try { return probeTool(command, repo, extraEnv); } finally {
      const after = snapshot(fakeHome);
      if (after !== before) homeChanges.push(`${command}: ${after.split('\n').filter(l => !before.split('\n').includes(l)).join(' | ').slice(0, 200)}`);
    }
  };
  try {
    const repo = join(fakeHome, 'work', 'probe-repo');
    mkdirSync(repo, { recursive: true });
    const gitEnv = { ...process.env, HOME: fakeHome };
    const git = (...a) => execFileSync('git', a, { cwd: repo, stdio: ['ignore', 'pipe', 'ignore'], env: gitEnv });
    execFileSync('git', ['init', '-q', '--bare', join(fakeHome, 'probe-remote.git')], { stdio: 'ignore', env: gitEnv });
    git('init', '-q'); git('config', 'user.email', 't@example.com'); git('config', 'user.name', 't'); git('config', 'commit.gpgsign', 'false');
    writeFileSync(join(repo, 'seed.txt'), 'seed\n'); git('add', '.'); git('commit', '-q', '-m', 'seed');
    // 원격 이름은 사용자 전역 git 설정(remote.<이름>.url)으로만 알 수 있게 둔다. 원격 추적 브랜치는 직접 만든다
    git('branch', '-M', 'trunk');
    git('update-ref', 'refs/remotes/up/trunk', 'HEAD');
    git('checkout', '-q', '-b', 'feat');
    writeFileSync(join(repo, 'note.md'), '# 메모\n'); git('add', '.'); git('commit', '-q', '-m', 'docs');
    writeFileSync(join(fakeHome, 'transcript.jsonl'), '사용자 파일\n');
    const remoteUrl = join(fakeHome, 'probe-remote.git');
    writeFileSync(join(fakeHome, '.gitconfig'), `[remote "up"]\n\turl = ${remoteUrl}\n`);
    const global = probe('git push -u up HEAD', repo, env);
    check('판별 도구는 사용자 전역 git 설정을 따른다(원격에 없는 커밋의 md 를 센다)', global.length === 1 && global[0].surface === 'push-md' && global[0].bodyLines === 1, JSON.stringify(global));
    // includeIf "gitdir:~/…" 조건도 사용자 HOME 기준으로 풀린다
    writeFileSync(join(fakeHome, '.gitconfig'), '[includeIf "gitdir:~/work/"]\n\tpath = ~/.gitconfig-work\n');
    writeFileSync(join(fakeHome, '.gitconfig-work'), `[remote "up"]\n\turl = ${remoteUrl}\n`);
    const cond = probe('git push -u up HEAD', repo, env);
    check('판별 도구는 includeIf "gitdir:~/…" 조건을 사용자 HOME 기준으로 푼다', cond.length === 1 && cond[0].bodyLines === 1, JSON.stringify(cond));
    rmSync(join(fakeHome, '.gitconfig'));
    const shown = probe('git push -u up HEAD', repo, env);
    check('전역 설정이 없으면 같은 push 는 범위 모름이다(앞 검사의 대조)', shown.length === 1 && shown[0].surface === 'push-md' && shown[0].bodyLines === null, JSON.stringify(shown));
    writeFileSync(join(fakeHome, '.gitconfig'), `[remote "up"]\n\turl = ${remoteUrl}\n`);
    // 명령의 ~ 경로
    const tilde = probe('cd ~/work/probe-repo && git push -u up HEAD', fakeHome, env);
    check('판별 도구는 명령의 ~ 를 사용자 HOME 으로 푼다', tilde.length === 1 && tilde[0].surface === 'push-md' && tilde[0].bodyLines === 1, JSON.stringify(tilde));
    // 표면 오버레이
    mkdirSync(join(fakeHome, '.claude', 'ops-agent'), { recursive: true });
    writeFileSync(join(fakeHome, '.claude', 'ops-agent', 'route-surfaces.local.json'), OVERLAY);
    const ov = probe('doc-cli publish page.md', repo, env);
    check('판별 도구는 사용자 표면 오버레이를 따른다', ov.length === 1 && ov[0].surface === 'doc-cli', JSON.stringify(ov));
    // 사용자 HOME 무변경: 위 모든 호출과 아래 두 호출 각각의 앞뒤를 비교한다
    probe('gh pr comment 1 --body "한 줄"', repo, env);
    probe('git push', repo, env);
    check('판별 도구는 호출마다 사용자 HOME 의 어떤 파일도 바꾸지 않는다(다른 기능의 기록 · 캐시, 같은 이름의 transcript.jsonl 포함)',
      homeChanges.length === 0, homeChanges.join(' / '));
    // 훅 실행 실패
    let threw = false;
    try { probe('gh pr comment 1 --body hi', repo, { ...env, NODE_OPTIONS: '--no-such-node-flag' }); } catch { threw = true; }
    check('훅을 실행하지 못하면 기록 없음이 아니라 실패로 알린다', threw);
    // CLI 종료 코드 · --repo
    const cli = (...a) => {
      const before = snapshot(fakeHome);
      const r = spawnSync('node', [join(dirname(hook), 'expert-route-probe.mjs'), ...a], { encoding: 'utf8', env: { ...process.env, HOME: fakeHome } });
      if (snapshot(fakeHome) !== before) homeChanges.push(`CLI ${a.join(' ')}`);
      return r;
    };
    const c0 = cli('--repo', repo, '--', 'gh pr comment 1 --body "한 줄"');
    check('CLI: 기록 있음은 종료 0 과 표면 · 본문 줄 수', c0.status === 0 && /pr-comment/.test(c0.stdout) && /본문 1줄/.test(c0.stdout), `${c0.status} ${c0.stdout}`);
    const c1 = cli('--repo', repo, '--', 'ls');
    check('CLI: 기록 없음은 종료 1', c1.status === 1 && /기록 없음/.test(c1.stdout), `${c1.status} ${c1.stdout}`);
    const c2 = cli('--repo', join(fakeHome, 'no-such-repo'), '--', 'gh pr comment 1 --body hi');
    check('CLI: 없는 레포 경로는 종료 2', c2.status === 2, `${c2.status} ${c2.stderr}`);
    const c3 = cli('--repo', repo);
    check('CLI: 명령이 없으면 종료 2', c3.status === 2, `${c3.status}`);
    const c4 = cli('--repo', repo, '--json', '--', 'git push -u origin HEAD');
    check('CLI: --repo 의 레포 상태로 센다', c4.status === 0 && JSON.parse(c4.stdout)[0]?.surface === 'push-md', `${c4.status} ${c4.stdout}`);
    check('CLI 도 사용자 HOME 의 어떤 파일도 바꾸지 않는다', !homeChanges.some(c => c.startsWith('CLI ')), homeChanges.join(' / '));
  } finally {
    rmSync(fakeHome, { recursive: true, force: true });
  }
}

// ─── 흔적을 소비하는 오탐 셋 (#1162) ───
// 오탐 한 줄은 그 뒤 쓰기의 흔적을 소비해 뒤 쓰기를 누락으로 만든다. 판별 도구로 실행해 기록 없음이 나와야 한다
repoCase('오탐 셋: 판별 도구 기록 없음', ({ home, r }) => {
  for (const [kind, command] of [
    ['히어닥 본문의 gh 쓰기 줄', "cat > note.txt <<'EOF'\ngh pr comment 3 --body x\ngh issue edit 4 --body y\nEOF"],
    ['히어닥 본문의 어댑터 줄', "cat > note.txt <<'EOF'\nbash scripts/gh-issue.sh create --title x --body-file b.md\nEOF"],
    ['히어닥 본문의 gh api 리뷰 줄', "cat > note.txt <<-EOF\n\tgh api repos/o/r/pulls/3/comments -f body=x\n\tEOF"],
    ['어댑터 이름을 출력', "echo 'bash scripts/gh-issue.sh create --title x'"],
    ['어댑터 이름을 따옴표 없이 출력', 'printf "%s\\n" bash scripts/gh-issue.sh create --title x'],
    ['어댑터 도움말(--help)', 'bash scripts/gh-issue.sh create --help'],
    ['어댑터 도움말(-h)', '~/.claude/ops-agent/current/scripts/gh-issue.sh create -h'],
    ['gh api 리뷰 승인만', 'gh api repos/o/r/pulls/3/reviews -f event=APPROVE'],
    ['gh api 보류 리뷰 승인 제출', 'gh api -X POST repos/o/r/pulls/3/reviews/9/events -f event=APPROVE'],
    ['GraphQL 리뷰 승인 제출', `gh api graphql -f query='mutation { submitPullRequestReview(input: {pullRequestReviewId: "x", event: APPROVE}) { clientMutationId } }'`],
    ['GraphQL 리뷰 승인 만들기', `gh api graphql -f query='mutation { addPullRequestReview(input: {pullRequestId: "x", event: APPROVE}) { clientMutationId } }'`],
  ]) {
    const got = probe(command, r.repo, { HOME: home });
    check(`오탐 셋: ${kind} 는 기록 없음`, got.length === 0, JSON.stringify(got));
  }
  // 대조: 고친 자리 옆의 쓰기는 그대로 센다
  for (const [kind, command, surfaces, bodyLines] of [
    ['히어닥 본문을 표준 입력으로 받는 PR 생성은 한 줄, 본문 줄 수는 히어닥', "gh pr create --draft --title t --body-file - <<'EOF'\n## 요약\ngh issue comment 3 --body x\nEOF", ['pr-create'], 2],
    ['히어닥 뒤 줄의 gh 쓰기는 센다', "cat > note.txt <<'EOF'\n메모\nEOF\ngh pr comment 3 --body x", ['pr-comment'], 1],
    ['셸로 실행한 어댑터 생성', "bash -e scripts/gh-issue.sh create --title 'how --help works' --type docs --no-start x", ['issue-create'], null],
    ['env 접두 어댑터 생성', 'env A=1 scripts/gh-issue.sh create --title x', ['issue-create'], null],
    ['gh api 리뷰 본문', 'gh api repos/o/r/pulls/3/reviews -f event=COMMENT -f body=x', ['api-review'], 1],
    // 본문 인자 전체를 따옴표로 감싸거나 옵션에 붙여 써도 본문이다(주장 검증 1회차 반례)
    ['gh api 리뷰 본문(인자 전체를 큰따옴표로)', 'gh api repos/o/r/pulls/3/reviews -f event=COMMENT -f "body=two words here"', ['api-review'], 1],
    ['gh api 리뷰 본문(인자 전체를 작은따옴표로)', "gh api repos/o/r/pulls/3/reviews -f event=COMMENT -f 'body=two words here'", ['api-review'], 1],
    ['gh api 리뷰 본문(--raw-field 인자 전체를 따옴표로)', 'gh api repos/o/r/pulls/3/reviews --raw-field "body=two words" -f event=REQUEST_CHANGES', ['api-review'], 1],
    ['gh api 리뷰 본문(-fbody 붙여 씀)', 'gh api repos/o/r/pulls/3/reviews -fbody=x -f event=COMMENT', ['api-review'], 1],
    ['gh api 리뷰 줄 댓글만', "gh api repos/o/r/pulls/3/reviews -f event=COMMENT -f 'comments[][body]=x' -f 'comments[][path]=a.md'", ['api-review'], null],
    ['gh api 리뷰 표준 입력(읽지 못하면 글이 있다고 본다)', 'gh api repos/o/r/pulls/3/reviews --input -', ['api-review'], null],
    ['GraphQL 리뷰 본문', `gh api graphql -f query='mutation { addPullRequestReview(input: {pullRequestId: "x", event: COMMENT, body: "y"}) { clientMutationId } }'`, ['api-review'], null],
  ]) {
    const got = probe(command, r.repo, { HOME: home });
    check(`오탐 셋 대조: ${kind}`, JSON.stringify(got.map(x => x.surface)) === JSON.stringify(surfaces) && got[0].bodyLines === bodyLines, JSON.stringify(got));
  }
});
{
  // --input JSON 에 본문도 줄 댓글도 없으면 승인만이다. 파일은 명령의 작업 디렉토리 기준
  const home = newHome();
  try {
    writeFileSync(join(home, 'work', 'my-repo', 'approve.json'), JSON.stringify({ event: 'APPROVE' }));
    writeFileSync(join(home, 'work', 'my-repo', 'lines.json'), JSON.stringify({ event: 'COMMENT', comments: [{ path: 'a.md', line: 1, body: '가' }] }));
    const approve = probe('gh api repos/o/r/pulls/3/reviews --input approve.json', join(home, 'work', 'my-repo'), { HOME: home });
    check('오탐 셋: gh api 리뷰 --input 이 승인만이면 기록 없음', approve.length === 0, JSON.stringify(approve));
    const lines = probe('gh api repos/o/r/pulls/3/reviews --input lines.json', join(home, 'work', 'my-repo'), { HOME: home });
    check('오탐 셋 대조: gh api 리뷰 --input 에 줄 댓글이 있으면 api-review', lines.length === 1 && lines[0].surface === 'api-review', JSON.stringify(lines));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
{
  // 오탐이 흔적을 소비하지 않는다: 오탐 모양 호출 뒤의 실제 쓰기가 경유로 남는다
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, VIA.map(l => l + '\n').join(''));
    runHook(home, { input: { command: "cat > note.txt <<'EOF'\ngh pr comment 3 --body x\nEOF" }, transcript });
    runHook(home, { input: { command: 'gh api repos/o/r/pulls/3/reviews -f event=APPROVE' }, transcript });
    runHook(home, { input: { command: 'bash scripts/gh-issue.sh create --help' }, transcript });
    runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('오탐 셋: 오탐 모양 호출이 흔적을 소비하지 않아 뒤 PR 생성이 경유', recs.length === 1 && recs[0].surface === 'pr-create' && recs[0].verdict === 'via', JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 내용 변경 없는 md 삭제 · 이름 변경 (#1162) ───
// 범위 표 「다루지 않는다」: 내용 변경 없는 파일 삭제 · 이름 변경은 글을 쓰지 않아 레포 문서 push 로 세지 않는다.
// 파일이 남은 채 줄만 지운 것, 이름을 바꾸며 내용도 고친 것은 센다
for (const [kind, change, want] of [
  ['삭제만', r => r.git('rm', '-q', 'docs/a.md'), null],
  ['이름 변경만', r => r.git('mv', 'docs/a.md', 'docs/b.md'), null],
  ['이름 변경과 내용 수정', r => { r.git('mv', 'docs/a.md', 'docs/b.md'); r.write('docs/b.md', '# 안내\n\n첫 줄\n둘째 줄\n셋째 줄\n덧붙인 줄\n'); }, 6],
  ['줄만 삭제', r => r.write('docs/a.md', '# 안내\n\n첫 줄\n'), 0],
]) {
  repoCase(`md ${kind}`, ({ home, r }) => {
    r.write('docs/a.md', '# 안내\n\n첫 줄\n둘째 줄\n셋째 줄\n');
    r.commit(); r.push();
    change(r); r.commit('docs: 정리');
    const got = probe('git push', r.repo, { HOME: home });
    if (want === null) check(`md ${kind} 을 미는 push 는 기록 없음`, got.length === 0, JSON.stringify(got));
    else check(`md ${kind} 을 미는 push 는 push-md, 본문 줄 수 ${want}`, got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === want, JSON.stringify(got));
  });
}
repoCase('md 이름 변경과 다른 md 수정', ({ home, r }) => {
  r.write('docs/a.md', '가\n'); r.write('docs/c.md', '나\n'); r.commit(); r.push();
  r.git('mv', 'docs/a.md', 'docs/b.md');
  r.write('docs/c.md', '나\n다\n'); r.commit();
  const got = probe('git push', r.repo, { HOME: home });
  check('md 이름 변경만 한 파일과 다른 md 수정을 미는 push 는 수정한 md 줄만 센다', got.length === 1 && got[0].surface === 'push-md' && got[0].bodyLines === 1, JSON.stringify(got));
});

// ─── gh 쓰기 표면의 도움말 (#1162) ───
// gh 는 --help · -h 를 받으면 도움말만 내고 쓰지 않는다. 따옴표 안 글자는 인자가 아니다
repoCase('gh 쓰기 도움말: 판별 도구 기록 없음', ({ home, r }) => {
  for (const command of [
    'gh pr create --help',
    'gh pr create -h',
    'gh issue comment 3 --body x --help',
    'gh issue edit 3 --body x --help',
    'gh pr edit 3 --body x -h',
    'gh pr comment 3 --body x -h',
    'gh pr review 3 --comment --body x --help',
    'gh -R o/r pr create --title t --body b --help',
  ]) {
    const got = probe(command, r.repo, { HOME: home });
    check(`gh 쓰기 도움말은 기록 없음: ${command}`, got.length === 0, JSON.stringify(got));
  }
  for (const [command, surface] of [
    ["gh pr create --title 'how -h works' --body b", 'pr-create'],
    ['gh pr comment 3 --body "see --help"', 'pr-comment'],
  ]) {
    const got = probe(command, r.repo, { HOME: home });
    check(`gh 쓰기 대조(따옴표 안 도움말 글자는 센다): ${command}`, got.length === 1 && got[0].surface === surface, JSON.stringify(got));
  }
});

// ─── 대화 기록 이어 읽기 (#1162) ───
// 읽는 중인 마지막 줄(줄바꿈 전)은 읽은 것으로 치지 않고 다음 호출이 다시 읽는다
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    const result = syncResult('t1', PASS);
    writeFileSync(transcript, agentCall('t1', TC_PROMPT) + '\n' + result.slice(0, 40));
    runHook(home, { input: { command: 'gh pr comment 3 --body x' }, transcript });
    appendFileSync(transcript, result.slice(40) + '\n');
    runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('이어 읽기: 앞 호출이 쓰는 중이던 줄은 다음 호출이 처음부터 다시 읽는다', recs.length === 2 && recs[0].verdict === 'missed'
      && recs[1].verdict === 'via' && recs[1].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
// 기록이 읽은 위치보다 짧아지면(새로 쓰임) 처음부터 읽는다
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, (mainText('가'.repeat(4000)) + '\n').repeat(3));
    runHook(home, { input: { command: 'gh pr comment 3 --body x' }, transcript });
    writeFileSync(transcript, VIA.map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('이어 읽기: 기록이 줄면 처음부터 읽는다(새 기록의 경유를 본다)', recs.length === 2 && recs[1].verdict === 'via' && recs[1].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
// 예산이 모자라 판정 불가로 남긴 쓰기는 흔적을 소비하지 않는다. 다음 호출이 이어 읽어 경유를 본다
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, VIA.map(l => l + '\n').join(''));
    runHook(home, { input: { command: 'gh pr comment 3 --body x' }, transcript, env: { OPS_AGENT_HOOK_BUDGET_MS: '200' } });
    runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('이어 읽기: 예산 부족은 판정 불가(budget)이고 흔적을 소비하지 않는다', recs.length === 2 && recs[0].verdict === 'unknown' && recs[0].reason === 'budget'
      && recs[1].verdict === 'via' && recs[1].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 표면 판별 · 기록 (#1162) ───
scenario('gh api 리뷰 수정(PUT)은 api-review', [], { surface: 'api-review', bodyLines: 1 },
  { command: 'gh api -X PUT repos/o/r/pulls/3/reviews/9 -f body="고친 리뷰"' });
scenario('gh api 리뷰 수정을 --method PUT 으로 줘도 api-review', [], { surface: 'api-review' },
  { command: 'gh api --method PUT repos/o/r/pulls/3/reviews/9 -f body=x' });
{
  // 누락은 막고, 판정 불가(대화 기록 없음)는 기록만 하고 통과시킨다
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, mainText('흔적 없음') + '\n');
    const res = runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('누락으로 기록한 쓰기는 막는다', recs.length === 1 && recs[0].verdict === 'missed' && recs[0].blocked === true && /deny/.test(res.stdout || '') && res.status === 0,
      `${JSON.stringify(recs)} ${(res.stdout || '').slice(0, 160)}`);
    const unknown = runHook(home, { input: { command: PR_CREATE }, transcript: join(home, 'none.jsonl') });
    check('판정 불가(대화 기록 없음)로 기록한 쓰기는 막지 않는다', records(home).length === 2 && records(home)[1].verdict === 'unknown' && records(home)[1].blocked === false && !/deny/.test(unknown.stdout || ''),
      `${JSON.stringify(records(home))} ${(unknown.stdout || '').slice(0, 160)}`);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
{
  // 기록 필드: 판정 불가는 reason 을 남기고 verdictValue 는 없다. 서브에이전트는 agent 를 남긴다. 상위 기록의 직접 읽기라 인라인이다
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    writeFileSync(transcript, READ_TC + '\n');
    runHook(home, { input: { command: PR_CREATE }, transcript, session: 'sess', agentId: 'op1' });
    const recs = records(home);
    const keys = recs[0] ? Object.keys(recs[0]).sort().join(',') : '';
    check('기록 필드(판정 불가 · 서브에이전트)', keys === 'afterCompact,agent,blocked,bodyLines,bodyMatch,reason,repo,scope,session,stale,surface,tool,trace,ts,verdict', keys);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
{
  // 판정 불가 갈래: 서브에이전트 자기 기록을 예산 안에 다 읽지 못하면 상위 기록으로 넘어가지 않고 판정 불가.
  // 상위 기록은 비워 둔다. 비어 있으면 남은 예산과 무관하게 다 읽혀, 자기 기록의 읽다 만 상태로 누락을 내는 길이 열린다
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    writeFileSync(transcript, '');
    const slow = line({ type: 'user', message: { role: 'user', content: 'agentId: x' } }) + '\n';
    writeFileSync(join(home, 'proj', 'sess', 'subagents', 'agent-op1.jsonl'), slow.repeat(1200000));
    runHook(home, { input: { command: PR_CREATE }, transcript, session: 'sess', agentId: 'op1', env: { OPS_AGENT_HOOK_BUDGET_MS: '600' } });
    const last = records(home).slice(-1)[0] || {};
    check('자기 기록을 예산 안에 다 읽지 못하면 판정 불가(budget, 읽다 만 자기 기록으로 누락을 내지 않는다)', last.verdict === 'unknown' && last.reason === 'budget', JSON.stringify(last));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
{
  // 자체 점검은 호출자의 기록 자리 변수를 물려받지 않는다: 호출자에 그 변수가 있어도 기록은 임시 HOME 에 쌓인다
  const decoy = mkdtempSync(join(tmpdir(), 'expert-route-decoy-'));
  const saved = process.env.OPS_AGENT_EXPERT_ROUTE_DIR;
  process.env.OPS_AGENT_EXPERT_ROUTE_DIR = decoy;
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, '');
    runHook(home, { input: { command: PR_CREATE }, transcript });
    check('자체 점검은 호출자의 기록 자리 변수(OPS_AGENT_EXPERT_ROUTE_DIR)를 물려받지 않는다',
      records(home).length === 1 && readdirSync(decoy).length === 0, `임시 HOME ${records(home).length}건, 호출자 자리 ${readdirSync(decoy).join(',')}`);
  } finally {
    if (saved === undefined) delete process.env.OPS_AGENT_EXPERT_ROUTE_DIR; else process.env.OPS_AGENT_EXPERT_ROUTE_DIR = saved;
    rmSync(home, { recursive: true, force: true });
    rmSync(decoy, { recursive: true, force: true });
  }
}

// 기록 자리 바꾸기 변수는 경유 지표의 기록 · 캐시만 옮긴다. 다른 기능(플로우 진입)의 기록은 사용자 자리에 그대로 쌓인다
repoCase('기록 자리 바꾸기의 범위', ({ home, transcript, r }) => {
  const moved = mkdtempSync(join(tmpdir(), 'expert-route-moved-'));
  try {
    r.write('d.md', 'x\n'); r.commit();
    runHook(home, { input: { command: 'git push' }, transcript, env: { OPS_AGENT_EXPERT_ROUTE_DIR: moved, OPS_AGENT_FLOW_ENTRY_DISABLE: '' } });
    const movedMetrics = existsSync(join(moved, 'metrics')) ? readdirSync(join(moved, 'metrics')) : [];
    check('기록 자리 바꾸기: 경유 지표는 바꾼 자리에 쌓인다', movedMetrics.some(f => /^expert-route-/.test(f)) && records(home).length === 0, movedMetrics.join(','));
    check('기록 자리 바꾸기: 다른 기능(플로우 진입)의 기록은 사용자 자리 그대로', existsSync(join(metricsDir(home), 'flow-entry.jsonl')) && !movedMetrics.includes('flow-entry.jsonl'),
      `사용자 자리 ${existsSync(metricsDir(home)) ? readdirSync(metricsDir(home)).join(',') : '없음'} · 바꾼 자리 ${movedMetrics.join(',')}`);
  } finally {
    rmSync(moved, { recursive: true, force: true });
  }
});

// ─── 비활성 · 무관 호출 ───
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, '');
    const off = runHook(home, { input: { command: PR_CREATE }, transcript, env: { OPS_AGENT_EXPERT_ROUTE_DISABLE: '1' } });
    check('OPS_AGENT_EXPERT_ROUTE_DISABLE=1 이면 기록하지도 막지도 않는다', records(home).length === 0 && !/deny/.test(off.stdout || ''), (off.stdout || '').slice(0, 160));
    runHook(home, { input: { command: 'ls' }, transcript });
    runHook(home, { tool: 'Read', input: { file_path: TC }, transcript });
    runHook(home, { tool: 'Write', input: { file_path: join(home, 'work', 'my-repo', 'tool.mjs'), content: 'export {};\n' }, transcript });
    runHook(home, { tool: 'Edit', input: { file_path: join(home, 'work', 'my-repo', 'tool.mjs'), old_string: 'export', new_string: 'export const a = 1;' }, transcript });
    runHook(home, { tool: 'mcp__docs__update_page', input: { body: 'x' }, transcript });
    check('무관 호출(셸 · 읽기 · 코드 파일 쓰기 · 오버레이 없는 mcp)은 지표 · 캐시 디렉토리를 만들지 않는다',
      !existsSync(metricsDir(home)) && !existsSync(join(home, '.claude', 'ops-agent', '.cache', 'expert-route')));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// ─── 판별 도구를 링크 경로로 실행 (#1193) ───
{
  const dir = mkdtempSync(join(tmpdir(), 'probe-link-'));
  try {
    const repo = join(dir, 'repo');
    execFileSync('git', ['init', '-q', repo]);
    const link = join(dir, 'current');
    symlinkSync(dirname(fileURLToPath(import.meta.url)), link);
    const r = spawnSync('node', [join(link, 'expert-route-probe.mjs'), '--repo', repo, '--', 'git status'], { encoding: 'utf8' });
    check('판별 도구를 링크 경로로 실행해도 동작한다: 기록 없는 명령은 「기록 없음」 · 종료 코드 1',
      r.status === 1 && r.stdout.includes('기록 없음'), `status=${r.status} stdout=${JSON.stringify(r.stdout)}`);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// ─── 판정본 대조 (#1402) ───
// 공유 표면 쓰기는 올리는 본문이 전문가가 pass 로 판정한 본문과 같을 때만 경유다. pass 뒤 메인 세션이 본문을 고쳐 올리면
// 판정받지 않은 문장이 판정받은 것처럼 나간다. 그래서 본문마다 정규화 해시가 마지막 pass 판정의 판정본 해시 표식에 있어야 한다.
function bodyCase(name, { lines, setup, command = PR_CREATE, tool = 'Bash', input, overlay }, want, denyText) {
  const home = newHome();
  try {
    if (overlay) {
      mkdirSync(join(home, '.claude', 'ops-agent'), { recursive: true });
      writeFileSync(join(home, '.claude', 'ops-agent', 'route-surfaces.local.json'), overlay);
    }
    if (setup) setup(home);
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, lines.map(l => l + '\n').join(''));
    const res = runHook(home, { tool, input: input || { command }, transcript });
    const last = records(home).slice(-1)[0] || {};
    const diff = Object.entries(want).filter(([k, v]) => last[k] !== v);
    check(name, diff.length === 0, `받은 값 ${JSON.stringify(last)}`);
    // 기록의 blocked 와 훅의 거부가 같아야 한다. 기록만 막힘으로 남기고 쓰기를 통과시키는 결함을 잡는다
    if ('blocked' in want) check(`${name}: 거부 ${want.blocked ? '있음' : '없음'}`, denied(res) === want.blocked, (res.stdout || '').slice(0, 200));
    if (denyText) {
      let reason = '';
      try { reason = JSON.parse(res.stdout).hookSpecificOutput.permissionDecisionReason || ''; } catch { /* 거부 없음 */ }
      check(`${name}: 거부 사유 「${denyText.trim()}」`, reason.includes(denyText), reason.slice(0, 300));
    }
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
const judged = result => [agentCall('t1', TC_PROMPT), syncResult('t1', result)];
const BODY_HEAD = '의 본문이 기술 커뮤니케이션 전문가가 pass 로 판정한 본문과 다릅니다: ';
const MISMATCH_TEXT = `${BODY_HEAD}올리는 본문이 판정받은 본문과 다릅니다. 고친 본문을 다시 판정받으세요\n${HASH_GUIDE}\n`;
const NO_HASH_TEXT = `${BODY_HEAD}판정 결과에 판정본 해시 표식이 없습니다\n${HASH_GUIDE}\n`;

bodyCase('판정받은 본문을 그대로 올리면 경유 (bodyMatch match)', { lines: judged(PASS) },
  { verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('pass 뒤 메인 세션이 본문을 고쳐 올리면 막는다 (body-mismatch)',
  { lines: judged(PASS), setup: home => writeBoth(home, 'body.md', BODY_MD.replace('둘째 줄', '고친 둘째 줄')) },
  { verdict: 'missed', reason: 'body-mismatch', bodyMatch: 'mismatch', verdictValue: 'pass', blocked: true }, MISMATCH_TEXT);
bodyCase('판정본 해시 표식이 없는 pass 는 막는다 (no-body-hash)', { lines: judged('[tech-comm-verdict: pass]\n결론: 보내도 됩니다') },
  { verdict: 'missed', reason: 'no-body-hash', bodyMatch: 'no-hash', blocked: true }, NO_HASH_TEXT);
{
  // 대조로 막힌 쓰기도 다른 차단과 같이 흔적을 소비하지 않는다. 다시 판정받으면 그 판정으로 쓴다
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, judged(PASS).map(l => l + '\n').join(''));
    writeBoth(home, 'body.md', '고친 글\n');
    const first = runHook(home, { input: { command: PR_CREATE }, transcript });
    appendFileSync(transcript, [agentCall('t2', TC_PROMPT), syncResult('t2', passFor('고친 글'))].map(l => l + '\n').join(''));
    const second = runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('대조로 막힌 뒤 고친 본문을 다시 판정받으면 경유',
      denied(first) && !denied(second) && recs.length === 2 && recs[0].reason === 'body-mismatch' && recs[1].verdict === 'via' && recs[1].bodyMatch === 'match' && recs[1].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
bodyCase('넘김 보고(들여쓴 줄)의 판정본 해시 표식도 읽는다',
  { lines: [agentCall('t1', TC_PROMPT), syncResult('t1', delivered('agH')), handback('agH', PASS)] },
  { verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('메인 텍스트의 판정본 해시 표식은 세지 않는다',
  { lines: [...judged('[tech-comm-verdict: pass]'), mainText(bodyMarker(BODY_MD))] },
  { verdict: 'missed', reason: 'no-body-hash', blocked: true });
bodyCase('판정 표식 첫 줄 앞의 해시 표식은 판정본이 아니다',
  { lines: judged(`${bodyMarker(BODY_MD)}\n[tech-comm-verdict: pass]`) },
  { verdict: 'missed', trace: 'agent', blocked: true });
bodyCase('끝 공백 · CRLF · 앞뒤 빈 줄 차이는 같은 본문이다',
  { lines: judged(PASS), setup: home => writeBoth(home, 'body.md', '\r\n\r\n' + BODY_MD.split('\n').map(l => (l ? `${l} \t` : l)).join('\r\n') + '\r\n\r\n') },
  { verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('줄 앞 공백 차이는 다른 본문이다 (뜻이 바뀔 수 있는 차이)',
  { lines: judged(PASS), setup: home => writeBoth(home, 'body.md', BODY_MD.replace('첫 줄', '  첫 줄')) },
  { verdict: 'missed', bodyMatch: 'mismatch', blocked: true });
// 한 쓰기가 본문 여럿을 올리면 본문마다 판정본 해시가 있어야 한다 (review.json 의 body 와 body 필드)
const TWO_BODIES = 'gh api repos/o/r/pulls/3/reviews -f body=가 --input review.json';
bodyCase('본문 여럿 중 하나만 판정받았으면 막는다', { lines: judged(passFor('가')), command: TWO_BODIES },
  { surface: 'api-review', verdict: 'missed', reason: 'body-mismatch', blocked: true }, MISMATCH_TEXT);
bodyCase('본문 여럿을 모두 판정받았으면 경유', { lines: judged(passFor('가', '가\n나\n다')), command: TWO_BODIES },
  { surface: 'api-review', verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('명령 인자 본문(--body "…")의 셸 이스케이프는 셸이 푼 글자로 대조한다',
  { lines: judged(passFor('그는 "예" 라고 했다')), command: 'gh pr comment 1 --body "그는 \\"예\\" 라고 했다"' },
  { verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('히어닥 본문도 대조한다 (고친 본문은 막는다)',
  { lines: judged(passFor('판정받은 글')), command: "gh pr comment 1 --body-file - <<'EOF'\n고친 글\nEOF" },
  { verdict: 'missed', reason: 'body-mismatch', blocked: true });
bodyCase('셸 변수로 넘긴 본문은 대조하지 않는다 (흔적 기준만)',
  { lines: judged('[tech-comm-verdict: pass]'), command: 'gh pr comment 1 --body "$BODY"' },
  { verdict: 'via', bodyMatch: 'n/a', blocked: false });
bodyCase('판정 불가 · 누락에는 bodyMatch n/a', { lines: [] }, { verdict: 'missed', bodyMatch: 'n/a', blocked: true });

// 본문 파일 상대 경로는 명령 안 cd 를 따라 그 세그먼트의 작업 위치 기준으로 읽는다. 훅 작업 위치의 같은 이름 파일을 읽으면
// 판정받은 본문을 올려도 막히거나(오차단), 고친 본문이 판정본처럼 지나간다
const cdSetup = home => {
  mkdirSync(join(home, 'cdtmp'), { recursive: true });
  writeFileSync(join(home, 'cdtmp', 'b.md'), '판정받은 글\n');
  writeFileSync(join(home, 'work', 'my-repo', 'b.md'), '훅 작업 위치의 다른 글\n');
};
bodyCase('cd 뒤 상대 경로 본문 파일은 cd 한 위치의 파일로 대조한다', {
  lines: judged(passFor('판정받은 글')), setup: cdSetup,
  command: 'cd ../../cdtmp && bash gh-issue.sh create --title t --body-file b.md --type feat',
}, { surface: 'issue-create', verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('cd 뒤 상대 경로여도 훅 작업 위치의 같은 이름 파일은 읽지 않는다', {
  lines: judged(passFor('훅 작업 위치의 다른 글')), setup: cdSetup,
  command: 'cd ../../cdtmp && bash gh-issue.sh create --title t --body-file b.md --type feat',
}, { surface: 'issue-create', verdict: 'missed', reason: 'body-mismatch', blocked: true });
bodyCase('cd 가 없으면 훅 작업 위치 기준으로 읽는다', {
  lines: judged(passFor('훅 작업 위치의 다른 글')), setup: cdSetup,
  command: 'gh issue comment 1 --body-file b.md',
}, { verdict: 'via', bodyMatch: 'match', blocked: false });
bodyCase('셸 변수 cd 뒤 상대 경로 본문 파일은 대조하지 않는다 (n/a)', {
  lines: judged('[tech-comm-verdict: pass]'), setup: cdSetup,
  command: 'cd "$D" && gh issue comment 1 --body-file b.md',
}, { verdict: 'via', bodyMatch: 'n/a', blocked: false });

// 오버레이 Bash 표면은 bodyFile(옵션 이름)이 있으면 그 파일을 본문으로 대조한다. 없으면 대조하지 않는다
const BODYFILE_OVERLAY = JSON.stringify({ surfaces: [
  { name: 'doc-cli', tool: '^Bash$', pattern: '^doc-cli\\s+publish\\b', bodyFile: 'body-file' },
  { name: 'doc-page', tool: '^mcp__docs__update_page$', pattern: '"body"', body: 'body' },
] });
bodyCase('오버레이 bodyFile 표면: 판정받은 파일을 올리면 경유',
  { lines: judged(PASS), overlay: BODYFILE_OVERLAY, command: 'doc-cli publish --body-file body.md' },
  { surface: 'doc-cli', verdict: 'via', bodyMatch: 'match', bodyLines: 5, blocked: false });
bodyCase('오버레이 bodyFile 표면: 판정 뒤 고친 파일은 막는다',
  { lines: judged(PASS), overlay: BODYFILE_OVERLAY, command: 'doc-cli publish --body-file body.md', setup: home => writeBoth(home, 'body.md', '다른 글\n') },
  { surface: 'doc-cli', verdict: 'missed', reason: 'body-mismatch', blocked: true }, MISMATCH_TEXT);
bodyCase('오버레이 본문 필드(mcp)도 대조한다',
  { lines: judged(passFor('가\n나')), overlay: BODYFILE_OVERLAY, tool: 'mcp__docs__update_page', input: { page_id: '1', body: '가\n고친 나' } },
  { surface: 'doc-page', verdict: 'missed', reason: 'body-mismatch', blocked: true });
bodyCase('본문 필드 없는 오버레이 Bash 표면은 대조하지 않는다',
  { lines: judged('[tech-comm-verdict: pass]'), overlay: OVERLAY, command: 'doc-cli publish --body-file body.md' },
  { surface: 'doc-cli', verdict: 'via', bodyMatch: 'n/a', blocked: false });

// 작성 주체: 판정본이 직전 쓰기 뒤 메인 세션 Write 의 글과 같으면 main. 막지 않는다
const mainWrite = content => assistantUse('Write', { file_path: '/w/body.md', content });
bodyCase('메인 세션이 Write 로 쓴 초고를 판정받아 올리면 author main (막지 않는다)',
  { lines: [mainWrite(BODY_MD.replace(/\n/g, '\r\n')), ...judged(PASS)] },
  { verdict: 'via', bodyMatch: 'match', author: 'main', blocked: false });
bodyCase('메인 세션 Write 가 없으면 author other', { lines: [mainWrite('다른 초고\n'), ...judged(PASS)] },
  { verdict: 'via', author: 'other', blocked: false });
bodyCase('본문을 모르는 표면도 판정본 해시로 작성 주체를 남긴다',
  { lines: [mainWrite('셸 본문\n'), ...judged(passFor('셸 본문'))], command: 'gh pr comment 1 --body "$BODY"' },
  { verdict: 'via', bodyMatch: 'n/a', author: 'main', blocked: false });
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, [mainWrite(BODY_MD), ...judged(PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript });
    appendFileSync(transcript, [agentCall('t2', TC_PROMPT), syncResult('t2', PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('직전 쓰기 앞의 메인 Write 는 작성 주체로 세지 않는다',
      recs.length === 2 && recs[0].author === 'main' && recs[1].verdict === 'via' && recs[1].author === 'other', JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
{
  // 서브에이전트가 쓰면 작성 주체는 상위(메인 세션) 기록의 Write 로 가른다. 자기 기록의 Write 는 실무자의 글이다
  const home = newHome();
  try {
    const transcript = join(home, 'proj', 'sess.jsonl');
    mkdirSync(join(home, 'proj', 'sess', 'subagents'), { recursive: true });
    writeFileSync(transcript, mainText('위임') + '\n');
    writeFileSync(join(home, 'proj', 'sess', 'subagents', 'agent-op1.jsonl'), [mainWrite(BODY_MD), ...judged(PASS)].map(l => l + '\n').join(''));
    runHook(home, { input: { command: PR_CREATE }, transcript, session: 'sess', agentId: 'op1' });
    const recs = records(home);
    check('서브에이전트 자기 기록의 Write 는 메인 세션 작성이 아니다 (author other)',
      recs.length === 1 && recs[0].verdict === 'via' && recs[0].scope === 'self' && recs[0].author === 'other', JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

// push-md 는 본문을 하나로 정할 수 없어 대조하지 않는다 (흔적 기준만)
repoCase('판정본 대조: push-md', ({ home, transcript, r, add }) => {
  add(judged('[tech-comm-verdict: pass]'));
  r.write('docs/a.md', '가\n'); r.commit();
  const res = runHook(home, { input: { command: 'git push' }, transcript });
  const recs = records(home);
  check('push-md 는 판정본 해시가 없어도 경유 (bodyMatch n/a)', recs.length === 1 && recs[0].surface === 'push-md' && recs[0].verdict === 'via' && recs[0].bodyMatch === 'n/a' && !denied(res), JSON.stringify(recs));
});

// 정규화 · 해시는 훅과 판정본 해시 도구가 같은 값을 낸다. 전문가는 도구 출력으로 표식을 쓰므로, 둘이 어긋나면 판정받은 본문도 막힌다
{
  const dir = mkdtempSync(join(tmpdir(), 'body-hash-'));
  try {
    const file = join(dir, 'b.md');
    writeFileSync(file, '\n\n제목 \t\r\n\r\n본문\n\n');
    const r = spawnSync('node', [join(here, 'body-hash.mjs'), file], { encoding: 'utf8' });
    const expected = createHash('sha256').update('제목\n\n본문', 'utf8').digest('hex');
    check('판정본 해시 도구: 정규화(CRLF · 끝 공백 · 앞뒤 빈 줄) 뒤 sha256 한 줄', r.status === 0 && r.stdout === `${expected}\n`, JSON.stringify(r.stdout));
    const bad = spawnSync('node', [join(here, 'body-hash.mjs')], { encoding: 'utf8' });
    check('판정본 해시 도구: 파일 인자가 없으면 종료 코드 2', bad.status === 2, `status=${bad.status}`);
    const home = newHome();
    try {
      writeBoth(home, 'body.md', readFileSync(file, 'utf8'));
      const transcript = join(home, 'transcript.jsonl');
      writeFileSync(transcript, judged(`[tech-comm-verdict: pass]\n[tech-comm-body: sha256=${r.stdout.trim()}]`).map(l => l + '\n').join(''));
      runHook(home, { input: { command: PR_CREATE }, transcript });
      const recs = records(home);
      check('판정본 해시 도구의 출력으로 쓴 표식을 훅이 같은 본문으로 본다', recs.length === 1 && recs[0].bodyMatch === 'match' && recs[0].verdict === 'via', JSON.stringify(recs));
    } finally {
      rmSync(home, { recursive: true, force: true });
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// ─── 금지 표현 사전 대조 (#1442) ───
// 판정을 통과한 본문이어도 사전에 걸리면 막는다. 전문가가 놓친 표기를 결정적으로 잡는 자리다
{
  const BAD = '## 요약\n\n대상 3종을 고친다\n';
  const CODE_ONLY = '## 요약\n\n`3종` 표기는 쓰지 않는다\n\n```\n대상 3종\n```\n\n~~~\n대상 4종\n~~~\n';
  bodyCase('pass 본문이라도 금지 표현이 있으면 막는다', { lines: judged(passFor(BAD)), setup: home => writeBoth(home, 'body.md', BAD) },
    { verdict: 'forbidden', reason: 'forbidden-words', blocked: true }, '「3종」 → 대상 이름 나열');
  bodyCase('코드 · 인라인 코드 안의 금지 표현은 대조하지 않는다', { lines: judged(passFor(CODE_ONLY)), setup: home => writeBoth(home, 'body.md', CODE_ONLY) },
    { verdict: 'via', bodyMatch: 'match', blocked: false });
  const home = newHome();
  try {
    // 사전으로 막힌 쓰기는 판정을 소비하지 않는다. 같은 판정이 판정한 다른(고친) 본문은 그대로 쓴다
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, judged(passFor(BAD, BODY_MD)).map(l => l + '\n').join(''));
    writeBoth(home, 'body.md', BAD);
    const first = runHook(home, { input: { command: PR_CREATE }, transcript });
    writeBoth(home, 'body.md', BODY_MD);
    const second = runHook(home, { input: { command: PR_CREATE }, transcript });
    const recs = records(home);
    check('사전으로 막힌 쓰기는 판정을 소비하지 않는다',
      denied(first) && !denied(second) && recs.length === 2 && recs[0].reason === 'forbidden-words' && recs[1].verdict === 'via' && recs[1].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
  const dir = mkdtempSync(join(tmpdir(), 'body-hash-'));
  try {
    writeFileSync(join(dir, 'b.md'), BAD);
    const r = spawnSync('node', [join(here, 'body-hash.mjs'), join(dir, 'b.md')], { encoding: 'utf8' });
    check('판정본 해시 도구: 금지 표현을 표준 오류로 알리고 해시는 그대로 낸다', r.status === 0 && r.stdout === `${bodyHash(BAD)}\n` && r.stderr.includes('「3종」'), JSON.stringify(r));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// ─── 체크 칸만 다른 본문 (#1443) ───
// 이 세션에서 통과한 본문과 체크 칸 상태만 다르면 판정 없이 통과한다. 글자가 하나라도 다르면 다시 판정받는다
{
  const TODO = '## Todo\n\n- [ ] 첫 일\n- [ ] 둘째 일\n';
  const CHECKED = TODO.replace('- [ ] 첫 일', '- [x] 첫 일');
  const EDITED = CHECKED.replace('둘째 일', '둘째 일 고침');
  const OTHER = '## 다른 글\n\n본문\n';
  const run = (home, transcript, body) => { writeBoth(home, 'body.md', body); return runHook(home, { input: { command: PR_CREATE }, transcript }); };
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, judged(passFor(TODO)).map(l => l + '\n').join(''));
    const first = run(home, transcript, TODO);
    const checked = run(home, transcript, CHECKED);
    const unchecked = run(home, transcript, TODO);
    const edited = run(home, transcript, EDITED);
    const recs = records(home);
    check('통과한 본문의 체크 칸만 바꾸면 판정 없이 경유 (checkbox-only)',
      !denied(first) && !denied(checked) && recs[1].verdict === 'via' && recs[1].reason === 'checkbox-only' && recs[1].bodyMatch === 'checkbox-only' && recs[1].blocked === false, JSON.stringify(recs[1]));
    check('체크를 되돌려도 경유', !denied(unchecked) && recs[2].bodyMatch === 'checkbox-only', JSON.stringify(recs[2]));
    check('체크 칸 밖의 글자가 바뀌면 막는다', denied(edited) && recs[3].verdict === 'missed' && recs[3].blocked === true, JSON.stringify(recs[3]));
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
  const home2 = newHome();
  try {
    // 체크 칸 쓰기는 판정 흔적을 소비하지 않는다. 그 사이 받은 다른 본문의 판정은 그 본문이 쓴다
    const transcript = join(home2, 'transcript.jsonl');
    writeFileSync(transcript, judged(passFor(TODO)).map(l => l + '\n').join(''));
    run(home2, transcript, TODO);
    appendFileSync(transcript, [agentCall('t2', TC_PROMPT), syncResult('t2', passFor(OTHER))].map(l => l + '\n').join(''));
    const checked = run(home2, transcript, CHECKED);
    const other = run(home2, transcript, OTHER);
    const recs = records(home2);
    check('체크 칸 쓰기는 다른 본문의 판정을 소비하지 않는다',
      !denied(checked) && !denied(other) && recs[1].bodyMatch === 'checkbox-only' && recs[2].verdict === 'via' && recs[2].bodyMatch === 'match' && recs[2].stale === false, JSON.stringify(recs));
  } finally {
    rmSync(home2, { recursive: true, force: true });
  }
  const home4 = newHome();
  try {
    // 한 호출에서 앞 표면은 일치하고 뒤 표면이 막히면 호출 전체가 막히고, 앞 표면의 본문도 통과 본문으로 남지 않는다
    const transcript = join(home4, 'transcript.jsonl');
    writeFileSync(transcript, judged(passFor(TODO)).map(l => l + '\n').join(''));
    writeBoth(home4, 'other.md', OTHER);
    writeBoth(home4, 'body.md', TODO);
    const both = runHook(home4, { input: { command: 'gh pr edit 12 --body-file body.md && gh pr comment 12 --body-file other.md' }, transcript });
    writeBoth(home4, 'body.md', CHECKED);
    const after = runHook(home4, { input: { command: 'gh pr edit 12 --body-file body.md' }, transcript });
    check('막힌 호출의 앞 표면 본문은 통과 본문으로 남지 않는다', denied(both) && denied(after), JSON.stringify(records(home4)));
  } finally {
    rmSync(home4, { recursive: true, force: true });
  }
  const home3 = newHome();
  try {
    // 통과한 적 없는 본문은 체크 칸만 다른 것이 아니다. 막힌 쓰기는 통과 본문으로 남지 않는다
    const transcript = join(home3, 'transcript.jsonl');
    writeFileSync(transcript, '');
    const blockedFirst = run(home3, transcript, TODO);
    const again = run(home3, transcript, CHECKED);
    check('막힌 본문은 통과 본문으로 남지 않는다', denied(blockedFirst) && denied(again), JSON.stringify(records(home3)));
  } finally {
    rmSync(home3, { recursive: true, force: true });
  }
}

// ─── 긴급 모드 갈래 (#1471) ───
// 사람이 연 emergency 갈래가 살아 있으면 경유 기록 · 차단을 모두 건너뛴다. all · 만료 · 환경변수 전체 허용은 이 갈래가 아니다.
function emergencyCase(name, { scopes, expiresIn = 600000, env = {} }, wantBlocked) {
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, line({ type: 'user', message: { role: 'user', content: '긴급 배포' } }) + '\n');
    const cache = join(home, '.claude', 'ops-agent', '.cache');
    mkdirSync(cache, { recursive: true });
    writeFileSync(join(cache, 'action-gate-allow.json'), JSON.stringify({ expiresAt: Date.now() + expiresIn, scopes }));
    const res = runHook(home, { input: { command: PR_CREATE }, transcript, env });
    const recs = records(home);
    const blocked = /"permissionDecision":"deny"/.test(res.stdout || '');
    check(`긴급 모드: ${name}`, blocked === wantBlocked && (wantBlocked ? recs.length === 1 : recs.length === 0),
      `거부 ${blocked} · 기록 ${recs.length}건`);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}
emergencyCase('emergency 갈래가 열려 있으면 판정 없이 통과하고 기록하지 않는다', { scopes: ['emergency'] }, false);
emergencyCase('다른 갈래와 함께 열어도 통과', { scopes: ['repo-merge', 'emergency'] }, false);
emergencyCase('all 은 긴급 갈래가 아니다', { scopes: ['all'] }, true);
emergencyCase('만료된 긴급 갈래는 닫힌 것이다', { scopes: ['emergency'], expiresIn: -1000 }, true);
emergencyCase('환경변수 전체 허용은 긴급 갈래를 열지 않는다', { scopes: ['emergency'], env: { OPS_AGENT_ACTION_GATE_ALLOW: '1' } }, true);

// ─── 기본값: 기록만 한다 (#1492) ───
{
  const home = newHome();
  try {
    const transcript = join(home, 'transcript.jsonl');
    writeFileSync(transcript, mainText('흔적 없음') + '\n');
    const res = runHook(home, { input: { command: PR_CREATE }, transcript, env: { OPS_AGENT_EXPERT_ROUTE_BLOCK: '' } });
    const recs = records(home);
    check('차단 스위치가 꺼져 있으면 누락은 기록만 하고 막지 않는다', recs.length === 1 && recs[0].verdict === 'missed' && recs[0].blocked !== true && !/deny/.test(res.stdout || ''),
      `${JSON.stringify(recs)} ${(res.stdout || '').slice(0, 160)}`);
  } finally { rmSync(home, { recursive: true, force: true }); }
}

console.log(failed ? `\n실패 ${failed}건` : '\n전부 통과');
process.exit(failed ? 1 : 0);
