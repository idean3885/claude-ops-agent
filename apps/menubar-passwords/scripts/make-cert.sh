#!/usr/bin/env bash
# 자체 서명 코드 서명 인증서를 만들고, 로그인 키체인에 넣는 명령을 출력한다.
# 키체인에 넣는 명령은 이 스크립트가 실행하지 않는다. 사람이 읽고 실행한다.
#   bash make-cert.sh [인증서 이름]   기본 "ops-agent local code signing"
#   MENUBAR_APP_CERT_DIR=<디렉토리>  만든 파일을 둘 자리. 기본 임시 디렉토리
set -euo pipefail

NAME="${1:-ops-agent local code signing}"
DIR="${MENUBAR_APP_CERT_DIR:-$(mktemp -d)}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
command -v openssl >/dev/null || { echo "make-cert.sh: openssl 이 없다." >&2; exit 1; }

umask 077
mkdir -p "$DIR"
KEY="$DIR/signing-key.pem"
CERT="$DIR/signing-cert.pem"
CONF="$DIR/openssl.cnf"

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
rm -f "$CONF"

echo "인증서를 만들었다: $CERT (이름: $NAME, 유효 기간 10년)"
openssl x509 -in "$CERT" -noout -subject -enddate -ext extendedKeyUsage
cat <<GUIDE

아래 명령을 직접 읽고 터미널에서 실행한다. 이 스크립트는 실행하지 않는다.

1) 개인키를 로그인 키체인에 넣는다. 개인키를 쓸 수 있는 프로그램은 codesign 하나다.
   무확인 전체 허용(-A)은 쓰지 않는다. 열려 있으면 같은 이름으로 재서명한 코드가 접근 목록을 통과한다.

   security import "$KEY" -k "$LOGIN_KEYCHAIN" -t priv -f openssl -T /usr/bin/codesign

2) 인증서를 로그인 키체인에 넣는다.

   security import "$CERT" -k "$LOGIN_KEYCHAIN" -t cert -f x509

3) 코드 서명 용도로만 신뢰한다(로그인 암호를 묻는다).

   security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$CERT"

4) 확인한 뒤 키 파일을 지운다. 개인키는 키체인에만 남긴다.

   security find-identity -v -p codesigning | grep -F "\"$NAME\""
   rm -rf "$DIR"

서명할 때 키체인이 codesign 의 키 사용을 물으면 「허용」을 누른다. 「항상 허용」은 누르지 않는다.
GUIDE
