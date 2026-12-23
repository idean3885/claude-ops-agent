# CLAUDE.md

AI 기반 프로젝트 협업 가이드 (범용)

## 작업 방식

**AI-Native Development (Spec-Driven Workflow)**

```
spec(Markdown) → implement(AI) → review → commit → PR → merge
```

마크다운 명세를 기반으로 AI 에이전트가 구현하며, 커밋/푸시는 사용자 검토 후에만 수행합니다.

## Git Flow

브랜치 전략, 작업 플로우 상세는 각 스킬 호출 시 안내됩니다.

> 브랜치명은 provider 정의에 따른 패턴을 사용한다. 기본값: `{타입}/{이슈번호}`.

### 착수 전 필수 확인

브랜치와 베이스는 착수 시점에 정해진다. 커밋 단계에서 확인하면 이미 그 위에 커밋이 쌓여 있어 고치는 값이 커진다.

- [ ] **지울 것이 있으면 다른 소비자를 먼저 찾는다**: `grep -rn` 으로 참조를 전수 확인한다. 한 기능과 함께 들어온 파일이 다른 기능의 원천일 수 있다

## 이슈 플로우 (Issue Flow)

```
Issue → Spec → Implement → Commit → PR
```

이슈 하나의 생애주기를 관리하는 플로우입니다.
수정 요청을 자연어로 받은 경우, `/flow` 스킬로 전체 플로우를 안내한다.

### Provider 시스템

이슈 트래커별 동작을 provider로 추상화합니다.

| 위치 | 용도 |
|------|------|
| `providers/github.md` | 기본 내장 provider (GitHub) |
| `providers/PROVIDER.md` | 커스텀 provider 작성 템플릿 |
| `~/.claude/ops-agent/providers/` | 로컬 전용 커스텀 provider |
| `~/.claude/ops-agent/overlays/` | host별 오버레이 설정 |
| `~/.claude/ops-agent/experts/` | 로컬 전용 전문가. expert 로스터에 합쳐지고, 파일명이 겹치면 내장보다 먼저 열린다 |
| `~/.claude/ops-agent/planning/` | 기획 최신화의 프로젝트별 기획 출처 · 스냅샷 · 대조할 설계 · 반영 이슈 자리 · 추출 스크립트 · 조회 도구 오버라이드 |

### 스킬 목록

`skills/` 하위 디렉토리와 각 `SKILL.md` 의 `description` 이 정본이다.

issue · spec · implement · commit · pr 은 별도 스킬이 아니라 `/flow` 내부의 단계 가이드(`skills/flow/guides/`)로 통합되어 있다. 단계 진입 시에만 로딩된다.

## 핵심 규칙

1. **명세 우선**: 코드 작성 전 명세 문서 먼저
2. **동기화 유지**: 문서와 코드는 항상 일치
3. **읽히는 흐름**: 협업 흐름은 누가 봐도 읽히는 쪽에 맞춘다. 기준점은 컨벤션, 깊이는 팀 수준, 자체 규칙은 부득이할 때만 ([ADR-0031](docs/adr/0031-collaboration-flow-follows-what-everyone-reads.md))

## 검증

새로운 기준이나 규칙을 정할 때, 아키텍처를 결정할 때는 해당 분야 전문가의 판단을 받는다. 전문가가 표준 근거와 실무 노하우로 결론과 사유를 내고, 개발자가 이의를 내거나 토론을 요청하면(전문가끼리 반박한 뒤 결론 보고), 결정은 개발자가 한다.

CLAUDE.md 조각·스킬·훅·서브에이전트의 구조는 예외다. `code.claude.com/docs` 의 문장을 먼저 찾아 그대로 따르고, 벗어날 때만 ADR 에 그 문장을 인용해 반박한다 ([ADR-0016](docs/adr/0016-official-docs-are-the-default.md)).

