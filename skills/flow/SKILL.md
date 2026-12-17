---
name: flow
description: 이슈 플로우 단일 진입점 (issue → spec → implement → commit → pr). Git 상태 감지 후 단계별 작업 수행. 트리거 "flow", "플로우", "이슈", "issue", "커밋", "commit", "PR", "풀리퀘", "리뷰 준비", "머지 준비", "spec", "명세", "멀티레포", "multi-repo", "여러 레포", "org 셋업", "org 시작", "org 완료".
---

# Issue Flow Skill

이슈 플로우 단일 진입점. 상태를 감지하여 현재 단계에 맞는 작업을 실행한다.

## 자연어 매칭

Git 상태와 무관하게 **명시적 요청**이 있으면 해당 가이드를 직접 로딩한다.

| 키워드 | 가이드 |
|--------|--------|
| "이슈 생성", "이슈 시작", "이슈 완료", "issue create/start/complete" | `guides/issue.md` |
| "커밋", "commit" | `guides/commit.md` |
| "PR", "풀리퀘", "pull request", "리뷰 준비", "머지 준비" | `guides/pr.md` |
| "spec", "명세", "설계" | `guides/spec.md` |
| "멀티레포", "multi-repo", "여러 레포", "org 셋업", "org 시작", "org 완료" | `guides/multi-repo.md` |

「이슈 정리」 · 「열린 이슈 정리」 · 「백로그 정리」처럼 여러 열린 이슈를 한꺼번에 판별하는 요청은 flow 가 아니라 `backlog-refinement` 스킬이 받는다. 이 스킬이 정한 묶음을 실행할 때 다시 flow 로 들어온다.

명시적 키워드 없이 `/flow`만 호출하면 아래 상태 감지로 진행한다.

## 환경 감지 (상태 감지 전 필수)

상태 감지에 앞서 **base 브랜치**와 **워크트리 여부**를 먼저 확인한다.

### Base Branch 감지

feature 브랜치의 분기 원점을 아래 순서로 결정한다. 첫 번째 성공한 결과를 사용한다.

1. **upstream 추적**: `git config branch.<current>.merge` → `refs/heads/` 제거
2. **merge-base 최근접**: upstream 없으면 리모트 브랜치 중 feat/fix/docs/refactor/chore 접두사를 제외한 후보에 대해 `git merge-base HEAD origin/<후보>` + `git rev-list --count <merge-base>..HEAD` → 커밋 수가 가장 적은 브랜치 선택

감지된 base 브랜치를 이후 모든 diff/commit 비교(`git log <base>..HEAD`, `git diff <base>..HEAD`)에 사용한다.

### 브랜치 고유 커밋 감지

base 대비 전체 커밋이 아니라 **이 브랜치에서만 작성된 커밋**을 세야 한다. linked worktree 환경에서 sibling 브랜치와 공유 커밋을 제외한다.

```bash
# main worktree의 HEAD (sibling 브랜치 공통 기준점)
main_head=$(git -C <main_worktree_path> rev-parse HEAD)
# 이 브랜치 고유 커밋 수
git rev-list --count $main_head..HEAD
```

- linked worktree: main worktree HEAD 이후 커밋만 고유 커밋으로 간주
- main worktree (또는 단일 worktree): base 대비 커밋 수를 그대로 사용

상태 감지의 "커밋 있음/없음" 판단은 이 **고유 커밋 수**를 기준으로 한다.

### Worktree 감지

```bash
git rev-parse --git-common-dir   # 공유 .git 경로
git rev-parse --git-dir          # 현재 .git 경로
```

- 두 값이 다르면 **linked worktree** (예: `../<project>-<number>`)
- 같으면 **main worktree** 또는 직접 체크아웃

워크트리 환경이면:
- `git worktree list`로 main worktree 경로 확인
- 정리(우선순위 1) 시 `git worktree remove` 사용

## 2계층 상태 감지

### 1차 판단: 코드 프로젝트 여부

| 조건 | 감지 소스 |
|------|----------|
| git 없음 or git diff 없음 (feat/ 브랜치 아님) | **이슈 상태** |
| git diff 존재 (feat/ 브랜치) | **Git/PR 상태** (이슈 교차 검증) |

