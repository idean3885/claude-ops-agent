#!/usr/bin/env node
/**
 * selftest-expert-format.mjs — 전문가 반환 형식 검사(expert-format-check.mjs) 자체 점검.
 *
 * `scripts/expert-format-check.mjs` 를 고쳤으면 이것을 돌린다. 형식 검사는 걸릴 때만 존재가 드러나
 * 판정이 무너지면 신호 없이 통과한다.
 *
 * 검사기를 CLI 로 실제 실행해 종료 코드와 출력을 본다.
 *
 * 사용: node scripts/selftest-expert-format.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { spawnSync } from 'child_process';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';

const here = dirname(fileURLToPath(import.meta.url));
const checker = join(here, 'expert-format-check.mjs');

let failed = 0;
function run(name, input, wantExit, wantCheck) {
  const r = spawnSync(process.execPath, [checker], { input, encoding: 'utf8' });
  let out = {};
  try { out = JSON.parse(r.stdout); } catch { /* 아래에서 실패 */ }
  const checks = (out.failures || []).map(f => f.check);
  const ok = r.status === wantExit && (!wantCheck || checks.includes(wantCheck));
  if (ok) { console.log(`ok   ${name}`); return; }
  failed++;
  console.log(`FAIL ${name} — exit ${r.status} (기대 ${wantExit}) · ${r.stdout.trim() || r.stderr.trim()}`);
}

// 낱말 판정 기록표. null 이면 그 행을 두지 않는다
const word = (sourceRow, { need = '예', candidate = '취약점', reason = null } = {}) => [
  '결론: 낱말 판정.',
  '',
  '| 항목 | 내용 |',
  '|------|------|',
  ...(sourceRow === null ? [] : [`| 원천의 말 | ${sourceRow} |`]),
  `| 용어가 필요한가 | ${need} |`,
  `| 후보 | ${candidate} |`,
  ...(reason === null ? [] : [`| 사유 | ${reason} |`]),
  '| 문서 예문 | 취약점마다 원인을 찾는다. |',
  '| 구두 예문 | 취약점별로 원인 찾을게요. |',
  '| 영어 원어 | vulnerability |',
  '',
].join('\n');

// #1313 낱말 판정 기록표
run('낱말 판정: 원천의 말 행이 차 있으면 통과', word('취약점 (점검 결과)'), 0);
run('낱말 판정: 원천의 말 행이 비면 실패', word(''), 1, 'word-source');
run('낱말 판정: 원천의 말 행이 대시면 실패', word('-'), 1, 'word-source');
run('낱말 판정: 원천의 말 행이 없으면 실패', word(null), 1, 'word-source');
run('낱말 판정: 없음과 찾은 자리를 적으면 통과', word('없음 · 이슈 본문 · 사용자 발화'), 0);
run('낱말 판정: 용어가 필요 없다면서 후보를 내면 실패', word('취약점 (점검 결과)', { need: '아니오 · 문장으로 전달된다', candidate: '증상' }), 1, 'word-unneeded');
run('낱말 판정: 용어가 필요 없고 후보를 비우면 통과', word('취약점 (점검 결과)', { need: '아니오', candidate: '-' }), 0);
run('낱말 판정: 원천의 말과 다른 후보에 사유가 없으면 실패', word('취약점 (점검 결과)', { candidate: '증상' }), 1, 'word-source-changed');
run('낱말 판정: 원천의 말과 다른 후보에 사유 칸이 비면 실패', word('취약점 (점검 결과)', { candidate: '증상', reason: '' }), 1, 'word-source-changed');
run('낱말 판정: 원천의 말과 다른 후보에 사유가 있으면 통과', word('취약점 (점검 결과)', { candidate: '결함', reason: '독자 팀이 점검 지적을 결함으로 관리한다' }), 0);
run('표가 없는 반환은 통과', '[tech-comm-verdict: pass]\n걸린 기준이 없다.\n', 0);
run('후보 행이 없는 다른 표는 낱말 판정으로 보지 않는다', '| 항목 | 내용 |\n|---|---|\n| 근거 | 있음 |\n', 0);
run('코드 블록 안의 표는 판정하지 않는다', '```\n| 항목 | 내용 |\n|---|---|\n| 후보 | x |\n```\n', 0);

// #1317 요구사항 × 안별 충족 표
const fit = (a, b) => [
  '결론: 안 B 를 추천한다.',
  '',
  '| 요구사항 | 안 A | 안 B | 지금 그대로 |',
  '|----------|------|------|-------------|',
  '| 연결 끊기 | 충족 | 충족 | 미충족 |',
  '| 재시작 없음 | 미충족 · 재시작 필요 | 충족 | 충족 |',
  `| 추천 | ${a} | ${b} | |`,
  '',
].join('\n');
run('충족 표: 모든 요구사항을 충족한 안만 추천하면 통과', fit('', '추천'), 0);
run('충족 표: 미충족이 있는 안을 추천하면 실패', fit('추천', ''), 1, 'recommend-unmet');
run('충족 표: 추천 행이 비면 통과', fit('', ''), 0);

if (failed) { console.log(`\n${failed}건 실패`); process.exit(1); }
console.log('\n전부 통과');
