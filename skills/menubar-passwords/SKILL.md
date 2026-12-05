---
name: menubar-passwords
description: 상단 바 암호 앱(MenubarPasswords)의 설치 · 실측 · 폐기를 안내한다. 인증서 · 키체인 · 권한 단계는 사람이 실행할 명령으로 건넨다. 트리거 "암호 앱 설치", "상단 바 암호", "menubar passwords".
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

키체인 · 인증서 · 권한을 바꾸는 명령은 어시스턴트가 실행하지 않는다. 스크립트가 출력한 명령을 그대로 건네고 사람이 실행한다.

| 단계 | 어시스턴트 | 사람 |
|------|------------|------|
| 인증서 | `scripts/make-cert.sh` 를 실행하라고 건넨다. | 출력된 가져오기 · 신뢰 명령을 실행한다. |
| 설치 | `scripts/install.sh` 를 건넨다. | 실행하고, 앱을 열어 손쉬운 사용 권한 · 로그인 항목을 켠다. |
| 실측 | `scripts/measure.sh` 를 건넨다. | 단계마다 답하고 결과 표를 이슈에 남긴다. |
| 폐기 | README 「폐기」를 건넨다. | 항목 · 앱 · 인증서를 지운다. |

스크립트 경로는 `apps/menubar-passwords/` 아래다.

## 맡는 범위

- 키체인 항목을 읽고 만드는 일은 앱과 사람이 한다. 실측의 키체인 명령 단계도 사람이 별도 터미널에서 실행한다.
- 설치는 자체 서명 인증서로 한다. 애드혹 서명은 빌드마다 접근 허용과 권한을 초기화한다.