일반 구현·문서 작업에는 별도 검증 단계를 두지 않는다. 예외는 리뷰 준비의 주장 검증이다. 머지 차단의 통과 조건이라 맥락 없는 에이전트로 주장 표를 원천과 대조한다 ([PR 가이드](skills/flow/guides/pr.md#주장-검증), ADR-0030). [제로베이스 검토](skills/zero-base-review/SKILL.md)는 사용자가 부를 때만 실행한다. 되돌리기 어려운 행위(대외비 노출, 머지, 릴리즈)를 막는 차단은 검증 단계가 아니라 안전장치이므로 그대로 유지한다.

## 다이어그램

| 용도 | 도구 |
|------|------|
| 플로우, 시퀀스 | Mermaid |
| 구조도, ERD | `<이름>.drawio.svg` 파일 하나. 그림이 곧 편집 원본이다 ([ADR-0063](docs/adr/0063-structure-diagrams-are-drawio-svg.md)). |
| 클래스 등 그 밖의 상세 | PlantUML + SVG. `example.puml` → `example.svg` 필수 생성 |

구조를 그릴 때는 **어느 레벨인지 먼저 정한다.** 레벨 선택·정지 조건·다이어그램 자립 조건은 [config/style-rules/extensions/architecture.md](config/style-rules/extensions/architecture.md) 가 정본이다.

렌더 결과를 확인하지 않은 다이어그램은 넘기지 않는다. 선이 상자를 관통하거나 라벨이 겹치는 결함은 소스에서 보이지 않는다.

아스키 그림은 한글 뒤 자리에 맞춰 정렬하지 않는다. GitHub 렌더에서 한글 폭이 영문 칸에 맞지 않아, 공백으로 맞춘 분기 · 열이 어긋난다. 분기와 열은 공백만 앞선 자리에서 시작한다.

## 커밋 컨벤션

`/flow` 의 commit 단계에서 커밋 컨벤션이 자동 적용됩니다.

## 워크트리 분기

분기 판단:
- 이슈 작업 → 워크트리가 기본. 단일 PR · 단일 레포여도 같다. 직접 체크아웃은 사용자가 지시할 때만 한다.
- 같은 레포의 여러 PR 병렬 검토 → `scripts/worktree-create.sh`
- 단발 isolation (실험·임시 빌드) → `Agent` 도구 isolation
- 판정을 남기는 읽기 전용 분석 → fetch 뒤 원격 기준 브랜치의 detached 워크트리 ([docs/worktree.md](docs/worktree.md) 「적용 범위」)

스크립트 사용법, state 파일 포맷, 경로 컨벤션은 [docs/worktree.md](docs/worktree.md) 참조.

---

## 이 프로젝트 (claude-ops-agent)

원하는 것은 개발자에게 있고, AI가 그것을 구체화해 조언하며 실행과 검토까지 하되 결정은 개발자가 합니다.

결정은 기록으로 남아 AI가 따르는 기준이 되고, AI의 작업물은 그 기록과 테스트에 대조해 바로잡습니다.

### 버전 관리

[Semantic Versioning](https://semver.org/) 기준.

**변경은 `Unreleased` 에 쌓고, PR 이 머지되면 워크플로가 바로 릴리즈를 끊는다.** PR 안에서는 버전을 올리지 않는다. 병행 세션끼리 같은 번호가 부딪히기 때문이다. 릴리즈를 미루면 머지됐지만 릴리즈 전인 규칙이 설치본에 없어, 다른 세션이 이전 규칙으로 작업한다 (#870). 버전은 `bump-version.sh next` 가 Unreleased 로 정한다. MAJOR 는 브레이킹 체인지, MINOR 는 기능 추가, PATCH 는 버그 픽스 · 기능 개선이다(SemVer). 판별은 체인지로그 분류로 한다: `**BREAKING**` 표시 → MAJOR, Added · Deprecated → MINOR, 그 밖 → PATCH ([ADR-0040](docs/adr/0040-human-designs-and-decides-ai-ships-fast.md)).

체인지로그는 [Keep a Changelog 1.1.0](https://keepachangelog.com/ko/1.1.0/) 을 따른다. 그 규격이 `Unreleased` 를 권하는 근거는 릴리즈 시점의 작성 부담 제거, 다음 버전 예고, 몰아 쓰지 않기, 워크플로 편입 넷이다.

항목은 사용자에게 보이는 영향이 있을 때만 적는다. `refactor` 와 `chore` 는 기본 제외이고, 영향이 있으면 카테고리를 직접 지정해 넣는다. `docs` 는 통과다. 이 레포는 규칙 문서 자체가 제품이다.

**이 레포의 커밋 타입 선언**: `feat`, `fix`, `docs`, `refactor`, `chore`, `ci`

기본값에서 `build`(빌드 단계 없음), `style`·`test`·`perf`(이력 0건)를 제외한 목록이다. `init`, `release`, `usage` 는 쓰지 않는다.

`scripts/bump-version.sh` 가 두 서브커맨드로 나뉜다.

```bash
./scripts/bump-version.sh add "<changelog_entry>" [category]   # 작업 때마다
./scripts/bump-version.sh next                                 # 다음 버전 출력 (워크플로)
./scripts/bump-version.sh release <version>                    # 머지 직후 워크플로가 실행
```

`release` 가 갱신하는 4곳이다. 수동 편집하면 어긋나 캐시 경로 해석이 깨진다.

- `VERSION`
- `CHANGELOG.md`
- `.claude-plugin/plugin.json` → `version`
- `.claude-plugin/marketplace.json` → `plugins[0].version`

`category` 를 생략하면 타입 접두에서 유도하고 본문에서 그 접두를 걷는다. 분류 헤딩이 이미 접두의 역할을 하기 때문이다.

### 산출물 특성

테스트는 빈 디렉토리에 설치해서 검증한다. 빌드 단계는 없다. 예외는 Nook 앱이다(릴리즈가 빌드해 올린다, ADR-0057).

### Git Flow (이 레포)

```
main ────────────────●─────
       \            /
        feature/12 ─
```

- `develop` 브랜치 없음 (소규모 도구 레포)
- PR 타겟: `main` 직접
- 이슈 플로우 동일 적용: `/flow` 단일 진입 (issue → spec → 구현 → commit → pr)

반영 경로: 고치는 일은 워크트리에서만 한다. 세션 묶음 브랜치(`gh-issue.sh start <번호> --worktree`)에서 고치고 `bump-version.sh add` 와 함께 이슈마다 What · Why 커밋을 남긴다(각 60자 이내, How 는 선택). PR → 웹 머지 → 릴리즈 워크플로(`.github/workflows/release.yml`)가 반영 시점이다. main 워킹 카피는 모든 세션이 싣는 실행 · 동기화 자리라 편집 · 커밋하지 않고, 훅이 막는다(`.ops-agent/worktree-only`). main 직접 push 는 하지 않는다. 릴리즈 PR 은 만들지 않는다 ([ADR-0060](docs/adr/0060-edit-in-worktree-reflect-at-merge.md), ADR-0055 결정 5 대체).

**사람의 판단 자리는 세션마다 둘이다** ([ADR-0040](docs/adr/0040-human-designs-and-decides-ai-ships-fast.md)). 세션에서 처리할 이슈 목록(열린 이슈 중 고른 것 + 이번 세션에서 나온 갭)을 한 번 제시하고 착수 승인을 받는다. 승인 뒤에는 이슈마다 진행을 묻지 않는다. 머지 직전 보고는 「대신 정한 것」(사람에게 묻지 않고 AI 가 고른 설계 · 낱말 · 범위) 목록으로 한다. 묻지 않고 고르는 범위는 되돌릴 수 있는 결정이다. 되돌릴 수 없는 행위 · 공개 표면 · 원칙 · ADR 신설과 번복 · 레포 경계 · 보안은 사람이 판단한다 (ADR-0040 결정 7). 사람이 이슈 하나를 반려하면 그 커밋을 묶음에서 제외한다.

머지된 이슈 커밋을 롤백할 때는 `./scripts/revert-issue.sh <커밋> <이슈번호>` 를 쓴다. 방향을 거부했거나 오작동이 지금도 퍼질 때 쓰고, 이후 변경과 내용이 부딪히면 스크립트가 멈추므로 롤포워드로 고친다. 받아들인 방향 안의 결함은 롤포워드로 고친다.

로컬 `gh pr merge` 를 쓸 때는 `./scripts/pre-merge-check.sh <브랜치> main` 을 앞에 물린다. 브랜치가 타겟보다 오래된 베이스 위에 있으면 머지가 버전을 뒤로 밀어낸다. 검출 시 종료 코드 1 이라 `&&` 체인이 멈춘다. 한시 권한 대상 행위를 다른 명령과 한 블록에 두면 훅이 차단한다 (ADR 0011).

머지 직전에는 `scripts/final-check.sh <PR번호> --notes <파일>` 의 통과 기록이 있어야 한다. 없으면 훅이 `gh pr merge` 를 막는다 (#612, [docs/action-gate.md](docs/action-gate.md) 「최종 점검 통과 기록」). 이 레포는 사상 유형이라 병합은 사람이 웹에서 하고, 어시스턴트는 상황 보고에 통과 기록 경로를 첨부한다 (ADR-0028 · ADR-0029).

머지 후 `./scripts/post-merge-sync.sh` 로 로컬을 맞춘다. 워킹 카피로 실행 중이면 워킹 카피를 머지 결과로 맞춘다. 원격 마켓플레이스 설치면 릴리즈 잡 대기 + 마켓플레이스 update + 활성 세션 경로 복원이다. 실행은 어시스턴트가 한다. 실행 자리는 flow 머지 후 정리 단계다 (`skills/flow/SKILL.md` 「머지 안전장치」).

한 세션에서 잡은 이슈는 몇 개든 PR 하나로 묶는다. 이슈마다 커밋 하나를 두고 커밋 제목에 이슈 번호를 적는다. 막힌 이슈는 묶음에서 제외하고 열어 둔다. 실패는 롤포워드로 고친다 ([ADR-0039](docs/adr/0039-session-bundle-one-commit-per-issue.md) · [ADR-0038](docs/adr/0038-one-purpose-one-pr-roll-forward.md)).

### 수정 플로우

이 레포의 수정은 매번 같은 검증을 요구한다. 이슈를 올리기 전과 최종 컨펌을 요청하기 전, 두 자리에서 멈춘다.

**이슈 전에 갭인지 확인한다.** 보완이 필요해 보여도 바로 올리지 않는다.

| 확인 | 판정 |
|------|------|
| 기존 규칙 · 가이드 · 훅이 이미 그 자리를 맡는가 (`grep` 로 skills · docs · scripts 를 본다) | 있으면 플러그인 갭이 아니다. 동작하지 않은 원인이 「없음」인지 「안 읽힘」인지 구분한다. 안 읽힘이면 읽는 단계를 고치는 이슈다 |
| 소비 레포의 문서(README · CLAUDE.md)에 규칙이 있는가 | 있으면 레포 규칙이고 플러그인이 할 일은 그 문서를 여는 단계뿐이다 |
| 같은 주제의 과거 지시 · 결정이 있는가 ([ADR-0027](docs/adr/0027-instructions-are-checked-against-records.md)) | 보강에서 이슈 `## Why` 의 「기존 기록」 줄에 적는다. 있으면 이전 · 지금 · 바뀐 점, 없으면 「없음 · 찾은 자리」. 바뀐 것이 없으면 과거 지시를 따른다 (ADR-0055). |
| ADR 로 남길 결정인가 | 기존 결정을 뒤집거나 기각한 대안을 남겨야 할 때만 ADR 이다. 그 밖의 지시는 다스리는 문서에 한 줄로 남긴다. 새 ADR 은 「다시 열 조건」 절(관측값과 임계)을 반드시 두고, 기존 ADR 을 대체하면 그 ADR 의 다시 열 조건 중 충족된 것을 인용한다 ([ADR-0040](docs/adr/0040-human-designs-and-decides-ai-ships-fast.md) 결정 6). |
| 같은 자리가 두 번 이상 나왔는가 | 한 번이면 사례로 기록하고 이슈는 올리지 않는다 (전문가 추가와 같은 기준). 기록 자리는 [사례 기록 이슈 #1042](https://github.com/idean3885/claude-ops-agent/issues/1042) 의 댓글 한 줄이다(무엇이 · 어디서 · 기존 규칙이 왜 못 막았나). 같은 자리의 댓글이 둘이 되면 이슈로 올리고 두 댓글을 근거로 단다 ([ADR-0040](docs/adr/0040-human-designs-and-decides-ai-ships-fast.md)). |
| 고칠 층이 맞는가 ([ADR-0004](docs/adr/0004-fix-altitude.md)) | 사상 → 집행 → 개별. 개별 수정으로 끝날 것을 집행 장치로 올리지 않는다 |

**최종 컨펌 전에 다시 검사한다.** 구현하고 보면 처음 판단과 어긋나는 것이 생긴다.

| 확인 | 판정 |
|------|------|
| 맞는가 | 이슈의 What 과 diff 가 같은가. 관심사가 둘이면 뗀다 |
| 제대로인가 | 자체 점검은 작성자의 사례로 만든 것이라 사각지대를 못 본다. 입력을 받는 코드는 입력 계약(도구 문서 · 문법)에서 반례를 찾는다. 훅이면 모든 호출 경로의 비용(IO · 시간)을 봤는가. 발동 조건이 레포 모양으로 가둬졌는가 |
| 과한가 | 도구 특화 · 니치인가. 더 작은 층(가이드 한 줄)으로 되는가. 모든 작업에 단계를 더하는가 |
| 문서가 따라왔는가 | CLAUDE.md 체크리스트 · usage 표 · hooks-config · README 가 같은 것을 말하는가 |

여기까지 돌린 뒤에 컨펌을 요청한다. 컨펌 요청 뒤에 결함 · 과함이 나오면 그 검사가 비어 있었던 것이므로 위 표에 줄을 더한다.

### 변경 시 검증 체크리스트

- [ ] **`Unreleased` 적립**: `bump-version.sh add` 로 항목을 쌓았는지 확인. PR 에서 버전은 올리지 않는다
- [ ] 스킬 파일 존재 확인 (`skills/` 전체 + `skills/flow/guides/`)
- [ ] 다이어그램 확인. README 는 아스키 플로우만 쓴다 (mermaid 0장). `docs/usage.md` 의 mermaid 1장은 렌더 확인
- [ ] **`config/style-rules/` 를 고쳤으면 절 번호와 배치 순서가 맞는지 확인** (규칙을 번호로 참조하므로 순서가 어긋나면 새 규칙을 넣을 자리가 정해지지 않는다)
  ```bash
  python3 -c "
  import re,glob,io
  from collections import defaultdict
  for p in sorted(glob.glob('config/style-rules/**/*.md',recursive=True)):
      g=defaultdict(list)
      for l in io.open(p,encoding='utf-8'):
          m=re.match(r'^#{2,3} ([A-Z]{1,3})[-]?(\\d+)[\\.\\s]', l)
          if m: g[m.group(1)].append(int(m.group(2)))
      for k,v in g.items():
          if v!=sorted(v): print(p,k,v)
  "
  ```
- [ ] **`scripts/pre-tool-use.mjs` · `scripts/forbidden-words.mjs`(금지 표현 가드의 대조. `selftest-forbidden-surface.mjs` 가 검사) · `scripts/session-start.mjs`(경로 요약) · `scripts/gh-issue.sh` · `scripts/what-fingerprint.sh`(시작 어댑터 · 최종 점검이 같이 쓰는 What 지문) · `scripts/final-check.sh` · `scripts/issue-body-rules.mjs` · `scripts/repo-allowlist-rules.mjs` · `scripts/access-targets-rules.mjs` · `scripts/action-gate-allow.sh` · `scripts/action-gate-prompt.mjs` · `scripts/git-guard-rules.mjs` 를 고쳤으면 자체 점검을 실행한다.** 차단은 발동할 때만 존재가 드러나므로 무력화되면 신호가 없다.
  ```bash
  node scripts/selftest-action-gate.mjs
  node scripts/selftest-issue-adapter.mjs
  node scripts/selftest-build-guard.mjs
  node scripts/selftest-flow-entry.mjs
  node scripts/selftest-forbidden-surface.mjs
  node scripts/selftest-confidential-commit.mjs
  node scripts/selftest-skill-use.mjs
  node scripts/selftest-repo-allowlist.mjs
  node scripts/selftest-access-targets.mjs
  node scripts/selftest-action-gate-prompt.mjs
  node scripts/selftest-git-guard-rules.mjs
  node scripts/selftest-gate-wait.mjs
  ```
- [ ] **`scripts/worktree-only-rules.mjs` 를 고쳤으면 자체 점검을 실행한다.** 차단은 발동할 때만 드러나, 무너지면 main 워킹 카피에 다른 세션의 작업이 다시 섞여도 신호가 없다.
  ```bash
  node scripts/selftest-worktree-only.mjs
  ```
- [ ] **`scripts/devtools-page-rules.mjs` 를 고쳤으면 자체 점검을 실행한다.** 차단은 발동할 때만 드러나, 무너지면 격리 컨텍스트로 창이 다시 늘거나 허용 밖 주소가 열려 빈 창이 남아도 신호가 없다.
  ```bash
  node scripts/selftest-devtools-page.mjs
  ```
- [ ] **`scripts/han-intrusion.mjs` 를 고쳤으면 자체 점검을 실행한다.** 섞임 판정이 무너지면 한자로 바뀐 글자가 신호 없이 트래커 · 커밋 · PR 로 나간다.
  ```bash
  python3 scripts/selftest-han-intrusion.py
  node scripts/selftest-issue-adapter.mjs
  node scripts/selftest-action-gate.mjs
  ```
- [ ] **`skills/flow/SKILL.md` 상태 표나 `skills/flow/guides/` 의 절 제목을 고쳤으면 자체 점검을 실행한다.** 상태 표가 없는 절을 가리켜도 단계에 들어가기 전까지 신호가 없다.
  ```bash
  node scripts/selftest-flow-routes.mjs
  ```
- [ ] **세션 시작 트리거 표에 실리는 스킬(flow · setup · backlog-refinement)의 트리거(description)를 고쳤으면 PR 단계 트리거 점검을 실행한다.** 「리뷰 요청」이 트리거로 돌아오면 사람이 할 행위를 어시스턴트가 받는다.
  ```bash
  node scripts/selftest-pr-stage-triggers.mjs
  ```
- [ ] **`scripts/changelog.py` 를 고쳤으면 자체 점검을 실행한다.** 버전 선택이나 다시 쌓은 항목 되돌리기가 무너지면 릴리즈 번호 · 노트가 조용히 어긋난다.
  ```bash
  python3 scripts/selftest-changelog-next.py
  python3 scripts/selftest-changelog-requeue.py
  ```
- [ ] **`config/style-rules/metrics/tells_count.py` 를 고쳤으면 자체 점검을 실행한다.** 진단 앵커는 탐지가 무너져도 0 을 내며 조용히 통과한다.
  ```bash
  python3 scripts/selftest-tells-count.py
  ```
- [ ] **`config/style-rules/metrics/readability_count.py` 를 고쳤으면 자체 점검을 실행한다.** 물결표 취소선은 렌더해야 보이는 결함이라 검출이 무너져도 신호가 없다. 글 판정 가드와 이슈 어댑터가 이 카운터로 본문 · 이슈 제목을 막으므로, 검출이 무너지면 서술어 불릿 · 머리말 불릿이 신호 없이 트래커로 전송된다.
  ```bash
  python3 scripts/selftest-readability-count.py
  node scripts/selftest-action-gate.mjs
  node scripts/selftest-issue-adapter.mjs
  ```
- [ ] **`config/style-rules/forbidden-words.json` 을 고쳤으면 자체 점검을 실행한다.** 패턴을 좁히면 정탐이 함께 빠져도 신호가 없다.
  ```bash
  python3 scripts/selftest-forbidden-words.py
  ```
- [ ] **`scripts/terms.py` · `config/style-rules/base/terms.md` 를 고쳤으면 자체 점검을 실행한다.** 예문 검사가 무너지면 문장 시험 없는 항목이 등재되고, 정답률 집계가 무너지면 익히지 않은 항목이 제거 후보로 나온다. 「검출」 칸은 응답 검사 훅이 읽으므로 금지 표현 점검도 함께 돌린다.
  ```bash
  python3 scripts/selftest-terms.py
  python3 scripts/selftest-forbidden-words.py
  ```
- [ ] **`hooks/session-wrap-prompt.sh` 를 고쳤으면 자체 점검을 실행한다.** 발동 조건이 넓어지면 마무리 신호가 아닌 턴에 마무리 절차가 끼어들고, 좁아지면 마무리 신호를 놓쳐도 신호가 없다.
  ```bash
  bash scripts/selftest-session-wrap-prompt.sh
  ```
- [ ] **`hooks/autonomy-prompt.sh` 를 고쳤으면 자체 점검을 실행한다.** 발동 조건이 넓어지면 위임이 아닌 턴에 절차가 끼어들고, 지표의 세션 식별자가 빠지면 발동한 세션의 기록과 이을 수 없는데도 알려 주는 신호가 없다.
  ```bash
  bash scripts/selftest-autonomy-prompt.sh
  ```
- [ ] **`scripts/worktree-cleanup.sh` 를 고쳤으면 자체 점검을 실행한다.** 정리는 백업 없이 지우므로 지우지 말아야 할 것을 지우는 결함은 실행 뒤에야 드러난다.
  ```bash
  bash scripts/selftest-worktree-cleanup.sh
  ```
- [ ] **`scripts/experiment-repo-create.sh` 를 고쳤으면 자체 점검을 실행한다.** 머지 뒤 head 브랜치 자동 삭제가 빠져도 레포는 만들어져, 머지된 브랜치가 쌓이기 전까지 신호가 없다.
  ```bash
  bash scripts/selftest-experiment-repo-create.sh
  ```
- [ ] **`skills/whiteboard/open.sh` 를 고쳤으면 자체 점검을 실행한다.** Orca 분기는 Orca 안에서만 돌아, 무너지면 판이 두 브라우저에 열리거나 탭이 쌓여도 신호가 없다.
  ```bash
  bash scripts/selftest-whiteboard-open.sh
  ```
- [ ] **`scripts/devtools-allow.py` 를 고쳤으면 자체 점검을 실행한다.** 등록을 지웠다 다시 넣으므로, 다시 넣기가 실패했을 때 복원이 무너지면 DevTools MCP 등록이 사라진다.
  ```bash
  python3 scripts/selftest-devtools-allow.py
  ```
- [ ] **`skills/dbgate/lib/connections.js` 를 고쳤으면 자체 점검을 실행한다.** 비밀번호를 다른 계정에 넣거나 지운 접속을 되살리는 결함은 접속이 실패하기 전까지 드러나지 않는다.
  ```bash
  node scripts/selftest-dbgate.mjs
  ```
- [ ] **`skills/port-forward/bin/port-forward` 를 고쳤으면 자체 점검을 실행한다.** 포트 배정 검사가 무너지면 DbGate 포트와 겹치거나 다른 프로세스의 포트에 포워딩을 띄워도, 접속이 엉뚱한 곳으로 가기 전까지 신호가 없다.
  ```bash
  python3 scripts/selftest-port-forward.py
  ```
- [ ] **`skills/db-query/guard.js` 를 고쳤으면 자체 점검을 실행한다.** 가드는 거절할 때만 드러나므로 무너지면 무거운 조회 · 쓰기 · 개인정보가 신호 없이 통과한다.
  ```bash
  node scripts/selftest-db-query.mjs
  ```
- [ ] **`skills/transcribe/cleanup.py` 를 고쳤으면 자체 점검을 실행한다.** 교정은 한 번에 끝내므로 치환이 무너지면 틀린 정리본이 그대로 굳는다.
  ```bash
  python3 scripts/selftest-transcribe-cleanup.py
  ```
- [ ] **`scripts/backlog-log.py` 를 고쳤으면 자체 점검을 실행한다.** 값 검사가 무너지면 처리 수가 정리 전 수를 넘는 줄이 쌓여 줄어든 비율이 틀린다.
  ```bash
  python3 scripts/selftest-backlog-log.py
  ```
- [ ] **`scripts/expert-format-check.mjs` 를 고쳤으면 자체 점검을 실행한다.** 전문가 반환의 표 형식 검사는 걸릴 때만 드러나, 판정이 무너지면 원천의 말을 건너뛴 낱말 판정과 요구사항을 채우지 못한 추천이 신호 없이 통과한다.
  ```bash
  node scripts/selftest-expert-format.mjs
  ```
- [ ] **`scripts/cluster-scope-check.py` 를 고쳤으면 자체 점검을 실행한다.** 검출이 무너지면 「네임스페이스 밖 자원 없음」이 신호 없이 나가고, 운영 클러스터 설치에서야 충돌이 드러난다.
  ```bash
  python3 scripts/selftest-cluster-scope-check.py
  ```
- [ ] **`apps/nook/` 를 고쳤으면 바뀐 점을 쌓고(`bash apps/nook/scripts/bump.sh add <patch|minor|major> <nook|secrets|capture|monitor> <feat|fix> <이슈번호> "한 줄"`) 자체 점검을 실행한다.** 앱 버전은 PR 에서 올리지 않는다. 머지 직후 릴리즈 워크플로가 한 번 올린다. 앱은 릴리즈에서 한 번만 빌드하고 PR 에서는 빌드하지 않는다. 공개한 앱은 바꿀 수 없으므로 Nook 변경은 PR 하나에 모으고, 릴리즈를 설치해 확인한 뒤 결함은 새 버전으로 고친다. 절차는 [「릴리즈와 확인」](apps/nook/docs/development.md#릴리즈와-확인)이다 (ADR-0057 개정, #1560). 서명이 하드닝 런타임을 잃거나 값이 로그 · 클립보드로 새도 앱은 그대로 동작해 신호가 없다.
  ```bash
  bash scripts/selftest-nook.sh
  ```
- [ ] **`scripts/retry-no-runner.sh` 를 고쳤으면 자체 점검을 실행한다.** 판정이 넓어지면 실제 빌드 실패가 되풀이 실행되고, 좁아지면 러너를 받지 못한 릴리즈가 신호 없이 멈춘다.
  ```bash
  bash scripts/selftest-retry-no-runner.sh
  ```
- [ ] CLAUDE.md 템플릿 부분과 프로젝트 부분 구분 유지
- [ ] 적용 사례 레포에서 스킬이 정상 동작하는지 확인

### 웹 리뷰 범위

머지 전에 변경분을 전수로 읽지 않는다. 레포가 커지면서 규칙 문구 교정이나 용어 통일처럼 기계가 판정한 변경까지 사람이 한 줄씩 읽게 됐고, 그렇게 읽는 눈은 정작 봐야 할 곳에서 이미 지쳐 있다.

읽어야 잡히는 것만 사람이 본다.

| 보는 것 | 이유 |
|---|---|
| `README.md` | 레포의 정체와 진입점. 문구 하나가 첫인상을 정한다 |
| `docs/adr/` 와 `docs/` 의 설계 문서 | 결정과 근거가 담긴다. 뒤집는 비용이 크다 |
| `CLAUDE.md` | 작업 규칙의 정본 |

나머지는 기계가 본다. 스킬 문구 교정·규칙 문서 표현·스크립트 주석이 여기 해당한다.

| 대신 보는 것 | 대상 |
|---|---|
| 위 체크리스트의 자체 점검 | 절 번호 순서 · 버전 4곳 동기 · 차단 판정 |
| 표현 가드 hook | 금지 표현 · AI 티 |
| `pre-merge-check.sh` | 버전 역행 · CHANGELOG 헤더 중복 |

범위 밖에서 사고가 나면 범위를 넓히지 말고 **그것을 잡는 검사를 만든다.** 넓히면 다시 전수로 되돌아간다.

### 플러그인 경량화 정책

플러그인 고도화에 따라 컨텍스트는 자연히 증가한다. 토큰을 아끼면 하나의 세션에서 더 많은 작업을 처리할 수 있으므로, **정확도를 최우선으로 하되 경량화를 추구한다.**

#### 원칙

| 순위 | 원칙 | 설명 |
|------|------|------|
| 1 | **정확도 우선** | 수정된 결과물 기준으로 정확도가 최우선 |
| 2 | **이슈 플로우** | 경량화 작업도 이슈 플로우로 진행 |
| 3 | **필요한 것만 활성화** | 프로젝트에 불필요한 플러그인은 비활성화 |
| 4 | **위임 상한** | 서브 에이전트는 값을 할 때만. 기본은 직접 처리 |

플러그인 활성화 기준, 컨텍스트 예산 의식, 작업 강도(effort) 로 토큰을 조절하는 방법은 [docs/effort-policy.md](docs/effort-policy.md) 참조.

#### 서브 에이전트 위임 상한

아래 표는 **절감 모드** 기준이다. 기본값은 직접 처리이고 위임은 값을 할 때만 한다. 풀 모드에서 달라지는 것과 모드를 고르는 조건은 [docs/effort-policy.md](docs/effort-policy.md) 「작업 모드」 에 있다.

| 상황 | 판단 |
|------|------|
| 몇 번의 도구 호출로 끝나는 일 | 직접 처리 |
| 하나로 되는 일 | 하나만. 여럿 띄우지 않는다 |
| 넓은 다중 파일 조사 등 실제로 독립적이고 규모 있는 작업 | 위임 |

위임할 때는 결과 요약만 메인 컨텍스트에 반영한다.

`agents/infra-experiment-operator.md` 의 "결과가 사용자에게 보이지 않으니 호출자가 즉시 전달한다" 안내는 하네스 동작 사실이므로 유지한다.

### 스킬 변경 규칙

스킬 파일은 이 레포의 **제품**입니다.

- 스킬 변경 시 적용 사례 레포에도 동기화
- 범용성 유지: 특정 프로젝트에 종속되는 내용 금지
