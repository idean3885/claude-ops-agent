#!/usr/bin/env node
/**
 * selftest-skill-use.mjs — 스킬 사용 지표 · 세션 시작 경로 요약 자체 점검 (#1135).
 *
 * `pre-tool-use.mjs` 의 스킬 사용 기록이나 `session-start.mjs` 의 경로 요약을 고쳤으면 이것을 돌린다.
 * 기록이 무너지면 사용 횟수가 조용히 틀리고, 요약이 무너지면 누락 수가 조용히 틀린다.
 * 두 경우 모두 오류 없이 지나간다.
 *
 * 임시 HOME 에서 훅을 실제로 실행한다. 사용자의 지표 · 캐시 파일을 건드리지 않는다.
 *
 * 사용: node scripts/selftest-skill-use.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { spawnSync } from 'child_process';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, existsSync, readFileSync, readdirSync } from 'fs';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';

const here = dirname(fileURLToPath(import.meta.url));
const preHook = join(here, 'pre-tool-use.mjs');
const startHook = join(here, 'session-start.mjs');

let failed = 0;
function check(name, cond, detail) {
  if (cond) { console.log(`ok   ${name}`); return; }
  failed++;
  console.log(`FAIL ${name}${detail ? ` — ${detail}` : ''}`);
}

function withHome(fn) {
  const home = mkdtempSync(join(tmpdir(), 'skill-use-'));
  try { return fn(home); } finally { rmSync(home, { recursive: true, force: true }); }
}

function runPre(home, toolName, toolInput, sessionId = 's1', extraEnv = {}) {
  return spawnSync('node', [preHook], {
    input: JSON.stringify({ tool_name: toolName, tool_input: toolInput, session_id: sessionId, cwd: join(home, 'work', 'my-repo') }),
    encoding: 'utf8',
    env: {
      ...process.env, HOME: home,
      OPS_AGENT_CONFIDENTIAL_DISABLE: '', OPS_AGENT_WHAT_GUARD_DISABLE: '1', OPS_AGENT_ACTION_GATE_DISABLE: '1',
      OPS_AGENT_FINAL_CHECK_DISABLE: '1', OPS_AGENT_FLOW_ENTRY_DISABLE: '', OPS_AGENT_SKILL_USE_DISABLE: '',
      ...extraEnv,
    },
  });
}

function metricFiles(home) {
  const dir = join(home, '.claude', 'ops-agent', 'metrics');
  return existsSync(dir) ? readdirSync(dir).filter(f => f.startsWith('skill-use-')) : [];
}
function skillRecords(home) {
  return metricFiles(home).flatMap(f => readFileSync(join(home, '.claude', 'ops-agent', 'metrics', f), 'utf8')
    .trim().split('\n').filter(Boolean).map(l => JSON.parse(l)));
}

// ─── 기록 ───

// 다른 플러그인 스킬은 네임스페이스를 남긴다. 플러그인마다 같은 이름의 스킬이 있다 (실측: 실제 Skill 입력은 「플러그인:이름」)
withHome(home => {
  runPre(home, 'Skill', { skill: 'other-plugin:expert' });
  runPre(home, 'Skill', { skill: 'ops-agent:expert' });
  runPre(home, 'Read', { file_path: join(home, '.claude', 'plugins', 'cache', 'mkt', 'other-plugin', '1.0.0', 'skills', 'review', 'SKILL.md') });
  const names = skillRecords(home).map(r => r.skill).sort().join(',');
  check('다른 플러그인 스킬은 「플러그인:이름」, ops-agent 는 이름만 남긴다', names === 'expert,other-plugin:expert,other-plugin:review', names);
});
const install = home => join(home, '.claude', 'plugins', 'cache', 'mkt', 'ops-agent', '9.0.0', 'skills');

withHome(home => {
  const res = runPre(home, 'Skill', { skill: 'ops-agent:flow', args: 'SECRET-ARGS 이슈 1135' });
  const recs = skillRecords(home);
  check('Skill 호출은 스킬 이름(네임스페이스 없이)으로 한 줄 남긴다', recs.length === 1 && recs[0].skill === 'flow', JSON.stringify(recs));
  check('기록 필드는 ts · session · skill · repo 넷뿐이다',
    recs.length === 1 && Object.keys(recs[0]).sort().join(',') === 'repo,session,skill,ts', JSON.stringify(recs[0]));
  check('repo 는 작업 디렉토리 basename 이다', recs[0] && recs[0].repo === 'my-repo');
  const raw = metricFiles(home).map(f => readFileSync(join(home, '.claude', 'ops-agent', 'metrics', f), 'utf8')).join('');
  check('Skill 의 args 는 남기지 않는다', !raw.includes('SECRET-ARGS'));
  check('달별 파일에 쌓는다', metricFiles(home).length === 1 && /^skill-use-\d{4}-\d{2}\.jsonl$/.test(metricFiles(home)[0]), metricFiles(home).join());
  check('기록이 판정을 바꾸지 않는다(차단 없음)', !/deny/.test(res.stdout || ''), (res.stdout || '').slice(0, 120));
});

withHome(home => {
  runPre(home, 'Read', { file_path: join(install(home), 'expert', 'SKILL.md') });
  const recs = skillRecords(home);
  check('플러그인 설치본 SKILL.md Read 는 스킬 사용으로 센다', recs.length === 1 && recs[0].skill === 'expert', JSON.stringify(recs));
  const raw = metricFiles(home).map(f => readFileSync(join(home, '.claude', 'ops-agent', 'metrics', f), 'utf8')).join('');
  check('전체 경로는 남기지 않는다', !raw.includes('cache/mkt') && !raw.includes(home));
});

withHome(home => {
  runPre(home, 'Read', { file_path: join(home, '.claude', 'ops-agent', 'current', 'skills', 'flow', 'SKILL.md') });
  check('ops-agent/current 경로 Read 도 센다', skillRecords(home).length === 1 && skillRecords(home)[0].skill === 'flow');
});

withHome(home => {
  runPre(home, 'Read', { file_path: join(home, 'git-project', 'claude-ops-agent', 'skills', 'expert', 'SKILL.md') });
  runPre(home, 'Read', { file_path: join(home, 'git-project', 'claude-ops-agent-wip', 'skills', 'expert', 'SKILL.md') });
  check('레포 워킹 카피 Read 는 세지 않는다', skillRecords(home).length === 0);
});

withHome(home => {
  runPre(home, 'Read', { file_path: join(install(home), 'flow', 'guides', 'pr.md') });
  check('설치본이라도 SKILL.md 가 아닌 Read 는 세지 않는다', skillRecords(home).length === 0);
});

withHome(home => {
  runPre(home, 'Bash', { command: 'ls' });
  runPre(home, 'Edit', { file_path: join(install(home), 'flow', 'SKILL.md'), old_string: 'a', new_string: 'b' });
  check('다른 도구는 세지 않는다', skillRecords(home).length === 0);
  check('Skill · Read 가 아니면 지표 · 캐시 디렉토리를 만들지 않는다(IO 없음)',
    !existsSync(join(home, '.claude', 'ops-agent', 'metrics')) && !existsSync(join(home, '.claude', 'ops-agent', '.cache', 'skill-use')));
});

withHome(home => {
  runPre(home, 'Skill', { skill: 'expert' }, 's1');
  runPre(home, 'Read', { file_path: join(install(home), 'expert', 'SKILL.md') }, 's1');
  runPre(home, 'Skill', { skill: 'ops-agent:expert' }, 's1');
  check('같은 세션 · 같은 스킬은 첫 1회만 센다 (Skill · Read · 네임스페이스 무관)', skillRecords(home).length === 1, String(skillRecords(home).length));
  runPre(home, 'Skill', { skill: 'flow' }, 's1');
  check('같은 세션의 다른 스킬은 센다', skillRecords(home).length === 2);
  runPre(home, 'Skill', { skill: 'expert' }, 's2');
  check('다른 세션의 같은 스킬은 센다', skillRecords(home).length === 3);
});

withHome(home => {
  runPre(home, 'Skill', { skill: 'flow' }, 's1', { OPS_AGENT_SKILL_USE_DISABLE: '1' });
  check('OPS_AGENT_SKILL_USE_DISABLE=1 이면 기록하지 않는다', skillRecords(home).length === 0);
});

// ─── 세션 시작 실행 ───
const fullStart = (home, files) => {
  const base = join(home, '.claude', 'ops-agent');
  mkdirSync(join(base, 'metrics'), { recursive: true });
  for (const [name, body] of Object.entries(files || {})) writeFileSync(join(base, 'metrics', name), body);
  const res = spawnSync('node', [startHook], { input: JSON.stringify({ cwd: home }), encoding: 'utf8', env: { ...process.env, HOME: home } });
  try { return JSON.parse(res.stdout).hookSpecificOutput.additionalContext; } catch { return `(주입 없음) ${(res.stdout || '') + (res.stderr || '')}`.slice(0, 300); }
};

withHome(home => {
  const base = join(home, '.claude', 'ops-agent');
  mkdirSync(base, { recursive: true });
  writeFileSync(join(base, 'trials.local.json'), JSON.stringify({ trials: [{ name: 'm', started: '2026-01-01', rules: ['규칙 A'] }] }));
  const out = fullStart(home, {});
  check('시범 적용 파일이 있어도 세션 시작에 주입하지 않는다 (#1492)', !/시범/.test(out) && !/규칙 A/.test(out), out.slice(-300));
});

// ─── 세션 시작 경로 요약 (#1154, ADR-0043 결정 5) ───
const ROUTE_LINE = /\[경로 · 최근 7일\][^\n]*/;
const daysAgo = d => new Date(Date.now() - d * 86400000).toISOString();
function routeStart(home, files) {
  const base = join(home, '.claude', 'ops-agent');
  for (const [rel, body] of Object.entries(files)) {
    mkdirSync(dirname(join(base, rel)), { recursive: true });
    writeFileSync(join(base, rel), body);
  }
  return fullStart(home, {});
}
const jl = rs => rs.map(r => JSON.stringify(r) + '\n').join('');
withHome(home => {
  const out = routeStart(home, {
    'metrics/expert-route-2026-11.jsonl': jl([
      { ts: daysAgo(1), verdict: 'via' }, { ts: daysAgo(1), verdict: 'missed' }, { ts: daysAgo(2), verdict: 'missed' },
      { ts: daysAgo(3), verdict: 'unknown' }, { ts: daysAgo(9), verdict: 'missed' }]),
    'metrics/expert-route-2026-10.jsonl': jl([{ ts: daysAgo(2), verdict: 'via' }]),
    'metrics/flow-entry.jsonl': jl([
      { ts: daysAgo(1), actions: ['commit'], flow: 'missed' }, { ts: daysAgo(1), actions: ['push'], flow: 'missed' },
      { ts: daysAgo(1), actions: ['pr'], flow: 'missed' }, { ts: daysAgo(1), actions: ['commit'], flow: 'loaded' },
      { ts: daysAgo(10), actions: ['commit'], flow: 'missed' }]),
  });
  const m = out.match(ROUTE_LINE);
  check('경로 요약: 원천들을 한 줄로 낸다',
    m && m[0] === '[경로 · 최근 7일] 공유 표면 쓰기 경유 2 · 누락 2 · 판정 불가 1 / 플로우 진입 누락 2건(커밋 · push)', m ? m[0] : out.slice(-300));
});
withHome(home => {
  const out = routeStart(home, {});
  check('경로 요약: 원천이 하나도 없으면 줄이 없다', !ROUTE_LINE.test(out), out.slice(-300));
});
withHome(home => {
  const out = routeStart(home, { 'metrics/flow-entry.jsonl': jl([{ ts: daysAgo(1), actions: ['commit'], flow: 'missed' }]) });
  const m = out.match(ROUTE_LINE);
  check('경로 요약: 원천이 없는 항목은 빼고 낸다', m && m[0] === '[경로 · 최근 7일] 플로우 진입 누락 1건(커밋 · push)', m ? m[0] : out.slice(-300));
});
withHome(home => {
  const out = routeStart(home, { 'metrics/expert-route-2026-11.jsonl': '깨진 줄\n' + jl([{ ts: daysAgo(1), verdict: 'missed' }]) });
  const m = out.match(ROUTE_LINE);
  check('경로 요약: 깨진 줄은 건너뛴다', m && m[0] === '[경로 · 최근 7일] 공유 표면 쓰기 경유 0 · 누락 1 · 판정 불가 0', m ? m[0] : out.slice(-300));
});

console.log(failed ? `\n실패 ${failed}건` : '\n전부 통과');
process.exit(failed ? 1 : 0);