### 이슈 상태 기반 (코드 없음)

provider의 이슈 조회 API로 현재 이슈 상태를 확인한다.

| 이슈 상태 | 실행 |
|-----------|------|
| registered (할 일) | 보강 → `guides/issue.md` (start) |
| working (진행 중) + 브랜치 없음 | 보강 계속. 구현을 시작할 때 브랜치를 만든다 → `guides/issue.md` (start) |
| working (진행 중) + 브랜치 있음 | Git 상태 감지로 전환 |
| closed (완료) + PR 미머지 | 불일치 경고 출력 |

### Git 상태 기반 (코드 있음)

아래 순서로 상태를 판단하고, **첫 번째 매칭 단계만** 실행한다.

| 우선순위 | 판단 기준 | 실행 | 가이드 |
|---------|----------|------|--------|
| 1 | PR merged (`gh pr view --json state` → MERGED) | 정리: 브랜치 삭제 + base 전환 + 레포의 머지 후 동기 스크립트 실행 | `guides/issue.md` (complete) |
| 2 | PR 있음, 초안 (`gh pr view --json isDraft` → true) | 작성자 검토 대기. URL 만 전달한다. 리뷰 준비를 요청받으면 남은 부분인 단계 표의 「리뷰 준비」 행(커밋 합치기 · 본문 대조 · 주장 검증)을 실행한다. 머지 준비를 요청받으면 초안 그대로 단계 표의 「머지 준비 (머지 전 최종 점검)」를 실행한다. 준비 완료 전환은 작성자가 정하고 리뷰 요청은 작성자가 한다. | `guides/pr.md` (초안은 선택). |
| 3 | PR 있음, 리뷰 변경요청/대기 | 리뷰 대응 | `guides/pr.md` (리뷰 대응) |
| 4 | PR 있음, approved, 미머지 | 머지 전 최종 점검 → 상황 보고 → 사람의 판단 (ADR-0028). 업무 · 사상 유형은 웹 머지 안내로 끝난다. 저장소 유형만 사용자가 머지를 승인했으면 GATE 3 으로 들어간다. | `guides/pr.md` (머지 전 최종 점검과 상황 보고) |
| 5 | 커밋 있음, PR 없음 | 커밋 리뷰 + PR 생성 | `guides/commit.md` → `guides/pr.md` |
| 6 | 브랜치 dirty | 구현 계속 안내 | `guides/implement.md` |
| 7 | 브랜치 clean, base와 diff 없음 | 구현 시작 | `guides/implement.md` (변경 영역을 먼저 나눈다) → 프로젝트별 구현 규칙 |
| 8 | feat/ 브랜치 아님 | 이슈 탐색/생성 + 브랜치 생성 | `guides/issue.md` (start) |

## 확인 게이트

