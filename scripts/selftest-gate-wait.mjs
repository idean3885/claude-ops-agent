#!/usr/bin/env node
/**
 * selftest-gate-wait.mjs — 게이트 개방 요청 뒤 대기 자체 점검 (#1375).
 *
 * `pre-tool-use.mjs` 를 고쳤으면 이것을 돌린다. 이 차단은 개방 명령을 본문에 적은 턴에만 발동해,
 * 무너지면 개방 요청이 다시 도구 호출 사이에 묻혀도 신호가 없다.
 *
 * 임시 HOME 에서 훅을 실제로 실행한다. 사용자의 설정 · 캐시를 건드리지 않는다.
 *
 * 사용: node scripts/selftest-gate-wait.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { spawnSync } from 'child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';

const here = dirname(fileURLToPath(import.meta.url));
const hook = join(here, 'pre-tool-use.mjs');
// 명령 문자열은 이어 붙여 만든다. 이 파일을 다루는 명령이 개방 실행으로 읽히지 않게 한다.
const OPEN_CMD = ['action-gate-allow', '.sh', ' on', ' repo-merge 240'].join('');

const human = text => JSON.stringify({ type: 'user', message: { role: 'user', content: text } });
const humanBlocks = text => JSON.stringify({ type: 'user', message: { role: 'user', content: [{ type: 'text', text }] } });
const meta = text => JSON.stringify({ type: 'user', isMeta: true, message: { role: 'user', content: text } });
const say = text => JSON.stringify({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text }] } });
const call = () => JSON.stringify({ type: 'assistant', message: { role: 'assistant', content: [{ type: 'tool_use', id: 't1', name: 'Bash', input: { command: 'ls' } }] } });
const result = () => JSON.stringify({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 't1', content: 'ok' }] } });

const home = mkdtempSync(join(tmpdir(), 'gate-wait-'));
let fail = 0;

function run(name, rows, expectBlock, extra = {}) {
  const transcript = join(home, `${name}.jsonl`);
  writeFileSync(transcript, rows.join('\n') + '\n');
  const input = JSON.stringify({ tool_name: 'Read', tool_input: { file_path: '/tmp/x' }, transcript_path: transcript, session_id: 's1', cwd: home, ...extra });
  const r = spawnSync('node', [hook], { input, env: { ...process.env, HOME: home }, encoding: 'utf8', timeout: 20000 });
  const blocked = (r.stdout || '').includes('게이트 요청 대기');
  const ok = blocked === expectBlock;
  if (!ok) fail++;
  console.log(`${ok ? '통과' : '실패'} ${name}: 기대 ${expectBlock ? '차단' : '통과'}, 실제 ${blocked ? '차단' : '통과'}`);
}

run('개방 명령을 본문에 적은 뒤 도구 호출', [human('머지까지 해 주세요'), say(`권한을 여세요.\n! ${OPEN_CMD}`), call(), result()], true);
run('도구 결과만 이어진 뒤에도 대기', [human('진행'), call(), result(), say(`! ${OPEN_CMD}`), call(), result(), call(), result()], true);
run('메타 줄은 사람 입력이 아니다', [human('진행'), say(`! ${OPEN_CMD}`), meta('시스템 알림')], true);
run('사람이 ! 로 연 뒤에는 통과', [human('진행'), say(`! ${OPEN_CMD}`), human(`<bash-input> ${OPEN_CMD}</bash-input>`)], false);
run('블록으로 온 사람 입력 뒤에는 통과', [human('진행'), say(`! ${OPEN_CMD}`), humanBlocks('열었습니다')], false);
run('개방 명령이 없으면 통과', [human('진행'), say('작업하겠습니다.'), call(), result()], false);
run('지난 턴의 개방 명령은 세지 않는다', [say(`! ${OPEN_CMD}`), human('열었습니다. 진행'), say('이어 갑니다.'), call(), result()], false);
run('서브에이전트 호출은 판정하지 않는다', [human('진행'), say(`! ${OPEN_CMD}`)], false, { agent_id: 'a1' });

rmSync(home, { recursive: true, force: true });
console.log(fail ? `실패 ${fail}건` : '전부 통과');
process.exit(fail ? 1 : 0);
