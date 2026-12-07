#!/usr/bin/env node
/**
 * body-hash.mjs — 판정본 해시 (#1402, ADR-0043 결정 2).
 *
 * 전문가가 pass 로 판정한 본문의 해시를 판정 결과에 `[tech-comm-body: sha256=<해시>]` 줄로 남기면,
 * 전문가 경유 가드(pre-tool-use.mjs)가 공유 표면에 올리는 본문의 해시와 대조한다. 두 쪽이 같은 정규화를 써야 해서 여기 한 곳에 둔다.
 *
 * 정규화: 줄바꿈 CRLF 를 LF 로, 줄마다 끝 공백(스페이스 · 탭) 제거, 앞뒤 빈 줄 제거. 뜻이 바뀌지 않는 차이만 같게 본다.
 *
 * 사용: node scripts/body-hash.mjs <파일>   정규화 해시(sha256 hex)를 한 줄로 낸다
 *       본문에 금지 표현이 있으면 표준 오류로 알린다 (#1442). 가드가 쓰기에서 막을 것을 판정 전에 보인다
 * 종료 코드: 0 성공, 2 사용법 오류 · 파일을 읽지 못함
 */
import { createHash } from 'crypto';
import { readFileSync, realpathSync } from 'fs';
import { fileURLToPath } from 'url';

export function normalizeBody(text) {
  const lines = String(text).replace(/\r\n/g, '\n').split('\n').map(l => l.replace(/[ \t]+$/, ''));
  let start = 0;
  let end = lines.length;
  while (start < end && lines[start] === '') start++;
  while (end > start && lines[end - 1] === '') end--;
  return lines.slice(start, end).join('\n');
}

export function bodyHash(text) {
  return createHash('sha256').update(normalizeBody(text), 'utf8').digest('hex');
}

// 체크 칸 상태를 지운 해시 (#1443). 목록 항목의 `[ ]` · `[x]` · `[X]` 를 `[ ]` 로 맞춘 뒤 bodyHash 다.
// 전문가 경유 가드가 통과한 본문마다 남기고, 체크 칸만 다른 본문은 판정 없이 통과시킨다
export function checkboxNeutralHash(text) {
  return bodyHash(String(text).replace(/^([ \t]*(?:[-*+]|\d+[.)])[ \t]+)\[[ xX]\]/gm, '$1[ ]'));
}

// 설치본은 링크 경로로 불릴 수 있어 실제 경로로 비교한다 (expert-route-probe.mjs 와 같다, #1193)
const isEntry = (() => {
  try { return realpathSync(process.argv[1] || '') === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; }
})();
if (isEntry) {
  const file = process.argv[2];
  if (!file || process.argv.length > 3) {
    console.error('사용: node scripts/body-hash.mjs <파일>');
    process.exit(2);
  }
  let text;
  try { text = readFileSync(file, 'utf8'); } catch (e) {
    console.error(`파일을 읽지 못했다: ${file} (${e.code || e.message})`);
    process.exit(2);
  }
  console.log(bodyHash(text));
  const { findForbidden, formatForbidden } = await import('./forbidden-words.mjs');
  const hits = findForbidden(text);
  if (hits.length) console.error(`금지 표현이 있습니다. 이 본문은 공유 표면 쓰기에서 막힙니다:\n${formatForbidden(hits)}`);
}
