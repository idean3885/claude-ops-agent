---
name: port-forward
description: 클러스터 안의 관리 화면(웹 UI)을 kubectl 서비스 포워딩으로 고정 로컬 포트 · 서비스 · 사이트별 *.localhost 주소에 연다. 포트는 목록에서 정해지고 DbGate 포트와 겹치면 띄우지 않는다. 로그인 암호는 화면에 내지 않고 클립보드로 옮긴다. 트리거 "포워딩", "포트 포워딩", "관리 화면 열어", "아르고 띄워", "port-forward".
---

# 포워딩

접근 원칙은 [작업 원칙](../../docs/working-principles.md) 「관리 화면 접근은 신원 인증으로 허가한다」다. 이 스킬은 그 원칙의 1인 규모 구현이다. 클러스터 API 서버가 사용자 자격으로 신원을 확인하고 RBAC 로 허가해야 포워딩이 열린다. 그래서 관리 화면을 외부 IP 에 열지 않고도 닿는다. 사이트는 관리 화면이 있는 클러스터 하나이고(목록의 `sites`), 서비스는 관리 화면 종류다(목록의 `services`).

```
port-forward up <사이트> <서비스>
  │ 1. 포트 배정 검사: 중복 · 서비스 포트 구간 겹침 · DbGate 포트
  │ 2. 포트를 다른 프로세스가 쓰면 멈춤
  │ 3. kubectl port-forward svc/<서비스> (127.0.0.1 에만)
  ▼
https://<서비스>.<사이트>.localhost:<포트>
```

## 정해 둔 것

| 항목 | 값 | 이유 |
|------|----|------|
| 포트 | 서비스 시작 번호 + 사이트 순번 | 매번 같아야 북마크 · 암호 항목이 유지된다 |
| 주소 | `<서비스>.<사이트>.localhost` | 브라우저 쿠키는 포트를 구분하지 않는다. 같은 localhost 면 두 관리 화면의 로그인이 서로를 끊는다. `*.localhost` 는 RFC 6761 예약 이름이라 hosts 수정 없이 루프백으로 풀린다 |
| 포워딩 대상 | 서비스(`svc/`) | 파드 이름은 재시작 · 교체에 바뀐다 |
| 열린 주소 | 127.0.0.1 만 | 같은 네트워크의 다른 기기가 닿지 않는다 |
| 암호 | 화면에 내지 않고 클립보드로만 | 값이 대화 기록에 남지 않는다 |

## 명령

설치는 실행 파일을 PATH 에 연결하는 것뿐이다.

```bash
ln -sf ~/.claude/ops-agent/current/skills/port-forward/bin/port-forward ~/.local/bin/port-forward
```

| 요청 | 하는 일 | 누가 |
|------|---------|------|
| 「<사이트> <서비스> 띄워」 | `port-forward up <사이트> <서비스>` → 주소를 전한다 | AI |
| 끄기 | `port-forward down` (전부) · `port-forward down <사이트> <서비스>` | AI |
| 떠 있는 것 | `port-forward status` | AI |
| 목록 추가 | 목록을 고친 뒤 `port-forward check` | AI. 값은 사람이 준 것과 소비 환경의 원천에서만 |
| 암호 앱 등록 | `port-forward copy <사이트> <서비스>` → 상단 바 암호 앱 「항목 등록…」에 붙여넣기 | AI 가 복사, 사람이 붙여넣기 |

포워딩 명령은 [접근 대상 허용 목록](../../docs/action-gate.md)의 판정을 받는다. 클러스터가 목록에 없으면 막히고, 등록은 사람이 한다.

https 서비스는 인증서가 클러스터 내부용이라 브라우저 경고가 뜨고 curl 은 `-k` 가 필요하다.

## 목록

자리는 `~/.claude/ops-agent/port-forward/targets.json` 이다(`PORT_FORWARD_TARGETS` 로 바꾼다). 사이트 이름 · 컨텍스트는 그 조직의 자산이므로 이 레포에 두지 않고, 소비 환경이 자기 저장소의 파일을 이 자리에 연결한다.

```json
{
  "sites": {
    "<사이트>": { "index": 0, "kube": ["--context", "<컨텍스트>"] }
  },
  "services": {
    "argocd": {
      "namespace": "argocd", "service": "argocd-server", "remotePort": 443, "scheme": "https",
      "basePort": 18440,
      "userCommand": "<아이디를 출력하는 명령>", "passwordCommand": "<암호를 출력하는 명령>"
    }
  }
}
```

| 칸 | 뜻 |
|----|----|
| `sites.<이름>.index` | 사이트 순번. 사이트끼리 겹치지 않는다 |
| `sites.<이름>.kube` | kubectl 앞에 붙일 인자(`--kubeconfig` · `--context`) |
| `services.<이름>.basePort` | 서비스 시작 번호. 서비스끼리 사이트 수만큼의 구간이 겹치지 않게 10 단위로 잡는다 |
| `userCommand` · `passwordCommand` | 아이디 · 암호를 출력하는 셸 명령. `{site}` 와 사이트 칸(`{index}` · 소비 환경이 더한 칸)을 넣을 수 있다. 소비 환경의 비밀값 저장소를 잇는 자리로, DbGate 접속 목록과 같은 방식이다 |

DbGate 와 겹치는지는 DbGate 접속 목록(`DBGATE_CONNECTIONS`)과 서버 포트(`DBGATE_PORT`)로 본다.

## 소비 환경이 채우는 것

| 자리 | 이유 |
|------|------|
| 목록의 사이트 · 컨텍스트 · 서비스 | 접속 대상은 그 조직의 자산이다 |
| `userCommand` · `passwordCommand` 가 부르는 저장소 | 비밀값 저장 방식은 환경마다 다르다 |
| 저장소에 값을 넣는 일 | 사람이 입력 창으로 넣는다. 값은 AI 를 거치지 않는다 |
