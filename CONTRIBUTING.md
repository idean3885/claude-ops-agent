# 변경 반영 경로

작업 규칙의 정본은 [CLAUDE.md](CLAUDE.md) 입니다. 여기에는 반영 경로와 명령만 둡니다.

## 경로

이슈 → 워크트리에서 수정 → 체인지로그 적립 → 커밋 → PR → 웹 머지 → 자동 릴리즈 순서입니다. main 직접 push 는 하지 않습니다.

```bash
./scripts/gh-issue.sh start <번호> --worktree          # 이슈에 연결된 브랜치와 워크트리 생성
./scripts/bump-version.sh add "<타입>: <변경 설명> (#<번호>)"  # CHANGELOG 의 Unreleased 에 적립
# 커밋 → 브랜치 push → PR → 웹 머지 → 워크플로가 버전을 정해 릴리즈
./scripts/post-merge-sync.sh                           # 릴리즈를 기다린 뒤 로컬 동기
```

PR 에서는 버전을 올리지 않습니다. 머지 직후 워크플로가 Unreleased 를 보고 다음 버전을 정합니다 ([ADR 0040](docs/adr/0040-human-designs-and-decides-ai-ships-fast.md)).

한 세션에서 처리한 이슈는 PR 하나로 묶고, 이슈마다 커밋 하나를 둡니다 ([ADR 0039](docs/adr/0039-session-bundle-one-commit-per-issue.md)). `/flow` 를 부르면 이슈 생성부터 PR 까지 단계별로 진행합니다.

이슈를 올리기 전에 갭인지 확인하고, 컨펌을 요청하기 전에 다시 검사합니다. 두 자리의 확인 표는 [CLAUDE.md](CLAUDE.md#수정-플로우) 수정 플로우 절에 있습니다.

## 알아둘 것

| 항목 | 정본 |
|------|------|
| 버전 기준, 커밋 타입 선언, 체인지로그 분류 | [CLAUDE.md](CLAUDE.md#버전-관리) 버전 관리 절 |
| 변경 시 검증 체크리스트 | [CLAUDE.md](CLAUDE.md#변경-시-검증-체크리스트) 변경 시 검증 체크리스트 절 |
| 워크트리 분기 판단, state 파일 포맷 | [docs/worktree.md](docs/worktree.md) |
| 스킬 변경 규칙 | [CLAUDE.md](CLAUDE.md#스킬-변경-규칙) 스킬 변경 규칙 절 |
| 체인지로그 적립 형식과 거부 조건 | `./scripts/bump-version.sh --help` |
