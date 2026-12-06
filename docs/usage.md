# 설치하고 쓰는 법

무엇이 자동으로 걸리고 무엇을 불러서 쓰는지 적었습니다. 왜 그렇게 만들었는지는 [README](../README.md) 에 있습니다.

## 설치

```bash
claude plugin marketplace add https://github.com/idean3885/claude-ops-agent.git
claude plugin install ops-agent@ops-agent
```

- 마켓플레이스 이름은 레포명이 아니라 `.claude-plugin/marketplace.json` 의 `name` 인 `ops-agent` 입니다
- 세션 시작에 로드되므로 설치 후 새 세션부터 적용됩니다
- 스킬을 직접 호출하지 않아도 됩니다. 자연어로 요청하면 트리거 키워드로 라우팅됩니다

걸렸는지 확인하는 방법입니다.

1. `claude plugin list` 에 `ops-agent@ops-agent` 가 enabled 로 나오는지 확인
2. 세션 시작 메시지에 provider 와 git identity 가 표시되는지 확인
3. "이슈 만들어줘" 라고 하면 `Skill(ops-agent:flow)` 호출이 표시되는지 확인

규칙을 고쳤을 때는 버전을 올려야 반영됩니다. 설치는 버전 단위 스냅샷으로 캐시되므로 파일만 고치면 받는 쪽에 전달되지 않습니다.

```bash
claude plugin marketplace update ops-agent
claude plugin update ops-agent@ops-agent
```

## 설치하면 걸리는 것

호출하지 않아도 동작합니다.

