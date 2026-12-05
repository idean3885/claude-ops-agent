#!/usr/bin/env bash
# install.sh 가 부르는 내부 단계. 자체 서명 코드 서명 인증서를 만들어 로그인 키체인에 넣고 코드 서명 용도로 신뢰한다.
# 이미 유효한 서명 신원이면 아무것도 하지 않는다.
#   bash make-cert.sh [인증서 이름]   기본 "ops-agent local code signing"
# 신뢰 설정 단계에서 macOS 가 맥 로그인 암호를 묻는다. 신뢰 설정 없는 자체 서명 인증서로는 codesign 이 서명하지 않아
# 이 단계는 없앨 수 없다 (ADR-0051 「자체 서명 인증서로 서명한다」).
set -euo pipefail

NAME="${1:-ops-agent local code signing}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
command -v openssl >/dev/null || { echo "make-cert.sh: openssl 이 없다." >&2; exit 1; }

identity_valid() { security find-identity -v -p codesigning | grep -qF "\"$NAME\""; }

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
  openssl genrsa -traditional -out "$KEY" 2048 2>/dev/null
  openssl req -new -x509 -key "$KEY" -out "$CERT" -days 3650 -sha256 -config "$CONF"

  # 개인키를 쓸 수 있는 프로그램은 codesign 하나다. 무확인 전체 허용(-A)은 쓰지 않는다.
  # 열려 있으면 같은 이름으로 재서명한 코드가 접근 목록을 통과한다.
  security import "$KEY" -k "$LOGIN_KEYCHAIN" -t priv -f openssl -T /usr/bin/codesign >/dev/null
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
