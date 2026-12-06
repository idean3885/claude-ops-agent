#!/usr/bin/env bash
# apps/menubar-passwords 셀프테스트 (ADR-0051).
#
# 테스트 · 하드닝 런타임 서명 · 값 로그 금지 · 클립보드 금지를 한 번에 본다.
# 서명이 runtime 을 잃거나 값이 로그 호출에 들어가도 앱은 그대로 동작해 신호가 없다.
#   bash scripts/selftest-menubar-passwords.sh
#   MENUBAR_APP_PKG=<패키지 경로>  다른 사본을 검사할 때(검출력 확인용)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="${MENUBAR_APP_PKG:-$ROOT/apps/menubar-passwords}"
SOURCES="$PKG/Sources"
DIST="$(mktemp -d)"
trap 'rm -rf "$DIST"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "OK   $1"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

# 1. 단위 테스트 (정규화 · 정확 일치 · 앞 앱 대조 · 마스킹 · 임시 키체인 왕복)
TEST_LOG="$DIST/swift-test.log"
if (cd "$PKG" && swift test >"$TEST_LOG" 2>&1); then ok "swift test"; else fail "swift test"; fi
grep -E "Executed [0-9]+ tests|error:|failed" "$TEST_LOG" | tail -3

# 2. 애드혹 서명으로 번들 빌드 (build.sh 의 서명 검증 포함)
APP="$DIST/MenubarPasswords.app"
if MENUBAR_APP_SIGN_ID=- MENUBAR_APP_DIST="$DIST" bash "$PKG/scripts/build.sh" >/dev/null 2>&1; then
  ok "build.sh (애드혹)"
else
  fail "build.sh (애드혹)"
fi

# 3. 하드닝 런타임 플래그 (build.sh 와 따로 본다)
# 출력을 다 받은 뒤 본다. grep -q 로 바로 물리면 codesign 이 SIGPIPE 로 끝나 pipefail 에 걸린다
SIGN_DETAILS="$( [ -d "$APP" ] && codesign -d --verbose=4 "$APP" 2>&1 )"
if printf '%s\n' "$SIGN_DETAILS" | grep -Eq '^CodeDirectory .*flags=.*runtime'; then
  ok "서명 runtime 플래그"
else
  fail "서명 runtime 플래그"
fi

# 4. 아이디 · 암호 변수가 로그 호출 인자에 들어가지 않는다 (한 줄 단위 검사)
LOG_CALL='(\b(print|debugPrint|dump|NSLog|os_log)|\b[A-Za-z_]*(logger|Logger|log|Log)(\([^)]*\))?\.[a-z]+)[[:space:]]*\('
VIOLATIONS="$(grep -rnE --include='*.swift' "$LOG_CALL" "$SOURCES" | grep -iE "$LOG_CALL.*\b[A-Za-z_.]*(password|username)" || true)"
if [ -z "$VIOLATIONS" ]; then
  ok "로그 호출에 아이디 · 암호 없음"
else
  fail "로그 호출에 아이디 · 암호:"; echo "$VIOLATIONS"
fi