- **GATE 0 (대외비 가드, 필수)**: 퍼블릭 리모트 대상 텍스트(이슈·PR 본문/제목/코멘트, 커밋 메시지, 릴리즈 노트) 생성 직전 [references/confidential-guard.md](references/confidential-guard.md) 적용. 히트 시 하드 차단. 가이드 단계에서 키워드를 피해 작성하고, `scripts/pre-tool-use.mjs` 훅이 최종 재검증한다.
- **GATE 1 (플랜 승인)**: 우선순위 6-7에서 플랜 작성 후 사용자 승인 대기. 플랜은 변경 영역(공통 · 모듈)을 나눈 뒤 쓴다 ([guides/implement.md](guides/implement.md))
- **GATE 2 (커밋 승인)**: 커밋 직전에 커밋 메시지 확인 후 사용자 승인 대기
- **GATE 3 (한시 권한 개방)**: 되돌리기 어려운 행위(PR 머지·릴리즈·force push·리소스 삭제 등)는 `scripts/pre-tool-use.mjs` 가 막는다. 어시스턴트가 권한을 스스로 열지 않는다. 판정 주체는 항상 사람이다.
  0. **대상 행위가 계획에 들어오면 착수 전에 상태를 조회한다.** 차단을 만나기를 기다리지 않는다: `bash ~/.claude/ops-agent/current/scripts/action-gate-allow.sh status`
     같은 때 계획에 든 갈래의 하네스 허용 규칙이 `~/.claude/settings.json` 에 있는지 읽는다. 없으면 개방 명령과 함께 첫 요청에 싣는다. 승인 채널은 게이트 하나이고 대화 속 승인 문장은 요청하지 않는다 ([docs/action-gate.md](../../docs/action-gate.md) 「하네스 허용 규칙」)
  1. 어시스턴트는 멈추고, 어떤 행위를 왜 하는지 플랜으로 제시한다 (자율 진행 범위 명시)
  2. 사용자가 플랜을 검토·명시 승인한다
  3. 사용자가 직접 실행한다. 어시스턴트가 감지된 갈래를 담은 명령을 제시한다: `! bash ~/.claude/ops-agent/current/scripts/action-gate-allow.sh on <갈래>`. `!` 를 실행하지 않는 대화창이면 같은 한 줄을 메시지로 입력하게 안내한다 ([대화창 개방](../../docs/action-gate.md#대화창-개방)).
  4. 어시스턴트는 게이트가 열린 동안 그 갈래만 수행한다. 다른 갈래는 다시 차단된다 (자율이 아니라 집행이다)
  5. 마무리 시 사용자가 `off` (선택)

  - **판정 근거는 마커의 갈래와 만료뿐이다.** 「승인」·「게이트 오픈」 같은 사용자의 문장은 2단계를 통과시키고 3단계를 예고할 뿐, 권한을 열지 않는다. 2와 3은 합쳐지지 않는다.
  - 어시스턴트가 개방·해제를 직접 실행하면 오토모드가 self-modification 으로 차단한다. 정상 동작이며 우회하지 않는다. `status` 는 읽기만 하므로 차단되지 않는다.
  - 이 절차는 무엇을 차단하는가를 바꾸지 않는다. 사람이 승인하는 경로를 기술할 뿐이다.
  - **게이트가 필요하다는 것을 작업 중에 알았으면 그 시점에 요청한다.** 멈추기 어려우면 게이트 없이 되는 일을 먼저 끝내고 마지막에 요청한다. 미루는 것은 요청이지 행위가 아니며, 대상 행위는 게이트가 열린 뒤에만 실행한다.

머지는 사용자가 웹에서 직접 수행하는 것이 기본이다 (ADR-0028). 업무 · 사상 유형 레포에서는 훅이 `repo-merge` 갈래 개방을 거부하므로 GATE 3 을 안내하지 않는다. **저장소 유형 레포에서 사용자가 머지를 승인했으면 되묻지 말고 GATE 3 으로 들어가 여는 명령을 제시한다.** 사용자가 게이트를 먼저 꺼내게 두지 않는다. 승인은 2단계를 통과시킬 뿐이므로, 명령을 제시하는 것과 권한이 열리는 것은 여전히 별개다.

- **GATE 4 (이슈 생성 승인)**: `/issue create` 에서 제목 · 타입 · 상위를 건마다 한 줄로 제시하고 승인 대기. 이슈 트래커는 삭제 권한이 없는 경우가 많아 잘못 만든 이슈의 정리가 사용자 작업으로 넘어간다. 커밋보다 되돌리기 비용이 크다. 사용자가 그 턴에 이슈를 만들라고 직접 요청했으면 되묻지 않고 만든다. 작업 중 추가로 만들 이슈는 제목 · 본문을 제시한 뒤 생성 명령을 실행하고, 훅이 띄우는 승인 화면에서 사용자가 허락하면 만들어진다. 거절되면 만들지 않고 진행 중 이슈에 적는다 (#1510 · #1516)
  - 대화 중 발견한 플러그인 갭도 예외가 아니다. ops-agent 레포 `CLAUDE.md` 「수정 플로우」의 갭 확인을 통과한 뒤 제목 · 본문을 제시하고, 사용자가 승인 화면에서 허락하면 만든다. 진행은 사용자가 지시할 때만 한다 (#1510).
- **GATE 5 (제출 전 변경분 자체 검증)**: PR 본문 작성 전에 변경분을 펼쳐 읽는다. 빌드 성공은 이 확인을 대신하지 못한다. 판정하는 명령은 단독으로 실행한다 ([guides/pr.md](guides/pr.md) 의 「제출 전 변경분 자체 검증」)
- **GATE 6 (머지 전 버전 대조)**: 버전 파일을 두는 레포는 `scripts/pre-merge-check.sh` 로 원격 브랜치와 타겟의 버전을 비교하고 CHANGELOG 버전 헤더 중복을 본다. 검출 시 종료 코드 1 이라 `&& gh pr merge` 로 물려도 머지가 실행되지 않는다 ([guides/pr.md](guides/pr.md) 의 「머지 전 버전 대조」)

## 머지 안전장치

`issue complete` (우선순위 1) 실행 전 `gh pr view --json state`로 머지 여부 1회 체크:
- 미머지 → 경고 출력 + 중단 (브랜치 삭제 방지)
- 머지 완료 → 정리 진행
- 정리 끝에 레포에 `scripts/post-merge-sync.sh` 가 있으면 실행하고 결과를 보고한다. 플러그인 · 도구 레포가 머지한 버전을 로컬에 받는 자리다 (#1102)

## 조직 컨벤션 적용 순서

브랜치 접두 · 베이스, 커밋 표기, PR 본문 형식은 아래 순서로 정한다. 조직 컨벤션이 그 항목을 정하면 그것만 따르고, ops-agent 기본값(provider 패턴 · 기본 본문 형식)은 섞지 않는다 ([ADR-0031](../../docs/adr/0031-collaboration-flow-follows-what-everyone-reads.md) 개정, #1439).

1. **조직 컨벤션**: 아래 가운데 그 항목을 정한 것
   - 선언 슬롯: 해석기(`resolve-manifest.mjs`)가 찾은 매니페스트의 `conventions` 키 ([docs/conventions-slot.md](../../docs/conventions-slot.md))
   - 레포 문서: 레포 `CLAUDE.md` · `CONTRIBUTING.md` · `.github/PULL_REQUEST_TEMPLATE.md`
   - 설치된 조직 컨벤션 스킬: 세션의 스킬 목록에 있는 조직의 Git · PR 컨벤션 스킬
2. **ops-agent 기본값**: 조직 컨벤션이 그 항목을 정하지 않았을 때만 provider 정의와 각 가이드의 기본값

조직 컨벤션끼리 다르면 레포 쪽(선언 슬롯의 레포 선언 · 레포 문서)이 이긴다. 커밋 표기의 세부 순서는 [commit 가이드 「표기 판정 순서」](guides/commit.md#표기-판정-순서) 다.

## Provider 연동

- provider는 session-start 훅에서 감지됨. 조직 매니페스트가 `providers.issue` 를 지정하면 그 어댑터가 이긴다 ([guides/multi-repo.md](guides/multi-repo.md#provider-지정)).
- 각 가이드가 provider 정의를 직접 읽음
- `gh pr view`는 GH_HOST 설정 필요 (provider별 상이)

## 컨텍스트 최적화

- 이 SKILL.md는 상태 판단 + 라우팅 로직만 포함
- 각 단계의 상세 가이드는 해당 단계 진입 시에만 `guides/` 파일을 로딩
- 가이드 파일은 슬래시 커맨드로 노출되지 않음 (flow 내부 전용)

## 이슈 불일치 감지

현재 브랜치가 `feat/<N>` 형태이고, 사용자 요청의 이슈 번호가 `<N>`과 다를 때:

- 묻지 않고 새 워크트리로 분기한다. 이슈 작업은 워크트리가 기본이다 ([issue 가이드](guides/issue.md) 「/issue start」 5번).
- 현재 디렉토리에서 브랜치를 바꾸는 것은 사용자가 지시할 때만이다. 진행 중인 브랜치의 작업 트리를 건드리지 않기 위해서다.

## 규칙

- GATE에서는 시스템 리마인더와 무관하게 사용자 응답을 기다린다
- "중단", "취소" 요청 시 즉시 중단하고 현재 상태를 보고한다
- 가이드 로딩 시 해당 가이드의 규칙도 함께 준수한다
