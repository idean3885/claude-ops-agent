---
name: menubar-passwords
description: 상단 바 암호 앱(MenubarPasswords)의 설치 · 실측을 실행하고 폐기를 안내한다. 사람은 macOS 대화상자 · 손쉬운 사용 토글 · 단축키만 맡는다. 트리거 "암호 앱 설치", "상단 바 암호", "menubar passwords".
trigger: ["암호 앱 설치", "상단 바 암호", "menubar passwords"]
requires:
  - kind: command
    name: swiftc
    check: command -v swiftc
    install: xcode-select --install
    why: 설치 단계의 앱 빌드
  - kind: command
    name: codesign
    check: command -v codesign
    install: xcode-select --install
    why: 설치 단계의 하드닝 런타임 서명
  - kind: command
    name: openssl
    check: command -v openssl
    install: brew install openssl
    why: 자체 서명 인증서 생성
---

# 상단 바 암호 앱

웹 로그인 암호를 단축키로 앞 앱에 타이핑하는 macOS 앱이다. 설계는 [ADR-0051](../../docs/adr/0051-menu-bar-app-alone-reads-login-cache.md), 절차 원문은 [앱 README](../../apps/menubar-passwords/README.md) 다.

진입하기 전에 `requires:` 를 확인한다. 미충족이면 [`bootstrap`](../bootstrap/SKILL.md) 의 미충족 보고를 내고 멈춘다.

## 사람이 하는 일

설치와 실측은 어시스턴트가 스크립트를 실행한다. 사람은 macOS 가 요구하는 대화상자 · 토글 · 단축키에만 답한다. 실행 전에 그 자리를 한 줄로 알린다.

| 단계 | 어시스턴트 | 사람 |
|------|------------|------|
| 설치 · 업데이트 | `scripts/install.sh` 를 실행한다. 인증서가 없으면 이 안에서 만든다. | 최초 1회: 인증서 신뢰 대화상자에 맥 로그인 암호, 손쉬운 사용에서 MenubarPasswords 토글. 업데이트는 없다. |
| 실측 | `scripts/measure.sh` 를 실행하고 결과 표를 이슈에 남긴다. | 확인 대화상자마다 「거부」, 실측 2 에서 단축키 한 번. |
| 폐기 | README 「폐기」를 건넨다. | 항목 · 앱 · 인증서를 지운다. |

스크립트 경로는 `apps/menubar-passwords/` 아래다.

## 맡는 범위

- 키체인 항목을 읽고 만드는 일은 앱이 한다. 실측의 키체인 명령 비교군은 선택이고, 하려면 사람이 별도 터미널에서 실행한다. 어시스턴트는 그 명령을 실행하지 않는다.
- 설치는 자체 서명 인증서로 한다. 애드혹 서명은 빌드마다 접근 허용과 권한을 초기화한다.
