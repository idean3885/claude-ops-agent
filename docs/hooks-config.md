# hook·설정 레퍼런스

[설치하고 쓰는 법](usage.md#설치하면-걸리는-것) 에서 요약한 표현 규칙 hook 의 설정 상세와 플러그인 자체 관리 동작입니다. 실행 전에 차단하는 규칙은 [action-gate.md](action-gate.md), 설계 배경은 [design-philosophy.md](design-philosophy.md) 를 참조하세요.

## 표현 가드 룰

금지 표현(과장형 형용사·보고서체·근거 없는 단언·번역투 등)을 응답 출력 직전에 막거나 자동으로 고쳐 쓰지 않습니다.

룰 목록은 컨텍스트에 주입하지 않습니다. 근거는 [설계 배경 「결정 3」](design-philosophy.md#결정-3-표현-가드-차단-대신-자가-대조)입니다. 글은 교정 스킬이 `config/style-rules/metrics/tells_count.py` 로 대조하고, 대화 응답은 위반이 검출된 턴에만 UserPromptSubmit 이 교정을 요청합니다.

| hook | 시점 | 싣는 것 |
|------|------|---------|
| Stop (`hooks/forbidden-words-stop.sh`) | 응답 종료 시 | 직전 응답 스캔 → 위반을 `.forbidden-violations-pending` 에 기록 |
| PostToolUse · Stop (`hooks/response-language.py`) | 도구 호출마다 · 응답 종료 시 | 한국어 대화에서 한글 비율 0.3 미만이고 영어 문장이 있는 문단(빈 줄 단위, 코드 · 인라인 코드 · URL · 경로 · 링크 · 표 · 상자 그림 · `>` 인용 · JSON 제외)을 잰다. 글자 20자 미만 문단은 세지 않는다. PostToolUse 는 그 호출 앞의 글을 재서, 한 문단뿐인 진행 문장 · 스킬 호출 문구는 막지 않고 턴에서 처음 한 번 「다음 글부터 한국어로」를 모델에 알린다. 여러 문단이면 다음 글에서 한국어로 다시 내게 한다. 병렬 호출은 첫 호출에서만 잰다. Stop 은 마지막 도구 호출 뒤 글을 재고 막지 않으며, 사용자에게 작업을 마친 뒤 새 세션으로 이어 가라는 안내 한 줄만 낸다. 대화 언어는 한글 비율 0.2 이상인 마지막 사람 입력(로마자 10자 미만 입력은 건너뜀)으로, 사람이 친 입력(CLI 는 origin.kind=human)으로 잰다 (#792, #1080) |
| UserPromptSubmit (`hooks/forbidden-words-prompt.sh`) | 매 턴 | 「검출」 칸이 달린 재발 용어를 대상 낱말 → 표준 용어 한 줄씩 싣는다(상한 10줄, #1249). 위반이 있는 턴은 pending 내역으로 교정 요청 후 파일 삭제 |

이 문서와 [action-gate.md](action-gate.md) 의 비활성 변수(`…_DISABLE=1`)는 사람이 세션 환경에서 켭니다. 어시스턴트가 명령 앞 · `env` · `export` 로 대입하면 PreToolUse 가 막습니다 (action-gate.md 「가드 해제 대입 차단」, #1142).

세션 컨텍스트(provider·git identity·스킬 트리거)는 SessionStart 에서 1회 전달됩니다. `~/.claude/settings.json` 의 `autoMemoryEnabled` 가 `false` 가 아니면 자동 메모리가 켜져 있다는 알림 한 줄이 더해집니다 (#1050). PreToolUse 는 가드 판정만 담당하며 컨텍스트를 싣지 않습니다.

룰은 `config/style-rules/base/ai-tells.md` 의 카테고리 ID(`taxonomyId`)와 1:1 매핑되어, 패턴이 왜 존재하는지 역추적됩니다.

| 위치 | 역할 |
|------|------|
| `config/style-rules/forbidden-words.json` | 룰 전체 (표현 가드 패턴). 기계에 두는 개인 룰 파일은 읽지 않는다 (ADR-0026). |
| `config/style-rules/base/terms.md` 의 「검출」 칸 | 표준 용어 항목에 단 대상 낱말 · 정규식. 입력 훅이 대상 낱말을 매 턴 실어 쓰기 전에 막고(#1249), 같은 Stop hook 이 직전 응답에서 정규식을 찾아 재발을 통지한다. 칸 해석은 `scripts/terms.py` 가 맡는다 (#1245) |

룰 추가는 JSON 에 객체 하나만 더하면 즉시 반영됩니다(Python 정규식).

## lint 자동 점검

문서 편집(Edit/Write) 직후 lint 관점(AI 티·가독성·톤·구두점) 자가 점검을 유도하는 PostToolUse hook 입니다. 발동 조건은 둘 중 하나입니다.

| 조건 | 동작 |
|------|------|
| 프로젝트 루트(또는 상위)에 마커 파일 `.ops-agent/lint.json` | 마커의 `include`/`exclude`/`note` 를 적용해 작동. 예전 이름 `.ops-agent/content-verify.json` 도 읽는다 |
| 편집 대상이 `_posts/` 아래 마크다운 | 마커 없이도 작동 (발행물 갈래) |

마커는 모든 프로젝트의 `.md` 편집마다 리마인더가 뜨는 노이즈를 막는 장치입니다. `_posts/` 는 경로가 곧 발행 대상이라는 신호라 노이즈 위험이 다르고, 이 갈래에까지 opt-in 을 요구하면 발행 규칙 backstop 이 가장 필요한 레포일수록 마커가 없어 조용히 꺼집니다. 마커가 있으면서 `exclude` 로 `_posts` 를 제외한 경우는 그 설정을 존중해 발동하지 않습니다.

```json
{
  "include": ["**/*.md", "resume/*.html"],
  "exclude": ["node_modules/**", "CHANGELOG.md"],
  "note": "프로젝트별 추가 안내 (선택, 리마인더에 함께 출력)"
}
```

- `include` 생략 시 기본값은 `["**/*.md"]` 입니다.
- 도메인 특화 검증(예: 이력서 ATS·PDF 동기)은 소비 레포의 프로젝트 스코프 hook 으로 별도 구성합니다.
- 시점 고정 기록(ADR·spec 스냅샷)은 `exclude` 에 넣습니다. 지난 문장을 지금 기준으로 고치면 기록이 아니게 됩니다.

hook 이 내보내는 검출은 두 종류입니다.

| 검출 갈래 | 무엇을 보나 | 구현 |
|-----------|-------------|------|
| 표현 검출 | em dash, AI 슬롭 어휘 | hook 내부 정규식 |
| 구조 검출 | 문단 길이·산문 연속·시각 요소 주기·목록 항목 수·테이블 열 수·헤딩 레벨·코드 언어·서술 문장 종결 부호(PN7)·물결표 취소선(PN8)·불릿 안 머리말(L9) | `config/style-rules/metrics/readability_count.py` |

정규식은 어휘만 봅니다. 산문이 몇 문단 쌓였는지는 세어야 알 수 있어 카운터를 따로 둡니다. 검출 결과가 수치로 실려 오므로 리마인더가 "점검하라" 가 아니라 "여기가 몇이다" 가 됩니다.

카운터가 커버하는 항목과 일부러 빼놓은 항목은 `config/style-rules/base/readability.md` 의 검증 표에 있습니다.

## 컴팩트 재료 보존

컴팩트 요약은 결론과 파일 경로를 남기고 **그 결론을 만든 명령을 버린다.** 결론이 근거보다 오래 살면 「이미 확인함」으로 읽혀 재확인이 일어나지 않는다. 측정과 결정은 [ADR-0013](adr/0013-compact-preserves-conclusion-not-evidence.md).

| hook | 시점 | 하는 일 |
|------|------|--------|
| PreCompact (`hooks/precompact-state.py`) | 컴팩트 직전 | 그 구간의 사용자 발화·실행한 명령·고친 파일을 `~/.claude/state/compact/<세션ID>.md` 에 덧붙인다 |
| SessionStart · matcher `compact` (`hooks/postcompact-pointer.py`) | 컴팩트 직후 | 그 파일 **경로**를 컨텍스트에 주입한다 |

기록 기준은 하나다. **다시 만들 수 있는 것은 남기지 않는다.** 도구 출력은 명령이 있으면 다시 만들어지므로 버리고, 사용자 발화는 다시 만들 수 없으므로 원문으로 남긴다.

본문이 아니라 경로를 주입한다. 본문을 넣으면 다음 컴팩트에서 다시 요약되어 같은 손실이 반복된다.

| 항목 | 값 |
|------|-----|
| 산출물 | `~/.claude/state/compact/<세션ID>.md` (구간별 덧붙임) |
| 커서 | 같은 디렉토리의 `<세션ID>.cursor` — 이미 기록한 줄 번호 |
| 명령 상한 | 구간당 최근 120건. 단독 `cd`·`ls`·`echo` 류는 제외하되 체인이 있으면 남긴다 |
| 네트워크 | 없음. 트랜스크립트를 읽고 로컬 파일만 쓴다 |

## 빌드 스크립트 가드

번들을 쓰는 레포(`<root>/gradle/` 아래 `.gradle` 파일이 있음)에서 모듈 `build.gradle` 에 라이브러리 좌표(`group:artifact`)가 더해지는 `Write` · `Edit` · `MultiEdit` 를 편집 직전에 알린다. 편집은 되돌릴 수 있어 막지 않는다. 모듈 간 의존(`project(':x')`)과 번들 적용(`apply from`)은 통과한다. 루트 `build.gradle` 과 `gradle/` 아래 번들은 대상이 아니다.

근거와 해결은 [flow 구현 가이드](../skills/flow/guides/implement.md) 「모듈 빌드 스크립트에 라이브러리를 더하지 않는다」에 있다.

| 항목 | 값 |
|------|-----|
| 판정 | `scripts/build-guard-rules.mjs` (순수 함수) |
| 자체 점검 | `node scripts/selftest-build-guard.mjs` |
| 비활성 | `OPS_AGENT_BUILD_GUARD_DISABLE=1` |

## 도구 경계에서 로드한다

자산이 있는데 판단 시점에 읽히지 않는 실패는 자산 내용이 아니라 **읽히는 시점**의 문제다.

발동 순간에 도구 호출 경계가 있으면 그 자리에 **조치 한 줄만** 주입한다.

| 하지 않는 것 | 왜 |
|--------------|-----|
| 차단 | 주입까지다. 같은 실패를 차단 규칙 추가로 처리하지 않는다 |
| 자산 전문 주입 | 조치 한 줄이고 본문은 경로로 연다 |
| 자리 늘리기 | 「읽히지 않았다」로 두 번 이상 확인된 자산에만 자리를 준다. 자리가 늘면 오탐이 늘고 사람이 통지를 끈다 |

자리는 그 실패를 판정하는 가드 안에 둔다 (#598). 예: 빌드 스크립트 가드가 편집 직전에 구현 가이드 절을 가리킨다. DB 클라이언트 경계가 클라이언트 실행 직전에 소비 환경의 접속 자산을 가리킨다 (#1197).

**도구 경계가 없는 실패는 이 방법으로 잡히지 않는다.** 응답 본문의 배치 문제가 그렇다.

## DB 클라이언트 경계

DB 클라이언트(`mysql` · `mariadb` · `mysqldump` · `mysqlsh`)를 실행하는 `Bash`, 그 실행을 담은 셸 스크립트(`.sh` · `.bash` · `.zsh` 또는 shebang)를 쓰는 `Write` · `Edit` · `MultiEdit` 직전에, 소비 환경의 접속 자산 경로를 조치 한 줄로 주입한다. 막지 않고 뒤 가드의 판정도 바꾸지 않는다. 인자 자리의 낱말(`grep mysql`) · 드라이버 이름(`mysql2`) · 문서 산문은 대상이 아니다.

알려진 한계: shebang 판정은 본문 전체를 쓰는 `Write` 에서만 한다. 확장자 없는 shebang 스크립트를 `Edit` · `MultiEdit` 로 고치면 알리지 않는다. 클라이언트 경로 대입 꼴은 따옴표 안에 있어도 알린다. 주입만 하는 알림이라 누락 · 과잉의 비용이 작아 판정을 넓히지 않았다.

자리가 비어 있으면 가리킬 곳이 없으니 알리지 않는다. 근거는 위 「도구 경계에서 로드한다」다 (#1197).

| 항목 | 값 |
|------|-----|
| 판정 | `scripts/db-client-boundary.mjs` (순수 함수) |
| 자리 | `~/.claude/ops-agent/dbgate/client.md` (`OPS_AGENT_DB_CLIENT_NOTES` 로 바꾼다). 연결은 소비 환경이 한다 ([dbgate](../skills/dbgate/SKILL.md) 「소비 환경이 채우는 것」). |
| 자체 점검 | `node scripts/selftest-db-client-boundary.mjs` |
| 비활성 | `OPS_AGENT_DB_CLIENT_NOTICE_DISABLE=1` |

## 최종 점검 통과 기록

`pre-tool-use.mjs` 가 `gh pr merge` 를 잡으면 `scripts/final-check.sh` 가 남긴 통과 기록을 로컬에서 확인해, 없거나 head 가 어긋나면 막습니다. 점검 항목과 통과 기록 형식은 [action-gate.md](action-gate.md) 「최종 점검 통과 기록」에 있고, 비활성은 `OPS_AGENT_FINAL_CHECK_DISABLE=1` 입니다.

## 플로우 진입 지표

`pre-tool-use.mjs` 가 커밋 · push · PR 생성 · 이슈 시작 명령을 잡으면, 그 세션 대화 기록에서 플로우 가이드를 읽은 흔적을 찾아 `~/.claude/ops-agent/metrics/flow-entry.jsonl` 에 한 줄 남깁니다. `flow`(loaded · missed · unknown)를 집계합니다 (#769).

가이드를 읽지 않은(missed) 세션의 PR 생성은 막습니다. PR 은 공유 표면에 알림이 나가 되돌릴 수 없습니다 (#773). 이슈 시작도 막습니다. 시작 어댑터만 부르면 착수 읽기 · 착수 검증이 빠지고, 검증을 건너뛴 처방(실측 없는 원인 단정)이 이슈 · PR 로 퍼집니다 (#1348). 커밋 · push 는 되돌릴 수 있어 기록만 하고, 판정하지 못한 경우(unknown)는 막지 않습니다. 가이드를 읽으면 다음 컨텍스트 압축 전까지 통과합니다. 압축은 읽은 가이드를 요약으로 대체하므로, 압축 뒤에는 다시 읽어야 통과합니다 (#891).

| 항목 | 값 |
|------|-----|
| 흔적 | 가이드 파일(`skills/flow/SKILL.md` · `skills/flow/guides/`)을 대상으로 한 Read 호출과 flow 스킬 호출. 둘 다 하네스가 내용을 컨텍스트에 넣는다. 셸 명령(출력 · 검색 · 편집 스크립트) · 편집 도구 · 위임 문구 · 트리거 표 · 도구 결과에 든 경로 문자열은 흔적이 아니다 (#1116). |
| 이슈 시작 | 내장 어댑터의 `gh-issue.sh start` 와 `gh-issue.sh create … --start`. 소비 환경의 시작 어댑터는 `~/.claude/ops-agent/flow-entry.local.json` 의 `startCommands`(스크립트 파일 이름 배열, 예: `{"startCommands": ["tracker-start.sh"]}`)로 선언한다. 파일이 없거나 형식이 틀리면 내장 어댑터만 본다. |
| 서브에이전트 | 그 에이전트 자신의 대화 기록(`<세션>/subagents/` 아래 `agent-<id>.jsonl`)으로 판정한다. 상위 세션이 읽은 가이드는 서브에이전트 컨텍스트에 없어 인정하지 않는다. 기록을 찾지 못하면 상위 기록으로 본다 (#1114). |
| 비용 | 세션마다 읽은 위치를 `.cache/flow-entry/` 에 두고 이어 읽는다. 예산이 모자라면 unknown 으로 남긴다. |
| 보는 자리 | 세션 시작 「경로 요약」 줄에 최근 7일 커밋 · push 누락 수가 나온다 (#1154). |
| 자체 점검 | `node scripts/selftest-flow-entry.mjs` |
| 비활성 | `OPS_AGENT_FLOW_ENTRY_DISABLE=1` (기록과 차단 모두) |

## 금지 표현 가드

`pre-tool-use.mjs` 가 공유 표면 쓰기를 만나면, 다른 가드를 모두 통과한 뒤 올리는 본문을 금지 표현 사전(`config/style-rules/forbidden-words.json`)과 대조해 걸리면 막습니다 (#1442 · #1534). 기록은 남기지 않습니다. 전문가 경유 기록 · 차단과 판정본 해시는 [ADR-0058](adr/0058-doc-expert-tiers-light-by-default.md) 에서 없앴습니다.

| 항목 | 값 |
|------|-----|
| 대상 표면 | 이슈 생성 어댑터(`gh-issue.sh create`), `gh pr create`, 본문 인자(`--body` · `-b` · `--body-file` · `-F`)가 있는 `gh issue edit` · `gh pr edit` · `gh issue comment` · `gh pr comment` · `gh pr review`, `gh api` 의 댓글 · 리뷰 쓰기, 오버레이 표면. 도움말 인자(`--help` · `-h`)는 쓰기가 아니다. |
| 대조하는 본문 | 글자로 구할 수 있는 본문만 본다. gh 본문 인자(셸이 푼 글자) · 본문 파일 · `--body-file -` 의 히어닥, `gh api` 의 `-f body=` · `-F body=@파일` · `--input` JSON 의 `body`, 오버레이의 `body` 필드 · `bodyFile` 옵션 파일. 셸 변수 · 명령 치환 본문, 읽지 못한 파일, 작업 위치를 정하지 못한 상대 경로는 대조하지 않는다. |
| 대조 방식 | 어미 묶음(`%E%`)은 응답 종료 훅과 같이 펼치고, 코드 블록과 인라인 코드는 대조하지 않는다(규칙을 설명하는 글의 인용 자리). 대조는 `scripts/forbidden-words.mjs` 한 곳에 둔다. |
| 비용 | 대화 기록을 읽지 않는다. 표면이면 본문 파일을 읽고 사전과 대조한다. |
| 자체 점검 | `node scripts/selftest-forbidden-surface.mjs` |
| 비활성 | `OPS_AGENT_FORBIDDEN_WORDS_DISABLE=1`. 대외비 가드 비활성(`OPS_AGENT_CONFIDENTIAL_DISABLE=1`)과 무관하게 돈다. 사람이 한시 권한의 `emergency` 갈래를 열면 그동안 건너뛴다 (#1471). |

**표면 오버레이**: 사용자 워크플로우의 문서 도구(MCP 도구 · 명령줄 도구 등)는 `~/.claude/ops-agent/route-surfaces.local.json` 으로 더합니다. 예시는 `config/route-surfaces.example.json` 입니다. 파일이 없으면 내장 표면만 보고, 깨졌거나 정규식이 틀리면 알림 한 줄을 내고 내장 표면만 봅니다. 오버레이는 Bash · `mcp__` 도구 호출에서만 읽습니다.

| 필드 | 형식 | 역할 |
|------|------|------|
| `name` | 문자열 | 거부 안내에 나오는 표면 이름 |
| `tool` | 정규식 | 도구 이름(`Bash`, `mcp__<서버>__<도구>`) |
| `pattern` | 정규식 | Bash 면 명령 전체, 그 밖의 도구면 입력을 JSON 으로 직렬화한 문자열에 대조한다. |
| `body` | 문자열 (선택) | 본문이 든 입력 필드 이름. `mcp__` 도구면 그 값을 금지 표현과 대조한다. |
| `bodyFile` | 문자열 (선택) | Bash 표면의 본문 파일 옵션 이름(`body-file` 처럼 영숫자 · `_` · `-`). 있으면 그 옵션이 가리킨 파일을 금지 표현과 대조한다. |

## 세션당 PR 지표

한 세션에서 잡은 이슈는 몇 개든 PR 하나로 묶는다 ([ADR-0039](adr/0039-session-bundle-one-commit-per-issue.md)). `pre-tool-use.mjs` 가 `gh pr create` 를 만나면 `~/.claude/ops-agent/metrics/session-pr.jsonl` 에 한 줄 남깁니다 (#1236). 막지 않습니다. 2주 기록 뒤 안내 · 차단으로 올릴지 판정합니다.

| 항목 | 값 |
|------|-----|
| 필드 | `ts` · `session` · `agent`(서브에이전트일 때) · `repo` · `nth`(그 세션 · 그 레포에서 몇 번째 생성인지). `nth` 2 이상이 위반이다. |
| 레포 이름 | 워크트리는 `.git` 파일이 가리키는 본 레포 디렉토리 이름으로 센다. 브랜치마다 워크트리 이름이 달라 같은 레포가 갈리지 않게 한다. |
| 알려진 한계 | 뒤 가드(한시 권한 · 대외비 등)에 막힌 생성도 센다. 작업 위치를 구하지 못한 명령(셸 변수로 옮긴 디렉토리)과 세션 번호 없는 호출은 세지 않는다. |
| 보는 자리 | 세션 시작 「경로 요약」 줄 |
| 자체 점검 | `node scripts/selftest-action-gate.mjs` 「세션당 PR 지표」 |

## 세션 시작 경로 요약

SessionStart 가 시범 블록 다음에 한 줄을 냅니다. 불렀어야 할 스킬을 거쳤는지를 기계 기록으로 보는 자리입니다. 전문가 경유 항목은 ADR-0058 에서 뺐습니다.

```
[경로 · 최근 7일] 플로우 진입 누락 12건(커밋 · push) / 세션당 PR 초과 1건
```

| 항목 | 원천 |
|------|------|
| 플로우 진입 누락 | `metrics/flow-entry.jsonl` 에서 커밋 · push 가 든 `flow: missed` 줄 수. PR 생성 누락은 차단되므로 넣지 않는다. |
| 세션당 PR 초과 | `metrics/session-pr.jsonl` 에서 `nth` 가 2 이상인 줄 수, `ts` 기준 최근 7일 (아래 「세션당 PR 지표」) |

원천 파일이 없는 항목은 빼고, 모두 없으면 줄을 내지 않습니다. 파일은 끝 5MB 만 읽고 깨진 줄은 건너뜁니다. 자체 점검은 `node scripts/selftest-skill-use.mjs` 에 있습니다.

## 훅 실행 예산

훅이 하네스 타임아웃에 잘리면 그 호출의 검사는 성립하지 않는다. 잘렸다는 사실도 남지 않아, 가드가 걸려야 할 자리에서 조용히 빠진다.

그래서 **잘리기 전에 스스로 답한다.** `pre-tool-use.mjs` 는 시작 시각 기준으로 예산을 두고 그 안에서 판정을 끝낸다.

| 예산 항목 | 값 |
|-----------|-----|
| 예산 | 1500ms (`OPS_AGENT_HOOK_BUDGET_MS` 로 덮어쓴다) |
| 하위 프로세스 타임아웃 | 남은 예산 안에서만 준다 |
| 예산 초과 시 | 판정을 포기하고 통과시키되, 검사되지 않았다는 사실을 stderr 로 남긴다 |

하위 프로세스 타임아웃을 예산에 종속시키는 이유는 합이 예산을 넘던 구간이 있었기 때문이다. 각 호출이 제 시간을 지켜도 훅 전체가 잘린다.

예산을 1500ms 로 둔 근거는 실측이다. 정상 경로 전체가 37ms 이고 그중 노드 기동이 35ms 다. git 호출은 각 11ms 다. 예산은 그 40배이므로 정상 판정을 자르지 않는다. 다만 훅은 도구 호출마다 실행되므로 느린 기기에서는 지연이 보인다.

**미검사 통과를 통과와 같은 모양으로 두지 않는다.** 예산을 넘기는 상황은 검사 대상이 커서가 아니라 머신 경합이나 입력 지연 쪽이고, 그때 조용히 넘어가면 가드가 있었는지 없었는지 뒤에서 알 수 없다.

## 플러그인 자체 관리

SessionStart 훅이 플러그인 캐시 상태를 확인해 자동 복구합니다.

| 기능 | 동작 |
|------|------|
| git 자동 복원 | `.git` 없으면 자동 init + fetch |
| 버전 자동 동기화 | VERSION ↔ 캐시 디렉토리명 불일치 시 자동 갱신 |
| git identity 자동 설정 | 플러그인 리모트 호스트의 provider identity 로 자동 설정 |
| 구버전 정리 | 캐시 내 이전 버전 디렉토리 자동 삭제 |
