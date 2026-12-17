#!/usr/bin/env bash
# install.sh 가 부르는 내부 단계. 자체 서명 코드 서명 인증서를 만들어 로그인 키체인에 넣고 코드 서명 용도로 신뢰한다.
# 이미 유효한 서명 신원이면 아무것도 하지 않는다.
#   bash make-cert.sh [--rotate] [인증서 이름]   기본 "ops-agent local code signing"
#   --rotate  같은 이름의 신원(인증서 · 개인키)을 지우고 새로 만든다. 서명 키 접근 목록을 바꿀 때 쓴다.
# 새 키를 가져오면 표식 파일(~/Library/Application Support/Nook/signing-key-acl-v2)에 신원 이름을 한 줄 남긴다.
# 표식에 이름이 없는 신원 · 인증서가 키체인에 있으면 0.1.x 방식 키로 보고 --rotate 없이는 멈춘다(가져오기 뒤 신뢰 설정에서 멈춘 것 포함).
#             새 인증서라 손쉬운 사용 권한을 다시 켜야 하고, 이전 인증서로 서명한 앱이 만든 항목은 확인을 묻는다.
# 신뢰 설정 단계에서 macOS 가 맥 로그인 암호를 묻는다. 신뢰 설정 없는 자체 서명 인증서로는 codesign 이 서명하지 않아
# 이 단계는 없앨 수 없다 (ADR-0051 「자체 서명 인증서로 서명한다」).
set -euo pipefail

ROTATE=0
if [ "${1:-}" = "--rotate" ]; then ROTATE=1; shift; fi
NAME="${1:-ops-agent local code signing}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
# 지금 방식(서명 키 접근 목록에 codesign 없음)으로 키를 만든 신원 이름 목록. 이름이 없으면 0.1.x 의 키로 보고 멈춘다.
SIGNING_KEY_MARKER="$HOME/Library/Application Support/Nook/signing-key-acl-v2"
command -v openssl >/dev/null || { echo "make-cert.sh: openssl 이 없다." >&2; exit 1; }

identity_valid() { local ids; ids="$(security find-identity -v -p codesigning)"; grep -qF "\"$NAME\"" <<<"$ids"; }
marked() { [ -f "$SIGNING_KEY_MARKER" ] && grep -qxF "$NAME" "$SIGNING_KEY_MARKER"; }
cert_exists() { security find-certificate -c "$NAME" "$LOGIN_KEYCHAIN" >/dev/null 2>&1; }

if [ "$ROTATE" = 1 ]; then
  echo "make-cert.sh: 서명 신원 \"$NAME\" 을 지우고 새로 만든다. macOS 가 확인을 물으면 허용한다."
  while cert_exists; do
    security delete-identity -c "$NAME" "$LOGIN_KEYCHAIN" >/dev/null 2>&1 \
      || security delete-certificate -c "$NAME" "$LOGIN_KEYCHAIN" >/dev/null 2>&1 \
      || { echo "make-cert.sh: 서명 신원 \"$NAME\" 을 지우지 못했다. 키체인 접근에서 지운 뒤 다시 실행한다." >&2; exit 1; }
  done
fi

if cert_exists && ! marked; then
  echo "make-cert.sh: 서명 신원 \"$NAME\" 은 이전 방식(코드 서명 도구가 확인 없이 씀)으로 만든 키다." >&2
  echo "  NOOK_SIGN_ID=\"$NAME\" bash $(cd "$(dirname "$0")" && pwd)/install.sh --rotate-cert 로 바꾼다." >&2
  exit 1
fi

if identity_valid; then
  echo "make-cert.sh: 서명 신원 \"$NAME\" 이 이미 있다. 건너뛴다."
  exit 0
fi

umask 077
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
KEY="$DIR/signing-key.pem"
CERT="$DIR/signing-cert.pem"
CONF="$DIR/openssl.cnf"

if security find-certificate -c "$NAME" -p "$LOGIN_KEYCHAIN" >"$CERT" 2>/dev/null && [ -s "$CERT" ]; then
  # 앞선 실행이 가져오기까지 하고 신뢰 설정에서 멈춘 경우다. 같은 이름을 다시 가져오면 중복 항목이 생긴다.
  echo "make-cert.sh: 키체인에 인증서 \"$NAME\" 이 있다. 신뢰 설정만 한다."
else
  cat > "$CONF" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF

  # 키체인 가져오기가 읽는 전통 형식(RSA PRIVATE KEY)으로 둔다.
  # macOS 에 든 openssl(LibreSSL)에는 -traditional 이 없고, 옵션 없이도 이 형식으로 낸다. 따로 설치한 OpenSSL 3 이상은 옵션이 있어야 한다.
  openssl genrsa -traditional -out "$KEY" 2048 2>/dev/null || openssl genrsa -out "$KEY" 2048 2>/dev/null
  openssl req -new -x509 -key "$KEY" -out "$CERT" -days 3650 -sha256 -config "$CONF"

  # 개인키의 신뢰 앱 목록에는 아무 일도 하지 않는 프로그램(/usr/bin/true) 하나만 둔다. 그래서 키를 쓰는 모든 프로그램이 확인을 묻는다.
  # - codesign 을 두면 에이전트가 고친 소스를 같은 인증서로 확인 없이 재서명해 캐시 접근 목록을 통과한다.
  # - 목록을 비우면(-T 없음) 가져온 security 도구가 신뢰되어 키를 확인 없이 내보낸다.
  # - 무확인 전체 허용(-A)은 쓰지 않는다. (ADR-0051 「자체 서명 인증서로 서명한다」, 실측 2026-12-06)
  security import "$KEY" -k "$LOGIN_KEYCHAIN" -t priv -f openssl -T /usr/bin/true >/dev/null
  mkdir -p "$(dirname "$SIGNING_KEY_MARKER")"
  marked || printf '%s\n' "$NAME" >> "$SIGNING_KEY_MARKER"
  security import "$CERT" -k "$LOGIN_KEYCHAIN" -t cert -f x509 >/dev/null
  echo "make-cert.sh: 인증서 \"$NAME\" 을 로그인 키체인에 넣었다(유효 기간 10년)."
fi

echo "make-cert.sh: 코드 서명 용도로 신뢰를 설정한다. macOS 가 맥 로그인 암호를 묻는다. 대화상자에 암호를 넣어 주세요."
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$CERT"

if ! identity_valid; then
  echo "make-cert.sh: 신뢰 설정 뒤에도 유효한 서명 신원 \"$NAME\" 이 없다." >&2
  echo "  키체인 접근에서 \"$NAME\" 인증서 · 개인키를 지운 뒤 다시 실행한다." >&2
  exit 1
fi
echo "make-cert.sh: 서명 신원 \"$NAME\" 이 유효하다. 임시 키 파일은 지운다. 개인키는 키체인에만 남는다."
