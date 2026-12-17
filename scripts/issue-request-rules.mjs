/**
 * issue-request-rules.mjs — 사용자가 이슈 생성을 직접 요청했는지 판정한다. pre-tool-use.mjs 가 쓴다.
 *
 * 직접 요청이면 생성을 통과시키고, 아니면 차단한다. 승인 화면으로 보내지 않는다. 다른 일을 하던 중에 뜬 화면은
 * 무엇을 만드는지 보지 않고 눌리기 쉽고, 만든 이슈의 정리는 사람 몫이다 (2026-12-17 세션 마무리 중 요청 없는 이슈 생성).
 * 요청을 놓치면 사람이 한 번 더 말하면 되므로 애매하면 요청이 아니다.
 *
 * 판정 근거는 대화 기록의 사람 입력 가운데 가장 가까운 생성 지시다. 지시 뒤에 만든 건수를 빼고, 지시보다 뒤에 만들지 말라는
 * 말이 있으면 0 이다. 하네스가 사람 입력에 붙이는 표시(origin.kind)로 가르므로 도구 결과 · 자동 알림 · 다른 에이전트의 글은
 * 요청이 되지 않는다.
 */

// 어시스턴트가 이슈를 만드는 명령. 조각 머리에서만 본다 (pre-tool-use.mjs detectRepoActions 와 같은 어댑터)
const CREATE_RE = /(?:^|[;&|\n]\s*)(?:(?:ba)?sh\s+)?(?:\S*\/)?(?:gh-issue\.sh\s+create|issue-create\.sh)\b/;

// 만들라는 지시. 어미까지 본다. 「만들어진」 · 「생성해 둔」 · 「등록됐다」 는 지시가 아니다
const ORDER_RE = new RegExp('이슈[^.!?\\n]{0,20}?(?:'
  + '(?:만들어|생성해|등록해|올려)(?:서|\\s*(?:줘|줄래|주세요|주십시오|주시죠|요|라|놔|놓으세요|두세요|둬))?(?=$|[\\s.,!~])'
  + '|(?:만들|생성하|등록하|올리)고(?=$|[\\s,])'
  + '|만드(?:세요|십시오|시죠)|(?:생성|등록)하(?:세요|십시오|시죠|자)|올리(?:세요|십시오|시죠|자)|만들자'
  + '|만듭니다|(?:생성|등록)합니다|올립니다'
  + ')|이슈\\s?업\\s*(?:하고|합니다|하세요|하자|해(?:서|\\s*(?:줘|주세요|주십시오))?)(?=$|[\\s.,!~])');
// 명사로 끝나는 지시: 「이슈 생성」 · 「이슈 2건 생성.」 · 「이슈업」. 문장이 거기서 끝날 때만 지시다. 「이슈 생성 규칙」 · 「이슈 생성 여부」 는 아니다
const NOUN_ORDER_RE = /이슈(?:(?:를|로)?\s*(?:(?:\d{1,2}\s*(?:건|개)|하나)(?:를|을|로)?\s*)?(?:더|새로|추가로|모두)?\s*(?:생성|등록)|\s?업)\s*[.!~]*\s*$/;
// 「해 둔」 · 「해 놓은」 처럼 이미 한 일을 꾸미는 말
const DONE_RE = /(?:만들어|생성해|등록해|올려)\s*(?:둔|둘|놓은|놓을|준|줬|뒀|놨|본|진|졌)/;
// 같은 문장에 있으면 지시로 보지 않는다: 부정 · 질문 · 조건 · 인용
const NOT_ORDER_RE = /\?|않|말고|말아|마세요|마십시오|지\s*마|없이|금지|안\s*됩|까요|습니까|나요|는지|을지|라고|라는|다고|다는|라면|으면|하면|주면|경우|케이스|때|싶|있습니다|있어요/;

// 만들지 말라는 말. 앞선 지시를 거둔다
const FORBID_RE = /이슈[^.!?\n]{0,40}?(?:만들|만드|생성|등록|올리|업)[^.!?\n]{0,12}?(?:지\s*(?:마|말|않)|선\s*안|면\s*안|금지)|이슈[^.!?\n]{0,40}만들어선\s*안/;

