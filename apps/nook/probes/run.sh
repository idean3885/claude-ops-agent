#!/usr/bin/env bash
# ADR-0053 「실측」 1~4 를 재현한다. 사람은 지문 확인 대화상자에 손가락을 대고, 4 는 대화상자에 Mac 암호로 넘어가는 버튼이 있는지 본다.
#   bash run.sh            실측 1~3 (빌드 · 서명 확인 대화상자가 빌드마다 1회 뜬다)
#   NOOK_SIGN_ID=<신원>    기본 "ops-agent local code signing"
# 값은 다루지 않는다. Secure Enclave 키는 실측용으로 만들고 끝에 지운다.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SIGN_ID="${NOOK_SIGN_ID:-ops-agent local code signing}"
W="$(mktemp -d)"; LABEL="dev.nook.probe"
cleanup() { launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true; rm -rf "$W"; }
trap cleanup EXIT
sign() { codesign --force --options runtime --timestamp=none --sign "$1" "$2" >/dev/null; }

echo "--- 실측 1 · 2: 지문 전용 Secure Enclave 키를 빌드 A 가 만들고 빌드 A · B 가 쓴다"
for t in A B; do
  sed "s/BUILD_TAG/$t/" "$HERE/se-key.swift" > "$W/se-$t.swift"
  swiftc -O "$W/se-$t.swift" -o "$W/se-$t"; sign "$SIGN_ID" "$W/se-$t"
done
"$W/se-A" create "$W/key.blob"
"$W/se-A" use "$W/key.blob"
"$W/se-B" use "$W/key.blob"

echo "--- 실측 3: 같은 인증서 서명 호출자만 XPC 에 붙는다"
SHA1="$(security find-certificate -c "$SIGN_ID" -Z | awk '/SHA-1/{print $3}')"
swiftc -O "$HERE/xpc-proto.swift" "$HERE/xpc-server/main.swift" -o "$W/server" -module-name server
swiftc -O "$HERE/xpc-proto.swift" "$HERE/xpc-client/main.swift" -o "$W/client-signed" -module-name client
cp "$W/client-signed" "$W/client-adhoc"
sign "$SIGN_ID" "$W/server"; sign "$SIGN_ID" "$W/client-signed"; sign - "$W/client-adhoc"
cat > "$W/probe.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>$W/server</string><string>certificate leaf = H"$SHA1"</string></array>
<key>MachServices</key><dict><key>$LABEL</key><true/></dict>
</dict></plist>
PL
launchctl bootstrap "gui/$UID" "$W/probe.plist"
echo "signed:"; "$W/client-signed" || true
echo "adhoc (거부 기대, error=4097):"; "$W/client-adhoc" || true
