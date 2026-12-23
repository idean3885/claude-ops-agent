# Nook 설계

## 컨테이너 다이어그램

따로 실행되는 단위가 무엇이고 어떻게 통신하는지 보여 줍니다. Secrets · Capture · Monitor 는 설치했을 때만 있습니다.

```mermaid
---
title: 컨테이너 다이어그램 · Nook
---
flowchart LR
  user["👤 사용자<br/>[사람]"]

  subgraph SYS["Nook [소프트웨어 시스템]"]
    shell["Nook<br/>[컨테이너: macOS 앱]<br/>상단 바 · 단축키 · 앱 설치와 제거"]
    jobs["설치 · 업데이트 작업<br/>[컨테이너: launchd 작업]"]
    secrets["Secrets<br/>[컨테이너: macOS 앱]<br/>금고 · 자격 증명 입력"]
    capture["Capture<br/>[컨테이너: macOS 앱]<br/>화면 캡처"]
    monitor["Monitor<br/>[컨테이너: macOS 앱]<br/>점유율 측정"]
  end

  user -->|"상단 바 · 단축키"| shell
  shell -->|"설치 · 제거 · 업데이트 요청"| jobs
  jobs -->|"설치 · 제거"| secrets & capture & monitor
  shell <-->|"화면 띄우기 · 숨기기 신호<br/>⇄ 상태 한 줄"| secrets & capture
  monitor -->|"CPU · 메모리 점유율"| shell

  classDef person fill:#08427b,color:#fff,stroke:#052e56
  classDef cont fill:#438dd5,color:#fff,stroke:#2e6295
  class user person
  class shell,jobs,secrets,capture,monitor cont
```

Nook 은 안에 설치한 앱의 설치 · 실행 · 종료 · 제거를 맡고, 권한은 맡지 않습니다. 제거한 앱의 것이 맥에 남지 않으려면 한 곳이 끝까지 챙겨야 하지만, 권한은 쓰는 앱만 가지면 되기 때문입니다. 그래서 앱은 Nook 의 자식 프로세스가 아니라 각자 따로 실행되어 macOS 권한도 자기 것만 받습니다(#1562). 코드에서는 `Module` 로 부릅니다. 앱마다의 구조는 [Secrets 설계](secrets.md) · [Capture 설계](capture.md) · [Monitor 설계](monitor.md)에 있습니다.

## 앱이 사용자에게 오는 길

빌드는 GitHub 가 하고 서명은 사용자의 맥이 합니다. macOS 권한이 사용자 인증서에 묶여 있어, 같은 인증서로 서명하면 어디서 빌드했든 권한이 이어집니다([ADR-0057](../../../../docs/adr/0057-release-ships-built-nook-app.md)).

1. GitHub 가 릴리즈에 앱과 체크섬을 올립니다. Nook 이 바뀐 릴리즈에서만 새로 빌드하고, 나머지는 앞 릴리즈의 앱을 옮깁니다. PR 에서는 빌드하지 않습니다 (#1560).
2. 설치 · 업데이트 작업이 앱과 체크섬을 받아 원본과 대조합니다. 다르면 멈추고 쓰던 Nook 을 그대로 둡니다.
3. 사용자가 서명 키 확인에서 「허용」하면, 작업이 사용자 인증서로 앱을 서명합니다.
4. 작업이 Nook 을 바꾸고 다시 시작합니다.
5. 다시 시작한 Nook 이 홈 맨 위에 그 버전의 바뀐 점을 띄웁니다. 앱에 넣은 변경 기록의 그 버전 절을 제품(Nook · Secrets · Capture · Monitor)별로, 그 안을 기능 추가 및 개선 · 버그 수정으로 나눠 보이고, 「확인」을 누를 때까지 남습니다. 버전마다 한 번이고, 새로 설치한 맥에서는 띄우지 않습니다 (#1552).

홈의 앱 줄에는 그 앱이 실행 중인 버전이 보입니다. Nook 과 다르면 업데이트가 그 앱을 바꾸지 못한 것이라 경고와 다시 설치 안내를 함께 보입니다 (#1558).

GitHub 가 macOS 러너를 주지 못해 취소된 릴리즈 빌드는 `retry-no-runner.yml` 이 최대 두 번 다시 실행합니다. 실행하다 실패한 빌드와 사람이 취소한 빌드는 그대로 둡니다 (#1558).

## 컴포넌트

TBD
