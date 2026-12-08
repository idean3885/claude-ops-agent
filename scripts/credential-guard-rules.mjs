// 자격 가드 규칙 (#1448, ADR-0052). 만료 경로가 있는 권한에 정적 자격을 들이거나 토큰 값을 노출하는 에이전트 도구 입력을 찾는다.
// 하한이라 해제 변수를 두지 않는다 (ADR-0052 결정 3). 판정은 정규식 수준이라 예산을 쓰지 않는다.
// 문서: docs/action-gate.md 「자격 가드」

// GitHub 토큰 접두와 길이. 길이까지 맞아야 값으로 본다. 접두만 언급한 문서 · 정규식은 걸리지 않는다
// https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/about-authentication-to-github
const TOKEN_VALUE_RE = /(?<![A-Za-z0-9_])(gh[opusr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,})(?![A-Za-z0-9_])/g;
const TOKEN_ENV_NAMES = ['GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN'];
// 명령 머리 · export · env · declare -x 뒤의 토큰 환경 변수 대입
const TOKEN_ENV_ASSIGN_RE = new RegExp(
  `(?:^|[;&|(\\n]|\\$\\(|\\b(?:export|env|declare\\s+-x|typeset\\s+-x)\\s+(?:-\\S+\\s+)*)\\s*(?:[A-Za-z_][A-Za-z0-9_]*=\\S*\\s+)*(${TOKEN_ENV_NAMES.join('|')})\\+?=`);

// 명백한 더미 값: 무작위 부분의 서로 다른 글자가 10개 미만 (ghp_xxxx… · gho_0000… · ghp_abcabc…)
function isDummy(token) {
  const random = token.replace(/^(?:gh[opusr]_|github_pat_)/, '');
  return new Set(random).size < 10;
}

export function findTokenValues(text) {
  const hits = [];
  for (const m of String(text || '').matchAll(TOKEN_VALUE_RE)) {
    if (!isDummy(m[1])) hits.push(m[1].replace(/^(gh[opusr]_|github_pat_).*/, '$1…'));
  }
  return hits;
}

// 따옴표 안 문자열 · 주석은 명령이 아니다. 판정 전에 지운다(값 검사는 지우기 전 원문으로 한다)
function stripQuotedAndComments(cmd) {
  return cmd.replace(/'[^']*'/g, "''").replace(/"(?:[^"\\]|\\.)*"/g, '""').replace(/(^|\s)#[^\n]*/g, '$1');
}

function segments(cmd) {
  return cmd.split(/\n|;|&&|\|\||(?<!\|)\|(?!\|)|&/);
}

// 반환: 막는 사유 한 줄 또는 null
export function findCredentialViolation(toolName, toolInput) {
  const input = toolInput || {};
  const raw = toolName === 'Bash' ? String(input.command || '') : JSON.stringify(input);
  const values = findTokenValues(raw);
  if (values.length) return `도구 입력에 토큰 값이 있습니다 (${[...new Set(values)].join(' · ')}). 값은 대화 · 명령 · 파일에 두지 않습니다`;
  if (toolName !== 'Bash') return null;

  const cmd = stripQuotedAndComments(raw);
  const env = cmd.match(TOKEN_ENV_ASSIGN_RE);
  if (env) return `토큰 환경 변수 대입(${env[1]})으로 정적 자격을 들입니다. gh 는 자기 자격 저장소의 로그인을 씁니다`;

  for (const seg of segments(cmd)) {
    const s = seg.trim();
    if (/(?:^|\s)gh\s+auth\s+login\b/.test(s)) {
      if (/\s--with-token\b/.test(s)) return 'gh auth login --with-token 은 사람이 옮긴 정적 토큰을 들입니다. 본인 터미널에서 gh auth login --expiring 으로 로그인합니다';
      if (/\s--insecure-storage\b/.test(s)) return 'gh auth login --insecure-storage 는 토큰을 평문 파일에 둡니다';
      if (/\s--expiring=false\b/.test(s)) return 'gh auth login --expiring=false 는 만료 없는 토큰을 받습니다';
    }
    if (/(?:^|\s)gh\s+auth\s+logout\b/.test(s) && /\s--no-revoke\b/.test(s)) {
      return 'gh auth logout --no-revoke 는 서버 쪽 토큰을 살려 둡니다. 폐기까지 하는 gh auth logout 을 씁니다';
    }
    if (/(?:^|\s)gh\s+auth\s+status\b/.test(s) && /\s(?:--show-token|-t)\b/.test(s)) {
      return 'gh auth status --show-token 은 토큰 값을 화면에 냅니다';
    }
  }
  // 단독 gh auth token: 출력이 그대로 화면에 남는다. 파이프 · 리다이렉션 · 명령 대체로 받으면 막지 않는다
  for (const line of cmd.split(/\n|;|&&|\|\|/)) {
    const s = line.replace(/\$\([^)]*\)/g, '$()').trim();
    if (/(?:^|\s)gh\s+auth\s+token\b/.test(s) && !/\|/.test(s) && !/>/.test(s)) {
      return 'gh auth token 단독 실행은 토큰 값을 화면에 냅니다. 종류만 보려면 credential-check.sh 를 씁니다';
    }
  }
  return null;
}
