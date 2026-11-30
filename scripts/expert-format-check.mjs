#!/usr/bin/env node
/**
 * expert-format-check.mjs — 전문가 반환의 표 형식을 결정적으로 판정한다.
 *
 * 검사 둘:
 *   - 낱말 판정 기록표(experts/tech-comm.md 「낱말 판정 기록표」): 「후보」 행이 있는 항목 · 내용 표는
 *     「원천의 말」 행이 있고 비어 있지 않아야 한다 (#1313). 영어 원천 탐색부터 시작하면 원천의 말을 보는
 *     단계가 건너뛰어진다.
 *   - 요구사항 × 안별 충족 표(skills/expert/SKILL.md 「요구사항 × 안별 충족 표」): 첫 머리 칸이 「요구사항」인 표에서
 *     「미충족」 칸이 하나라도 있는 안은 「추천」 행에 올리지 않는다 (#1317).
 *
 * 표가 없으면 통과다. 형식이 걸린 표만 판정한다.
 *
 * 사용:
 *   import { checkExpertFormat } from './expert-format-check.mjs';
 *   node scripts/expert-format-check.mjs < 반환.md   # JSON 한 줄, 실패면 종료 1
 */
import { readFileSync, realpathSync } from 'fs';
import { fileURLToPath } from 'url';

const TABLE_ROW = /^\s*\|(.*)\|\s*$/;
const SEPARATOR = /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$/;
// 빈 칸으로 보는 값: 공백 · 대시 · 자리표시
const EMPTY_CELL = /^(?:|-|—|\.{3}|…|TBD|\{[^}]*\})$/;

function splitCells(line) {
  const m = line.match(TABLE_ROW);
  return m[1].split('|').map(c => c.trim());
}

function stripCodeBlocks(text) {
  return String(text || '').replace(/```[\s\S]*?```/g, m => m.replace(/[^\n]/g, ''));
}

/** 표마다 { start(1부터), header: string[], rows: string[][] } */
export function parseTables(text) {
  const lines = stripCodeBlocks(text).split('\n');
  const tables = [];
  let i = 0;
  while (i < lines.length) {
    if (TABLE_ROW.test(lines[i]) && i + 1 < lines.length && SEPARATOR.test(lines[i + 1])) {
      const table = { start: i + 1, header: splitCells(lines[i]), rows: [] };
      i += 2;
      while (i < lines.length && TABLE_ROW.test(lines[i])) { table.rows.push(splitCells(lines[i])); i++; }
      tables.push(table);
      continue;
    }
    i++;
  }
  return tables;
}

const rowKey = row => (row[0] || '').replace(/\*\*/g, '').trim();
const cellText = cell => (cell || '').replace(/\*\*/g, '').trim();
const isEmpty = cell => EMPTY_CELL.test(cellText(cell));

// 낱말 판정 기록표의 고른 말: 「용어가 필요한가」가 아니오인데 후보를 내거나(tone T5 0단계),
// 원천의 말이 있는데 그와 다른 후보를 내면서 「사유」 행이 비면 실패다 (#1313)
function checkWordChoice(table, keys, failures) {
  const valueOf = key => { const r = table.rows[keys.indexOf(key)]; return r ? cellText(r[1]) : ''; };
  const source = valueOf('원천의 말');
  const candidate = valueOf('후보');
  if (isEmpty(source) || isEmpty(candidate)) return;
  if (valueOf('용어가 필요한가').startsWith('아니오')) {
    failures.push({ check: 'word-unneeded', message: `${table.start}행 낱말 판정 기록표: 「용어가 필요한가」가 아니오인데 후보 「${candidate}」 를 냈다. 문장으로 전달하고 후보를 비운다` });
  }
  if (!source.startsWith('없음') && !source.includes(candidate) && isEmpty(valueOf('사유'))) {
    failures.push({ check: 'word-source-changed', message: `${table.start}행 낱말 판정 기록표: 원천의 말 「${source}」 대신 「${candidate}」 를 골랐는데 「사유」 행이 비었다` });
  }
}

function checkWordVerdict(table, failures) {
  const keys = table.rows.map(rowKey);
  if (!keys.includes('후보')) return;
  checkWordChoice(table, keys, failures);
  const idx = keys.indexOf('원천의 말');
  if (idx < 0) {
    failures.push({ check: 'word-source', message: `${table.start}행 낱말 판정 기록표: 「원천의 말」 행이 없다. 첫 행에 작업 원천의 말을 적는다 (없으면 「없음 · 찾은 자리」)` });
    return;
  }
  if (isEmpty(table.rows[idx][1])) {
    failures.push({ check: 'word-source', message: `${table.start}행 낱말 판정 기록표: 「원천의 말」 행이 비었다. 작업 원천의 말을 적는다 (없으면 「없음 · 찾은 자리」)` });
  }
}

function checkRequirementFit(table, failures) {
  if (!(table.header[0] || '').replace(/\*\*/g, '').trim().startsWith('요구사항')) return;
  const recommend = table.rows.find(r => rowKey(r) === '추천');
  if (!recommend) return;
  const requirements = table.rows.filter(r => rowKey(r) !== '추천');
  for (let col = 1; col < table.header.length; col++) {
    if (isEmpty(recommend[col])) continue;
    const unmet = requirements.filter(r => (r[col] || '').replace(/\*\*/g, '').trim().startsWith('미충족'));
    if (unmet.length) {
      failures.push({ check: 'recommend-unmet', message: `${table.start}행 요구사항 × 안별 충족 표: 「${table.header[col]}」 이 ${unmet.map(rowKey).join(' · ')} 를 충족하지 못하는데 추천 칸에 올랐다` });
    }
  }
}

/**
 * @param {string} text 전문가 반환 본문
 * @returns {{ok: boolean, failures: Array<{check: string, message: string}>}}
 */
export function checkExpertFormat(text) {
  const failures = [];
  for (const table of parseTables(text)) {
    checkWordVerdict(table, failures);
    checkRequirementFit(table, failures);
  }
  return { ok: failures.length === 0, failures };
}

// 설치본은 링크 경로(~/.claude/ops-agent/current)로 불려 argv 와 import.meta.url 이 다르다. 실제 경로로 비교한다
const isEntry = (() => {
  try { return realpathSync(process.argv[1] || '') === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; }
})();
if (isEntry) {
  const result = checkExpertFormat(readFileSync(0, 'utf8'));
  process.stdout.write(JSON.stringify(result) + '\n');
  process.exit(result.ok ? 0 : 1);
}