# 4b. 앱 로그 통로를 허용 목록으로 고정한다. 문자열 값을 받는 통로가 하나라도 더해지면
#     아이디 · 암호를 넘겨도 컴파일이 통과하므로, 통로의 모양을 센다.
#     - AppLog.swift 의 func 는 result 하나(static · 자유 함수 · 접근 수식어 무관)이고 인자는 StaticString · HostName? · LogCode 다
#     - LogCode 의 생성자는 정해진 넷(접근 수식어 포함해 그대로)이고 text 는 let 이다
#     - Sources 어디에도 AppLog · LogCode 의 extension 이 없다
#     - Logger 는 AppLog.swift 에 한 번, os_log · NSLog 는 0번이고 AppLog.swift 밖에서는 셋 다 쓰지 않는다
#     - AppLog.result 호출의 host 인자는 nil 이나 이미 정규화된 변수 host 뿐이다(여러 줄 호출 포함)
APPLOG="$SOURCES/MenubarPasswords/AppLog.swift"
FUNCS="$(grep -cE '(^|[^A-Za-z_])func[[:space:]]' "$APPLOG" || true)"
INITS="$(grep -E '^[[:space:]]*([a-z]+[[:space:]]+)*init[?!]?[[:space:]]*\(' "$APPLOG" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ \{.*$//' | sort | tr '\n' '|')"
EXPECTED_INITS='init(_ outcome: KeyTyper.Outcome)|init(error: Error)|init(status: OSStatus)|init(stringLiteral value: StaticString)|'
EXTENSIONS="$(grep -rnE --include='*.swift' 'extension[[:space:]]+(AppLog|LogCode)\b' "$SOURCES" || true)"
LOGGER_IN="$(grep -cE '\bLogger[[:space:]]*\(' "$APPLOG" || true)"
RAW_IN="$(grep -cE '\b(os_log|NSLog)[[:space:]]*\(' "$APPLOG" || true)"
OUTSIDE="$(grep -rnE --include='*.swift' '\bLogger[[:space:]]*\(|\bos_log[[:space:]]*\(|\bNSLog[[:space:]]*\(' "$SOURCES" | grep -v '/AppLog.swift:' || true)"
CALLS_TOTAL="$(cat "$SOURCES"/MenubarPasswords/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(/g; print $n')"
CALLS_OK="$(cat "$SOURCES"/MenubarPasswords/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(\s*"[^"]*"\s*,\s*host:\s*(?:nil|host)\s*,/g; print $n')"
if [ "$FUNCS" = "1" ] \
  && grep -Eq 'static func result\(_ action: StaticString, host: HostName\?, code: LogCode\)' "$APPLOG" \
  && [ "$INITS" = "$EXPECTED_INITS" ] \
  && grep -Eq '^[[:space:]]*let text: String' "$APPLOG" && ! grep -Eq '\bvar text\b' "$APPLOG" \
  && ! grep -q 'ExpressibleByStringInterpolation' "$APPLOG" \
  && [ -z "$EXTENSIONS" ] && [ "$LOGGER_IN" = "1" ] && [ "$RAW_IN" = "0" ] && [ -z "$OUTSIDE" ] \
  && [ "$CALLS_TOTAL" -gt 0 ] && [ "$CALLS_TOTAL" = "$CALLS_OK" ]; then
  ok "앱 로그 통로가 허용 목록과 같음"
else
  fail "앱 로그 통로가 허용 목록과 다르다: func=$FUNCS init=$INITS Logger=$LOGGER_IN raw=$RAW_IN calls=$CALLS_OK/$CALLS_TOTAL"; echo "$EXTENSIONS$OUTSIDE"
fi

# 5. 클립보드는 앱이 생성한 새 암호를 넘기는 한 자리(SecretClipboard.swift)에서만 쓴다 (ADR-0051 예외, #1422).
#    그 자리는 숨김 표시를 달고 지우며, 클립보드를 읽지 않는다.
CLIP="$SOURCES/MenubarPasswords/SecretClipboard.swift"
PASTEBOARD="$(grep -rln --include='*.swift' 'NSPasteboard' "$SOURCES" | grep -v '/MenubarPasswords/SecretClipboard.swift$' || true)"
CLIP_READ="$(grep -nE 'string\(forType|readObjects|data\(forType|propertyList\(forType|pasteboardItems' "$CLIP" 2>/dev/null || true)"
# 문자열을 받는 함수는 private 이어야 한다. 입구가 생성한 새 암호 · 보류 암호뿐이라, 입력한 암호를 넘길 길이 없다.
CLIP_OPEN="$(grep -nE 'func[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*:[[:space:]]*String' "$CLIP" 2>/dev/null | grep -v 'private' || true)"
if [ -z "$PASTEBOARD" ] && [ -f "$CLIP" ] && grep -q 'org.nspasteboard.ConcealedType' "$CLIP" \
  && grep -q 'clearAfter: TimeInterval = 60' "$CLIP" && grep -q 'changeCount == written' "$CLIP" && grep -q 'clearContents()' "$CLIP" \
  && [ -z "$CLIP_READ" ] && [ -z "$CLIP_OPEN" ]; then
  ok "클립보드는 생성한 새 암호 한 자리만 (숨김 표시 · 지움 · 읽기 없음)"
else
  fail "클립보드 사용이 예외 밖이다:"; echo "$PASTEBOARD$CLIP_READ$CLIP_OPEN"
fi

# 6. 버전 원천은 VERSION 하나다. X.Y.Z 형식이고, CHANGELOG 맨 위 항목과 빌드한 번들의 버전이 같다.
VER="$(tr -d '[:space:]' < "$PKG/VERSION" 2>/dev/null || true)"
TOP="$(grep -m1 -E '^## [0-9]+\.[0-9]+\.[0-9]+ ' "$PKG/CHANGELOG.md" 2>/dev/null | awk '{print $2}')"
BUNDLE_VER="$( [ -f "$APP/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$TOP" = "$VER" ] && [ "$BUNDLE_VER" = "$VER" ]; then
  ok "버전 $VER (VERSION · CHANGELOG · 번들 일치)"
else
  fail "버전 불일치: VERSION=$VER CHANGELOG=$TOP 번들=$BUNDLE_VER"
fi

# 7. 스크립트 문법과 업데이트 명령의 실행 권한. 업데이트 버튼은 update.command 를 터미널 창으로 연다.
SYNTAX_ERRORS=""
for script in "$PKG"/scripts/*.sh "$PKG"/scripts/*.command; do
  bash -n "$script" 2>/dev/null || SYNTAX_ERRORS="$SYNTAX_ERRORS $(basename "$script")"
done
if [ -z "$SYNTAX_ERRORS" ] && [ -x "$PKG/scripts/update.command" ]; then
  ok "스크립트 문법 · update.command 실행 권한"
else
  fail "스크립트 문법 오류:${SYNTAX_ERRORS:- 없음} · update.command 실행 권한 $( [ -x "$PKG/scripts/update.command" ] && echo 있음 || echo 없음)"
fi

# 8. 앱은 자식 프로세스를 띄우지 않는다. 자식은 앱의 손쉬운 사용 권한을 물려받으므로 업데이트 명령도 터미널(launchd)로 연다.
SPAWN="$(grep -rnE --include='*.swift' '\bposix_spawn|\bProcess[[:space:]]*(\(|\.[[:space:]]*(run|launchedProcess)\b)|\bNSTask\b|\bfork[[:space:]]*\(|\bexec[lv]p?e?[[:space:]]*\(|(^|[^.A-Za-z_])system[[:space:]]*\(' "$SOURCES" || true)"
if [ -z "$SPAWN" ]; then
  ok "앱이 자식 프로세스를 띄우지 않음"
else
  fail "자식 프로세스 생성:"; echo "$SPAWN"
fi

# 9. 빌드 산출물(번들 · 컴파일 캐시)의 기본 자리는 플러그인 설치본 밖이다. 업데이트의 출처 대조가 설치본 안 산출물을 보지 않기 때문이다.
BUILD_SH="$ROOT/apps/menubar-passwords/scripts/build.sh"
if grep -qF 'DIST="${MENUBAR_APP_DIST:-$HOME/Library/Caches/MenubarPasswords/dist}"' "$BUILD_SH" \
  && [ "$(grep -c -- '--scratch-path "$SCRATCH"' "$BUILD_SH")" -eq 2 ]; then
  ok "빌드 산출물 기본 자리가 설치본 밖"
else
  fail "build.sh 의 번들 · 컴파일 캐시 기본 자리가 설치본 밖이 아니다"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