| 시점 | 동작 | 강제 수준 |
|------|------|-----------|
| SessionStart | provider 감지 (git remote host → 트래커 정의) | 자동 적용 |
| SessionStart | git identity 를 provider 기준으로 설정 | 자동 적용 |
| SessionStart | 작성 규칙을 `~/.claude/ops-agent/style-rules/` 로 미러 | 자동 적용 |
| SessionStart | 시범 적용 규칙 주입 (`~/.claude/ops-agent/trials.local.json`, 세션 1회, 디렉토리 무관). 지표도 원인도 없는 시범은 주입하지 않고 「시범 미등록」 한 줄로 알림 | 자동 적용 |
| SessionStart | 경로 요약 한 줄: 최근 7일 공유 표면 쓰기 경유 · 누락 · 판정 불가, 레슨 원인 「경로」, 플로우 진입 누락 ([hooks-config](hooks-config.md#세션-시작-경로-요약)) | 알림 |
| PreToolUse | 대외비 키워드가 공개 표면으로 전송되는 명령 | **실행 전 차단** |
| PreToolUse | 커밋·PR·이슈 본문의 구현 세부 서술 | **실행 전 차단** |
| PreToolUse | 커밋 메시지 · PR 제목 · 본문 · 코멘트에서 한글과 붙은 한자 | **실행 전 차단** |
| PreToolUse | 이슈 · PR 본문 · 코멘트의 불릿 안 머리말 · 물결표 취소선 (글 판정 가드) | **실행 전 차단** |
| PreToolUse | 어댑터(`scripts/gh-issue.sh`)를 거치지 않은 이슈 생성 (`gh issue create` · `gh api …/issues`) | **실행 전 차단** |
| PreToolUse | 머지·릴리즈·force push·클러스터 변경·리소스 삭제 | **사용자가 세션 허용을 켤 때까지 차단** |
| PreToolUse | 기본 브랜치 직접 push, `reset --hard`·`clean -f`·`branch -D`·`update-ref -d`·`restore` | **사용자가 세션 허용을 켤 때까지 차단** |
| PreToolUse | 커밋·push·PR 생성 직전, 그 세션이 플로우 가이드를 읽었는지 | 기록 (`metrics/flow-entry.jsonl`). 읽지 않은 세션의 PR 생성은 **차단** |
| PreToolUse | 공유 표면 쓰기(이슈 · PR 생성 · 본문 편집 · 댓글, PR 리뷰, `gh api` 댓글 · 리뷰, 범위 안 md 를 미는 push, 오버레이 문서 도구) 직전, 그 세션이 기술 커뮤니케이션 전문가 판정을 거쳤는지 ([hooks-config](hooks-config.md#전문가-경유-지표)) | 기록 (`metrics/expert-route-YYYY-MM.jsonl`). 누락 · 인라인 · 마지막 판정 revise · hold, pass 여도 올리는 본문이 판정받은 본문과 다르거나 해시 표식이 없으면 차단 |
| PostToolUse | 문서 편집 후 표현·구조 위반 위치와 수치 | 알림 (마커 파일 있을 때만) |
| PostToolUse | 스킬·지침·provider 문서 편집 시 `authoring`(AU1~AU8) 자가 점검 지시 | 알림 (경로로 읽는 쪽 판정) |
| UserPromptSubmit | 자율 위임 문구(자율 진행 · 위임 · 게이트 오픈)를 받은 턴에 계획 · 권한 선취 절차(GATE 3 0단계) 주입 | 알림 (발동은 `metrics/autonomy-prompt.jsonl`, 세션 식별자 포함) |
| UserPromptSubmit | 세션 마무리 신호(세션 마무리 · 마무리합니다)를 받은 턴에 마무리 절차(대상 수집 · 잔여 처리 · 판결) 주입. `~/.claude/ops-agent/wrap-repos.local.json` 에 둔 워킹 카피의 미커밋 파일 중 이 세션 도구 입력에 경로가 나온 것을 워킹 카피마다 한 줄로 더한다(없으면 0줄, 예시 `config/wrap-repos.example.json`) | 알림 (발동은 `metrics/session-wrap-prompt.jsonl`, 세션 식별자 포함) |
| UserPromptSubmit | 메시지 전체가 게이트 개방 명령 한 줄이면 `!` 를 실행하지 않는 대화창에서도 그 명령을 실행한다 ([대화창 개방](action-gate.md#대화창-개방)). | 개방 마커 (`.cache/action-gate-allow.json`) |
| Stop → 다음 턴 | 직전 응답의 표현 규칙 위반 | 교정 요청 |

구조 검출은 문단 길이·산문 연속·시각 요소 주기·목록 항목 수·테이블 열 수·헤딩 레벨·코드 언어를 집계합니다. 정규식은 어휘만 보므로 산문이 몇 문단 쌓였는지는 따로 세야 알 수 있습니다.

요청부터 응답까지 어디서 막고 어디서 알리는지입니다.

```mermaid
flowchart LR
  U["요청"] --> P["UserPromptSubmit<br/>표현 규칙 위반 통지 · 자율 위임 절차 주입 · 세션 마무리 절차 주입"]
  P --> W["작업"]
  W --> T{"도구 실행"}
  T -->|"공개 표면 쓰기"| C["대외비 가드"]
  T -->|"커밋·PR 본문"| H["What 가드"]
  T -->|"이슈 생성"| I["이슈 생성 가드"]
  T -->|"PR 생성"| D["초안 PR 가드"]
  T -->|"레포 읽기·쓰기"| R["레포 허용 목록"]
  T -->|"머지·릴리즈·삭제"| A["한시 권한"]
  T -->|"문서 편집"| E["편집 후 자가 점검"]
  C -->|히트| X["차단"]
  H -->|히트| X
  I -->|직접 호출| X
  D -->|초안 아님| X
  R -->|미등록·읽기 전용 쓰기| X
  A -->|미허용| X
  C -->|통과| OK["실행"]
  H -->|통과| OK
  I -->|어댑터| OK
  D -->|초안| OK
  R -->|등록| OK
  A -->|허용| OK
  E --> OK
  OK --> S["Stop<br/>응답 스캔 → 다음 턴 통지"]

  classDef block fill:#ffe9e9,stroke:#c0392b,color:#1a1a1a
  classDef pass fill:#e8f5e9,stroke:#2e7d32,color:#1a1a1a
  class X block
  class OK,S pass
```

차단 대상과 통과 절차는 [action-gate.md](action-gate.md), 표현 규칙 설정은 [hooks-config.md](hooks-config.md) 에 있습니다.

## 불러서 쓰는 것

자연어 트리거로 진입합니다.

| 스킬 | 역할 | 트리거 |
|------|------|--------|
| `/flow` | 이슈 플로우 단일 진입점. 여러 레포 작업 포함 | "flow", "플로우", "멀티레포", 자연어 수정 요청 |
| `/setup` | provider 등록, 상태 확인, overlay 설정 | "setup", "설정" |
| `/write` | 글 작성·수정 (계획 → 초고 → 퇴고) | "글 작성", "계획", "초고", "퇴고", "지면 활용" |
| `/lint` | 교정. 규칙과 대조해 위반 위치를 찾는다 (AI 티·가독성·톤·구두점). | "교정", "검증", "가독성 검사", "지면 활용" |
| `/expert` | 분야 전문가의 설계 검토 · 실무 문의 판단. 전문가가 근거와 노하우로 결론과 사유를 내고, 「토론」 · 「논의」를 요청하면 전문가끼리 반박하고 결론 보고 하나를 냄. 원칙 · 방향은 방향 문답 | "전문가", "기획 검토", "설계 검토", "의견 듣자" |
| `/zero-base-review` | 맥락 없는 판단 모델 에이전트가 원천과 대조해 심각도(차단 · 권장 · 사소)를 붙인 지적만 낸다. 차단 0건까지 최대 3회. 연속 두 회차에서 차단이 줄지 않으면 멈춰 보고한다. 모든 작업이 끝난 뒤 사용자가 전체 조사로 부른다. 지적을 결함과 미결로 나눈다. | "제로베이스 검토", "제로베이스 체크" |
| `/planning-sync` | 기획 최신화. 기획을 다시 읽어 스냅샷과 지문으로 증분 비교하고, 디프 드래프트에서 설계 · 기능 변경이 나오면 이슈로 올림 (기획은 읽기만). 부르지 않아도 기획 도메인의 설계 · 구현 착수와 화면 근거 답변 직전에 그 도메인만 돈다. | "기획 최신화", "기획 업데이트 확인" |
| `/backlog-refinement` | 이슈 정리. 열린 이슈를 최신 main 기준으로 다시 판별해 반영된 것은 닫고, 판단이 필요 없는 것은 세션 묶음으로 고치고, 사람 판단 항목은 전문가 토론 결론과 플랜으로 한 번에 컨펌받는다. 실행마다 결과 한 줄을 남긴다. | "이슈 정리", "열린 이슈 정리", "백로그 정리" |
| `/learn` | 세션 교정에서 사실·절차·취향만 골라 승격 ([레슨런 자산화](lessons.md)) | "learn", "레슨런", "레슨 정리", "교훈" |
| `/re-pitch` | 전달되지 않은 답변을 다시 던진다 (요약이 아니라 재설명) | "무슨 말인지 모르겠다", "안 와닿는다", "다시 설명" |
| `/infra-experiment` | 클라우드 구성을 만들고 부하를 올려 한계를 관측한 뒤 철거 | "부하 테스트", "인프라 검토", "인프라 설계", "샌드박스" |
| `/cluster-check` | 살아 있는 클러스터를 조회해 판정하고 보고 (읽기만) | "클러스터 점검", "쿠베 체크", "파드 상태", "장애 조사" |
| `/dbgate` | 웹 DB 관리 도구를 필요할 때만 띄우고 접속 목록의 계정 · 폴더 · 읽기 전용을 미리 채워 연다. 탭을 닫으면 스스로 꺼짐 | "디비 오픈", "디비 게이트", "DB 접속 추가" |
| `/port-forward` | 클러스터 안 관리 화면을 kubectl 서비스 포워딩으로 고정 로컬 포트 · 서비스 · 사이트별 `*.localhost` 주소에 연다. DbGate 포트와 겹치면 띄우지 않고, 로그인 암호는 클립보드로만 옮긴다 | "포워딩", "관리 화면 열어", "port-forward" |
| `/whiteboard` | 사용자가 로컬 화이트보드에 그린 판을 같은 화면에서 읽어 원천과 대조하고 빨간 주석을 단다. 맞춘 판을 확정본으로 저장 | "화이트보드", "그려 보겠다", "판 열어" |
| `/db-query` | DB 조회 요청을 DBA 판단 뒤 가드(읽기 문장 · 계정 권한 · 비용 · 개인정보 가림)가 걸린 도구로 실행. 쓰기는 사람에게 넘김 | "DB 조회", "쿼리 돌려", "데이터 확인" |
| `/transcribe` | 녹음 파일에서 대화록 원문(`.vtt` · `.txt` · `.speakers.txt`)을 추출하고 대응표로 교정한 정리본(`.md`)까지 만든다. 요약 · 해석은 소비 프로젝트 | "녹음", "대화록", "녹취", "받아쓰기" |
| `/menubar-passwords` | 서브도메인별 웹 로그인 암호를 단축키로 앞 앱에 타이핑하는 macOS 상단 바 앱의 설치 · 실측 · 폐기 안내. 인증서 · 키체인 · 권한 명령은 사람이 실행 | "암호 앱 설치", "상단 바 암호" |
| `/bootstrap` | 스킬이 선언한 외부 의존을 모아 상태 보고. 설치 명령은 건네고 실행은 사용자 | "부트스트랩", "의존 확인", "옵스 업데이트", "플러그인 설치" |

개인 용도로만 쓰는 스킬과 스크립트는 [personal-scope.md](personal-scope.md) 에 따로 적었습니다.

`flow` 하나가 git 상태를 감지해 현재 단계를 실행합니다. 플랜·커밋·머지 세 곳에서 사용자 승인을 받고 진행합니다. 커밋 타입이 체인지로그 분류와 버전 증분을 결정하며(`feat`→`Added`/MINOR, `fix`→`Fixed`/PATCH, `!`·`BREAKING CHANGE:`→MAJOR) 표기는 레포·org 선언이 기본값을 대체합니다.

| 찾는 것 | 정본 |
|---------|------|
| 구현 단계 규칙 (변경 영역 분류, 빌드 스크립트) | [skills/flow/guides/implement.md](../skills/flow/guides/implement.md) |
| 커밋 단계 규칙 | [skills/flow/guides/commit.md](../skills/flow/guides/commit.md) |
| 선언 위치·해석 순서 | [conventions-slot.md](conventions-slot.md) |
| 이 결정의 배경과 기각한 대안 | [adr/0002-convention-scope-and-ownership.md](adr/0002-convention-scope-and-ownership.md) |
| 작업 강도·컨텍스트 예산 | [effort-policy.md](effort-policy.md) |

## 프롬프트 예시

스킬 이름을 붙이지 않아도 됩니다. 위 표의 트리거가 문장에 들어 있으면 그 스킬로 갑니다. `/이름` 을 앞에 붙이면 그 스킬을 바로 실행합니다. 커밋 · 머지처럼 시점을 사람이 정하는 행위에 씁니다.

| 하려는 것 | 이렇게 말합니다 | 들어가는 곳 |
|-----------|----------------|-------------|
| 쌓아 둔 참조부터 보기 | "○○ 연동 작업 전에 참조 자산부터 찾아 주세요" | `/flow` 시작의 참조 자산 검색 ([PARA 참조 자산 배치](../templates/para/README.md)) |
| 파악한 결과 남기기 | "오늘 파악한 ○○ 구조를 참조 자산으로 정리해 주세요", "○○ 연동 지식 보완" | 파악을 마친 세션의 등재. 같은 대상 파일이 있으면 갱신 |
| 이슈로 시작하기 | "이거 이슈 만들어서 진행해 주세요" | `/flow` |
| 세션 교정 남기기 | "레슨 정리" | `/learn` |
| 기획 다시 읽기 | "○○ 기획 최신화" | `/planning-sync` |

"○○" 자리에 환경 · 시스템 이름을 넣습니다. 참조 자산은 그 이름으로 찾습니다.

## 직접 실행하는 것

스킬로 노출하지 않은 스크립트입니다. 매 세션 시스템 프롬프트를 차지할 만큼 자주 쓰지 않아 스크립트로 뒀습니다.

| 스크립트 | 용도 | 문서 |
|----------|------|------|
| `scripts/worktree-create.sh` | 같은 레포의 여러 PR 을 병렬로 볼 때 워크트리 분기 | [worktree.md](worktree.md) |
| `scripts/bump-version.sh` | 버전 4곳 동시 갱신 | [CONTRIBUTING.md](../CONTRIBUTING.md) |
| `scripts/post-merge-sync.sh` | 머지 후 로컬 캐시 동기 | [CONTRIBUTING.md](../CONTRIBUTING.md) |
| `scripts/action-gate-allow.sh` | 되돌리기 어려운 행위의 세션 허용 토글 | [action-gate.md](action-gate.md) |
| `scripts/pre-merge-check.sh` | 머지 전 버전·CHANGELOG 대조 (검출 시 종료 코드 1) | [action-gate.md](action-gate.md) |
| `scripts/gh-issue.sh` | 이슈 생성 · 시작 어댑터 (github provider). 한자 섞임 검사 → 글 판정 → 본문 구조 검사 → 라벨 → 생성 → 시작 결정 | [PROVIDER.md](../providers/PROVIDER.md) |
| `scripts/issue-body-rules.mjs` | 이슈 본문 구조 룰 정본 (ISS1 · ISS5 · ISS6 · ISS7 · ISS10). 어댑터가 부른다. | [action-gate.md](action-gate.md) |
| `scripts/han-intrusion.mjs` | 한글 음절에 붙은 한자(생성 중 바뀐 글자) 검사. 이슈 어댑터와 커밋 · PR 쓰기 훅(한자 섞임 가드)이 부른다. 띄어 쓴 한자 낱말은 통과 | [PROVIDER.md](../providers/PROVIDER.md) |
| `scripts/selftest-han-intrusion.py` | han-intrusion.mjs 자체 점검 | [PROVIDER.md](../providers/PROVIDER.md) |
| `scripts/selftest-action-gate.mjs` | 한시 권한 · 통과 기록 · 레포 유형 · 이슈 생성 가드 · 초안 PR 가드 · 주장 검증 자체 점검 | [action-gate.md](action-gate.md) |
| `scripts/selftest-issue-adapter.mjs` | 이슈 본문 룰 · 어댑터 계약 자체 점검 (가짜 gh · git) | [action-gate.md](action-gate.md) |
| `scripts/selftest-build-guard.mjs` | 빌드 스크립트 가드 자체 점검 | [hooks-config.md](hooks-config.md) |
| `scripts/selftest-db-client-boundary.mjs` | DB 클라이언트 경계 알림 자체 점검 | [hooks-config.md](hooks-config.md) |
| `scripts/selftest-final-check-head.sh` | 최종 점검 원격 head · 로컬 HEAD 비교 자체 점검 | [action-gate.md](action-gate.md) |
| `scripts/selftest-final-check-transcripts.sh` | 최종 점검 항목 e 의 녹음 정리본 판별 자체 점검 | [action-gate.md](action-gate.md) |
| `scripts/selftest-repo-allowlist.mjs` | 레포 허용 목록 가드 자체 점검 (실제 훅 · 실제 git) | [action-gate.md](action-gate.md) |
| `scripts/selftest-access-targets.mjs` | 접근 대상 허용 목록 가드 자체 점검 (실제 훅 · 실제 개방 스크립트, 임시 HOME) | [action-gate.md](action-gate.md) |
| `scripts/selftest-worktree-cleanup.sh` | 워크트리 정리의 안전장치(dirty 거부 · 정규 clone 보존 · bare clone 삭제) 자체 점검, 실제 git | [worktree.md](worktree.md) |
| `scripts/devtools-allow.py` | DevTools MCP 허용 URL 추가(`scheme://호스트[:포트][/경로]` 형식 밖이거나 호스트가 고정되지 않은 패턴, node 의 URLPattern 이 못 만들거나 다르게 해석하는 패턴은 거부) · 격리 맞춤(고정 프로필 · 격리 끄기 인자를 걷음) · http 패턴이면 https 자동 전환을 끄는 인자 추가 · 끝이 `/` 인 패턴(셸이 `*` 를 지운 것) 거부 · 대화창에 친 한 줄은 사용자 입력 훅이 실행 · `--check` 로 격리가 아닌 등록 · https 자동 전환을 다 끄지 않은 http 등록 점검 · 패턴을 더하면 그 패턴만 걷는 복구 명령 출력 · `--remove` 로 작업 뒤 복구(마지막 패턴은 걷지 않음) (공식 CLI 로 같은 범위에 다시 등록, 실행 · 다시 연결은 사용자) | [working-principles.md](working-principles.md) |
| `scripts/selftest-devtools-allow.py` | devtools-allow.py 자체 점검 (가짜 설정 · 가짜 CLI). node 의 URLPattern 필요(스크립트 판정과 대조 · node 없음 경로 점검) | [working-principles.md](working-principles.md) |
| `scripts/usage-log.py` | 모델 사용량을 쓰는 작업의 비용 수집 · 역산. `install` · `uninstall` 로 상태줄 래퍼(`scripts/usage-statusline.sh`)를 켜고 끄며, `estimate` 가 윈도우별 한도 대비 % · 토큰 · 달러와 레슨런 몫을 낸다. | [hooks-config.md](hooks-config.md#사용량-지표) |
| `scripts/selftest-usage-log.py` | 상태줄 래퍼 출력 보존 · 기록 실패 무시 · 변경 없을 때 · 설치 멱등 · 트랜스크립트 집계 · 단가 대조 · 역산 자체 점검 | [hooks-config.md](hooks-config.md#사용량-지표) |
| `scripts/terms.py` | 표준 용어 목록 검사(문장 시험 예문) · 세션 교정 줄 수집 · 정답률 집계(제거 후보) | [terms.md](../config/style-rules/base/terms.md) |
| `scripts/selftest-terms.py` | terms.py 자체 점검 | [terms.md](../config/style-rules/base/terms.md) |
| `scripts/selftest-transcribe-cleanup.py` | transcribe 교정(대응표 치환 · 원문 보존 · 덮어쓰기 거부) 자체 점검 | [transcribe](../skills/transcribe/SKILL.md) |
| `scripts/resolve-manifest.mjs` | 소유자 식별과 org·repo 매니페스트 발견 | [conventions-slot.md](conventions-slot.md) |
| `config/style-rules/metrics/tells_count.py` | AI 티 지표 측정 | [지표 정의](../config/style-rules/metrics/metrics-spec.md) |
| `config/style-rules/metrics/length_stats.py` | 유형별 분량 기준값(행) 측정 | [분량 SSOT](../config/style-rules/base/length.md) |

프로파일을 받는 스크립트는 대상 목록·판정 기준·임계값을 갖지 않고 소비 프로젝트가 공급합니다.

경로는 `~/.claude/ops-agent/current` 로 잡습니다. SessionStart 가 이 링크를 활성 버전으로 유지하므로 갱신해도 명령이 그대로 남습니다.

```bash
bash ~/.claude/ops-agent/current/scripts/action-gate-allow.sh status
```

플러그인 캐시의 버전 디렉토리를 직접 쓰지 않습니다. 이름이 갱신마다 바뀌고 글롭으로 찾으면 자릿수가 다른 버전이 섞였을 때 사전순 정렬이 최신을 집지 못합니다.

## 특화 계층을 채우는 자리

이 레포의 골격을 그대로 쓰고 자기 정의만 채웁니다. 트래커별 동작은 provider 로 추상화되어 있고 SessionStart 훅이 git remote host 로 자동 감지합니다. provider 등록은 `/setup provider`, 커스텀 작성은 [providers/PROVIDER.md](../providers/PROVIDER.md) 를 씁니다.

| 위치 | 용도 |
|------|------|
| `providers/github.md` | 기본 내장 provider |
| `~/.claude/ops-agent/providers/` | 로컬 전용 커스텀 provider |
| `~/.claude/ops-agent/overlays/` | host별 오버레이 설정 |
| `~/.claude/ops-agent/experts/` | 로컬 전용 전문가. expert 로스터에 합쳐지고, 파일명이 겹치면 내장보다 먼저 열린다 |
| `templates/` | 소비 프로젝트용 CLAUDE.md·프로파일·워크플로우 템플릿 |

여러 레포에 걸친 변경도 `/flow` 로 진행합니다. 작업 범위를 정할 때 레포별 워크트리 · 통합 브랜치 · 조직별 provider 를 함께 맞춥니다 (`skills/flow/guides/multi-repo.md`).

## 요구사항

- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code)
- [GitHub CLI](https://cli.github.com/) (`gh`)

외부 CLI 인증이 만료되면 스코프 고정·만료·사람이 값을 만지지 않음이라는 세 속성을 기준으로 자격을 고릅니다. 권한 단위 판단, 서비스별 스코프 실측, 정적 토큰을 쓸 때 채울 조건은 [external-auth.md](external-auth.md) 에 정리했습니다.
