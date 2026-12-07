/**
 * forbidden-words.mjs — 공유 표면 본문의 금지 표현 사전 대조 (#1442).
 *
 * 사전은 config/style-rules/forbidden-words.json 하나다(ADR-0026). 대화 응답은 종료 훅(hooks/forbidden-words-stop.sh)이,
 * 공유 표면 본문은 전문가 경유 가드(pre-tool-use.mjs)와 판정본 해시 도구(body-hash.mjs)가 이 모듈로 대조한다.
 * 어미 묶음(%E%)은 종료 훅과 같은 방식으로 펼친다.
 *
 * 코드 블록과 인라인 코드는 대조하지 않는다. 규칙 자체를 설명하는 글이 금지 표현을 인용할 자리다.
 */
import { readFileSync } from 'fs';
import { dirname, join } from 'path';
import { fileURLToPath } from 'url';

const DEFAULT_RULES = join(dirname(fileURLToPath(import.meta.url)), '..', 'config', 'style-rules', 'forbidden-words.json');
const DEFAULT_ENDINGS = '(?:다|는|고|서|면|지|기|은|을|었|았)';

const cache = new Map();
function loadRules(path) {
  if (cache.has(path)) return cache.get(path);
  let rules = [];
  try {
    const conf = JSON.parse(readFileSync(path, 'utf8'));
    const endings = conf._endingClass || DEFAULT_ENDINGS;
    rules = (conf.rules || []).flatMap(r => {
      try { return [{ re: new RegExp(r.pattern.replace(/%E%/g, endings), 'g'), pattern: r.pattern, replacement: r.replacement }]; } catch { return []; }
    });
  } catch { /* 사전이 없으면 대조하지 않는다 */ }
  cache.set(path, rules);
  return rules;
}

// 코드는 같은 길이의 빈칸으로 바꾼다(줄 수가 그대로다)
export function stripCode(text) {
  const blank = s => s.replace(/[^\n]/g, ' ');
  return String(text)
    .replace(/^(\s*)(```|~~~)[^\n]*\n[\s\S]*?^\1\2[^\n]*$/gm, blank)
    .replace(/`[^`\n]+`/g, blank);
}

// 걸린 규칙마다 { pattern, replacement, matches(중복 제거) }
export function findForbidden(text, rulesPath = DEFAULT_RULES) {
  const plain = stripCode(text);
  const hits = [];
  for (const r of loadRules(rulesPath)) {
    const matches = [...new Set([...plain.matchAll(r.re)].map(m => m[0]))];
    if (matches.length) hits.push({ pattern: r.pattern, replacement: r.replacement, matches });
  }
  return hits;
}

export function formatForbidden(hits) {
  return hits.map(h => `  - ${h.matches.map(m => `「${m}」`).join(' · ')} → ${h.replacement}`).join('\n');
}