// 만들 이슈의 수. 「이슈 3건 만들어」 처럼 이슈와 지시 사이에 있을 때만 읽는다. 「PR 12건 리뷰 끝났으니 이슈 만들어」 의 12 는 이슈 수가 아니다
const COUNT_RE = /이슈(?:를|로)?\s*(\d{1,2})\s*(?:건|개)(?:를|을|로|만)?\s*(?:더|새로|추가로|모두)?\s*(?:만들|만드|만듭|생성|등록|올리|올려|올립)/;

// 사용자가 직접 쓴 말만 남긴다. 붙여넣은 글 · 코드 · 인용은 요청이 아니다
function ownWords(text) {
  return String(text || '')
    .replace(/<pasted_content[\s\S]*?(?:<\/pasted_content[^>]*>|$)/g, ' ')
    .replace(/<system-reminder>[\s\S]*?(?:<\/system-reminder>|$)/g, ' ')
    .replace(/```[\s\S]*?(?:```|$)/g, ' ')
    .replace(/`[^`\n]*`/g, ' ')
    .replace(/「[^」]*」|“[^”]*”|"[^"\n]*"|'[^'\n]*'/g, ' ')
    .replace(/^\s*>.*$/gm, ' ');
}

/** 요청한 건수를 돌려준다. 요청이 아니면 0. 건수를 말하지 않았으면 1 */
export function requestedIssueCount(text) {
  for (const sentence of ownWords(text).split(/(?<=[.!?])\s+|\n+/)) {
    if (!(ORDER_RE.test(sentence) || NOUN_ORDER_RE.test(sentence)) || DONE_RE.test(sentence) || NOT_ORDER_RE.test(sentence)) continue;
    const n = sentence.match(COUNT_RE);
    return n ? Math.max(1, Number(n[1])) : 1;
  }
  return 0;
}

/** 이슈를 만들지 말라는 말인가 */
export function forbidsIssueCreate(text) {
  return FORBID_RE.test(ownWords(text));
}

// 이슈를 만들지 않은 것이 확실한 오류. 어댑터의 종료 1 은 만들기 전 검사 실패이고, 훅이 막은 호출은 실행되지 않았다.
// 종료 2 · 3 · 시간 초과는 이슈를 만든 뒤일 수 있어(「생성됨, 시작 실패」) 만든 것으로 센다
const NOT_MADE_RE = /^\s*(?:<error>\s*)?Exit code 1\b|hook error/;

const isToolResult = content => Array.isArray(content) && content.every(b => b && b.type === 'tool_result');
const textOf = content => typeof content === 'string' ? content
  : (Array.isArray(content) ? content : []).filter(b => b && b.type === 'text').map(b => b.text || '').join('\n');

/**
 * 가장 가까운 생성 지시에서 아직 쓰지 않은 건수. rows 는 대화 기록의 줄(오래된 것부터), toolUseId 는 지금 판정하는 호출.
 * 조사 · 로그인처럼 지시와 생성 사이에 다른 입력이 끼는 흐름이 있어 마지막 입력만 보지 않는다. 사람이 친 글이 아닌 줄은 건너뛴다.
 */
export function remainingIssueRequests(rows, toolUseId) {
  const calls = new Map();
  const failed = new Set();
  for (let i = rows.length - 1; i >= 0; i--) {
    const row = rows[i];
    const content = row && row.message && row.message.content;
    if (!row || row.isSidechain) continue;
    if (row.type === 'assistant' && Array.isArray(content)) {
      for (const b of content) {
        if (b && b.type === 'tool_use' && b.id !== toolUseId && b.input && CREATE_RE.test(String(b.input.command || ''))) calls.set(b.id, true);
      }
    } else if (row.type === 'user' && !row.isMeta) {
      if (isToolResult(content)) {
        for (const b of content) if (b.is_error && NOT_MADE_RE.test(textOf(b.content))) failed.add(b.tool_use_id);
        continue;
      }
      if (!row.origin || row.origin.kind !== 'human') continue;
      const said = textOf(content);
      const asked = requestedIssueCount(said);
      if (!asked) {
        if (forbidsIssueCreate(said)) return 0;
        continue;
      }
      // 검사에 걸려 만들어지지 않은 호출은 세지 않는다
      const made = [...calls.keys()].filter(id => !failed.has(id)).length;
      return Math.max(0, asked - made);
    }
  }
  return 0;
}
