#!/usr/bin/env bash
# apps/nook 셀프테스트 (ADR-0051, ADR-0053).
#
# 테스트 · 하드닝 런타임 서명 · 값 로그 금지 · 클립보드 금지를 한 번에 본다.
# 서명이 runtime 을 잃거나 값이 로그 호출에 들어가도 앱은 그대로 동작해 신호가 없다.
#   bash scripts/selftest-nook.sh
#   NOOK_PKG=<패키지 경로>  다른 사본을 검사할 때(검출력 확인용)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="${NOOK_PKG:-$ROOT/apps/nook}"
SOURCES="$PKG/Sources"
DIST="$(mktemp -d)"
trap 'rm -rf "$DIST"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "OK   $1"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

# 1. 단위 테스트 (정규화 · 앞 앱 대조 · 마스킹 · 항목 모델 · 금고 파일 봉인 · 회전 · 임시 키체인 왕복)
TEST_LOG="$DIST/swift-test.log"
if (cd "$PKG" && swift test >"$TEST_LOG" 2>&1); then ok "swift test"; else fail "swift test"; fi
grep -E "Executed [0-9]+ tests|error:|failed" "$TEST_LOG" | tail -3

# 2. 애드혹 서명으로 번들 빌드 (build.sh 의 서명 검증 포함)
APP="$DIST/Nook.app"
if NOOK_SIGN_ID=- NOOK_DIST="$DIST" bash "$PKG/scripts/build.sh" >/dev/null 2>&1; then
  ok "build.sh (애드혹)"
else
  fail "build.sh (애드혹)"
fi

# 3. 하드닝 런타임 플래그 (build.sh 와 따로 본다). 앱과 번들 안 명령줄 도구(nook, #1468) 둘 다 본다.
# 출력을 다 받은 뒤 본다. grep -q 로 바로 물리면 codesign 이 SIGPIPE 로 끝나 pipefail 에 걸린다
SIGN_DETAILS="$( [ -d "$APP" ] && codesign -d --verbose=4 "$APP" 2>&1 )"
if printf '%s\n' "$SIGN_DETAILS" | grep -Eq '^CodeDirectory .*flags=.*runtime'; then
  ok "서명 runtime 플래그"
else
  fail "서명 runtime 플래그"
fi
CLI_BIN="$APP/Contents/Helpers/nook"
CLI_DETAILS="$( [ -f "$CLI_BIN" ] && codesign -d --verbose=4 "$CLI_BIN" 2>&1 )"
if printf '%s\n' "$CLI_DETAILS" | grep -Eq '^CodeDirectory .*flags=.*runtime' && [ "$(ls "$APP/Contents/MacOS" 2>/dev/null)" = "Nook" ] \
  && codesign --verify --strict "$CLI_BIN" 2>/dev/null; then
  ok "명령줄 도구 Contents/Helpers/nook 서명 runtime 플래그"
else
  fail "명령줄 도구 Contents/Helpers/nook 이 없거나 runtime 서명이 아니다"
fi

# 4. 아이디 · 암호 변수와 금고 칸 값(value)이 로그 호출 인자에 들어가지 않는다 (한 줄 단위 검사)
LOG_CALL='(\b(print|debugPrint|dump|NSLog|os_log)|\b[A-Za-z_]*(logger|Logger|log|Log)(\([^)]*\))?\.[a-z]+)[[:space:]]*\('
VIOLATIONS="$(grep -rnE --include='*.swift' "$LOG_CALL" "$SOURCES" | grep -iE "$LOG_CALL.*\b[A-Za-z_.]*(password|username)" || true)"
# 금고 항목의 칸 값은 이름이 value 다(#1466). macOS grep 은 위 패턴의 \b 와 갈래를 함께 쓰면 놓쳐 따로 본다.
VALUE_VIOLATIONS="$(grep -rnE --include='*.swift' "$LOG_CALL" "$SOURCES" | grep -iE "$LOG_CALL(.*[^A-Za-z_])?value([^A-Za-z_]|\$)" || true)"
if [ -z "$VIOLATIONS$VALUE_VIOLATIONS" ]; then
  ok "로그 호출에 아이디 · 암호 · 칸 값 없음"
else
  fail "로그 호출에 아이디 · 암호 · 칸 값:"; echo "$VIOLATIONS$VALUE_VIOLATIONS"
fi

# 4b. 앱 로그 통로를 허용 목록으로 고정한다. 문자열 값을 받는 통로가 하나라도 더해지면
#     아이디 · 암호를 넘겨도 컴파일이 통과하므로, 통로의 모양을 센다.
#     - AppLog.swift 의 func 는 result 하나(static · 자유 함수 · 접근 수식어 무관)이고 인자는 StaticString · HostName? · LogCode 다
#     - LogCode 의 생성자는 정해진 넷(접근 수식어 포함해 그대로)이고 text 는 let 이다
#     - Sources 어디에도 AppLog · LogCode 의 extension 이 없다
#     - Logger 는 AppLog.swift 에 한 번, os_log · NSLog 는 0번이고 AppLog.swift 밖에서는 셋 다 쓰지 않는다
#     - AppLog.result 호출의 host 인자는 nil 이나 이미 정규화된 변수 host 뿐이다(여러 줄 호출 포함)
APPLOG="$SOURCES/Nook/AppLog.swift"
FUNCS="$(grep -cE '(^|[^A-Za-z_])func[[:space:]]' "$APPLOG" || true)"
INITS="$(grep -E '^[[:space:]]*([a-z]+[[:space:]]+)*init[?!]?[[:space:]]*\(' "$APPLOG" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ \{.*$//' | sort | tr '\n' '|')"
EXPECTED_INITS='init(_ outcome: KeyTyper.Outcome)|init(error: Error)|init(status: OSStatus)|init(stringLiteral value: StaticString)|'
EXTENSIONS="$(grep -rnE --include='*.swift' 'extension[[:space:]]+(AppLog|LogCode)\b' "$SOURCES" || true)"
LOGGER_IN="$(grep -cE '\bLogger[[:space:]]*\(' "$APPLOG" || true)"
RAW_IN="$(grep -cE '\b(os_log|NSLog)[[:space:]]*\(' "$APPLOG" || true)"
OUTSIDE="$(grep -rnE --include='*.swift' '\bLogger[[:space:]]*\(|\bos_log[[:space:]]*\(|\bNSLog[[:space:]]*\(' "$SOURCES" | grep -v '/AppLog.swift:' || true)"
CALLS_TOTAL="$(cat "$SOURCES"/Nook/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(/g; print $n')"
CALLS_OK="$(cat "$SOURCES"/Nook/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(\s*"[^"]*"\s*,\s*host:\s*(?:nil|host)\s*,/g; print $n')"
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

# 5. 클립보드는 SecretClipboard.swift 한 자리에서만 쓴다 (ADR-0051 예외, #1422, #1466).
#    입구는 허용 목록 둘이다: 생성한 새 암호(copyNewPassword) · 조회 화면에서 고른 금고 항목의 텍스트 필드(copyField, #1507).
#    팝오버 회전이 없어져 보류 값 복사(copyPending)는 뺐다(#1472). 그 자리는 숨김 표시를 달고 지우며, 클립보드를 읽지 않는다.
CLIP="$SOURCES/Nook/SecretClipboard.swift"
PASTEBOARD="$(grep -rln --include='*.swift' 'NSPasteboard' "$SOURCES" | grep -v '/Nook/SecretClipboard.swift$' || true)"
CLIP_READ="$(grep -nE 'string\(forType|readObjects|data\(forType|propertyList\(forType|pasteboardItems' "$CLIP" 2>/dev/null || true)"
# 문자열을 받는 함수는 private 이어야 한다. 화면에 입력 중인 값(String)을 넘길 길이 없게 한다.
CLIP_OPEN="$(grep -nE 'func[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*:[[:space:]]*String' "$CLIP" 2>/dev/null | grep -v 'private' || true)"
# private 이 아닌 함수의 시그니처가 허용 목록과 같아야 한다. 입구가 하나 더 생기면 여기서 걸린다.
CLIP_ENTRIES="$(grep -E '^[[:space:]]*static func' "$CLIP" 2>/dev/null | sed -E 's/^[[:space:]]+//; s/[[:space:]]*\{.*$//' | sort | tr '\n' '|')"
EXPECTED_CLIP_ENTRIES='static func copyField(_ field: ResolvedField)|static func copyNewPassword(rule: PasswordRule) -> String|'
if [ -z "$PASTEBOARD" ] && [ -f "$CLIP" ] && grep -q 'org.nspasteboard.ConcealedType' "$CLIP" \
  && grep -q 'clearAfter: TimeInterval = 60' "$CLIP" && grep -q 'changeCount == written' "$CLIP" && grep -q 'clearContents()' "$CLIP" \
  && [ -z "$CLIP_READ" ] && [ -z "$CLIP_OPEN" ] && [ "$CLIP_ENTRIES" = "$EXPECTED_CLIP_ENTRIES" ]; then
  ok "클립보드는 허용한 두 입구만 (새 암호 · 금고 칸, 숨김 표시 · 지움 · 읽기 없음)"
else
  fail "클립보드 사용이 예외 밖이다: entries=$CLIP_ENTRIES"; echo "$PASTEBOARD$CLIP_READ$CLIP_OPEN"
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

# 7. 스크립트 문법과 업데이트 스크립트(update.sh, #1470). 터미널 창으로 열던 update.command 는 없어야 한다.
SYNTAX_ERRORS=""
for script in "$PKG"/scripts/*.sh; do
  bash -n "$script" 2>/dev/null || SYNTAX_ERRORS="$SYNTAX_ERRORS $(basename "$script")"
done
if [ -z "$SYNTAX_ERRORS" ] && [ -f "$PKG/scripts/update.sh" ] && [ ! -e "$PKG/scripts/update.command" ]; then
  ok "스크립트 문법 · 업데이트 스크립트 update.sh"
else
  fail "스크립트 문법 오류:${SYNTAX_ERRORS:- 없음} · update.sh $( [ -f "$PKG/scripts/update.sh" ] && echo 있음 || echo 없음) · update.command $( [ -e "$PKG/scripts/update.command" ] && echo 남음 || echo 없음)"
fi

# 8. 자식 프로세스는 실행기 파일 한 곳만 띄운다 (#1468). 자식은 앱의 손쉬운 사용 권한을 물려받으므로
#    업데이트는 launchd 작업이 실행하고(11 · 12, #1470), 에이전트의 허용된 명령만 실행기가 띄운다.
#    실행기 밖(앱 · 명령줄 도구 · 다른 NookCore 파일)에 프로세스 생성이 하나라도 있으면 실패, 실행기에 Process 가 없어도 실패다.
RUNNER="$SOURCES/NookCore/ChildProcessRunner.swift"
SPAWN_PATTERN='\bposix_spawn|\bProcess[[:space:]]*(\(|\.[[:space:]]*(run|launchedProcess)\b)|\bNSTask\b|\bfork[[:space:]]*\(|\bexec[lv]p?e?[[:space:]]*\(|(^|[^.A-Za-z_])system[[:space:]]*\('
SPAWN="$(grep -rnE --include='*.swift' "$SPAWN_PATTERN" "$SOURCES" | grep -v '/NookCore/ChildProcessRunner.swift:' || true)"
RUNNER_SPAWNS="$(grep -cE "$SPAWN_PATTERN" "$RUNNER" 2>/dev/null || true)"
if [ -z "$SPAWN" ] && [ "${RUNNER_SPAWNS:-0}" -ge 1 ]; then
  ok "실행기 파일 한 곳만 자식 프로세스를 띄움"
else
  fail "실행기 밖 자식 프로세스 생성(또는 실행기 없음: $RUNNER_SPAWNS):"; echo "$SPAWN"
fi

# 9. 빌드 산출물(번들 · 컴파일 캐시)의 기본 자리는 플러그인 설치본 밖이다. 업데이트의 출처 대조가 설치본 안 산출물을 보지 않기 때문이다.
#    swift build 호출(앱 · 명령줄 도구 · 경로 조회)은 모두 같은 컴파일 캐시 자리를 쓴다.
BUILD_SH="$ROOT/apps/nook/scripts/build.sh"
SWIFT_BUILDS="$(grep -cE '^[^#]*swift build' "$BUILD_SH")"
if grep -qF 'DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"' "$BUILD_SH" \
  && [ "$SWIFT_BUILDS" -ge 2 ] && [ "$(grep -cE '^[^#]*swift build.*--scratch-path "\$SCRATCH"' "$BUILD_SH")" -eq "$SWIFT_BUILDS" ]; then
  ok "빌드 산출물 기본 자리가 설치본 밖"
else
  fail "build.sh 의 번들 · 컴파일 캐시 기본 자리가 설치본 밖이 아니다"
fi

# 10. 에이전트 XPC 리스너는 AgentListener.swift 한 곳에서만 만들고, 연결 서명 요건을 건 뒤에 연다 (ADR-0053 실측 3, #1468).
#     요건을 만들 수 없으면(애드혹) 열지 않는 분기가 있어야 한다.
AGENT_LISTENER="$SOURCES/Nook/AgentListener.swift"
LISTENERS="$(grep -rnE --include='*.swift' 'NSXPCListener[[:space:]]*\(' "$SOURCES" | grep -v '/Nook/AgentListener.swift:' || true)"
if [ -z "$LISTENERS" ] && [ -f "$AGENT_LISTENER" ] \
  && grep -q 'listener.setConnectionCodeSigningRequirement(requirement)' "$AGENT_LISTENER" \
  && grep -q 'guard let requirement = AgentWire.signingRequirement' "$AGENT_LISTENER"; then
  ok "에이전트 XPC 리스너는 서명 요건을 건 한 곳에서만 연다"
else
  fail "에이전트 XPC 리스너가 서명 요건 없이 열리거나 다른 곳에 있다:"; echo "$LISTENERS"
fi

# 11. 앱은 설치 명령 · 터미널을 띄우지 않고 트리거 파일에 요청만 쓴다 (#1470).
#     주석 줄을 뺀 앱 소스에 터미널 · 다른 앱으로 파일 열기 · 스크립트 실행 · launchctl · 설치 스크립트 이름이 없어야 하고,
#     업데이트 실행기는 UpdateTrigger 로 요청을 쓴다. 프로세스 생성은 8 이 따로 본다.
LAUNCH_PATTERN='withApplicationAt|openApplication|com\.apple\.Terminal|NSAppleScript|OSAScript|launchctl|open\(URL\(fileURLWithPath|install\.sh|update\.(sh|command)|/scripts/'
LAUNCHES="$(grep -rnE --include='*.swift' "$LAUNCH_PATTERN" "$SOURCES" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
if [ -z "$LAUNCHES" ] && grep -q 'UpdateTrigger()\.submit(' "$SOURCES/Nook/AppUpdater.swift" 2>/dev/null; then
  ok "앱은 설치 명령 · 터미널을 띄우지 않고 업데이트 작업을 깨우기만 함"
else
  fail "앱 소스에 설치 명령 · 터미널 실행이 있거나 트리거 쓰기가 없다:"; echo "$LAUNCHES"
fi

# 12. 업데이트 작업 (#1470). install.sh 대신 가짜 명령(NOOK_UPDATE_INSTALL)으로 업데이트 스크립트를 실제로 돌린다.
#     HOME 을 임시 폴더로 바꿔 실제 설정 폴더 · 플러그인 캐시를 건드리지 않는다.
#     - 성공: 트리거를 지우고, 설치 명령이 도는 동안 상태가 running, 끝나면 succeeded 이고 소스 경로 · 작업 표시가 넘어간다
#     - 실패: 설치 명령의 종료 코드로 failed
#     - 캐시 밖 경로: 설치 명령을 실행하지 않고 failed(outside-plugin-cache)
#     - 트리거 없음(지운 변경으로 다시 뜸): 상태를 건드리지 않는다
#     install.sh 의 작업 등록은 트리거를 보고(WatchPaths) 로그로 내보내며 RunAtLoad · KeepAlive 가 없고, 작업 안에서는 자기 등록을 내리지 않는다.
UPDATE_SH="$PKG/scripts/update.sh"
FAKE_HOME="$(cd "$DIST" && pwd -P)/home"
SUPPORT_DIR="$FAKE_HOME/Library/Application Support/Nook"
FAKE_SOURCE="$FAKE_HOME/.claude/plugins/cache/ops-agent/ops-agent/10.12.0/apps/nook"
OUTSIDE_SOURCE="$FAKE_HOME/git-project/ops-agent/apps/nook"
mkdir -p "$SUPPORT_DIR" "$FAKE_SOURCE/scripts" "$OUTSIDE_SOURCE/scripts"
FAKE_OK="$DIST/fake-install-ok"; FAKE_FAIL="$DIST/fake-install-fail"; SEEN="$DIST/fake-install-seen"
cat > "$FAKE_OK" <<FAKE
#!/usr/bin/env bash
{ echo "source=\$1"; echo "job=\${NOOK_UPDATE_JOB:-}"; [ -e "$SUPPORT_DIR/update-request" ] && echo trigger=present || echo trigger=absent
  cat "$SUPPORT_DIR/update-status.json"; } > "$SEEN"
exit 0
FAKE
printf '#!/usr/bin/env bash\necho ran > "%s"\nexit 3\n' "$SEEN" > "$FAKE_FAIL"
chmod +x "$FAKE_OK" "$FAKE_FAIL"
request() {  # request <소스>
  printf '{"requestedAt":"2027-01-15T08:00:00Z","source":"%s","version":"0.12.0"}' "$1" > "$SUPPORT_DIR/update-request"
}
run_update() {  # run_update <가짜 설치 명령>
  rm -f "$SEEN"
  HOME="$FAKE_HOME" NOOK_UPDATE_INSTALL="$1" bash "$UPDATE_SH" >>"$DIST/update.out" 2>&1
}
status_has() { grep -q "$1" "$SUPPORT_DIR/update-status.json" 2>/dev/null; }
UPDATE_FAILS=""
request "$FAKE_SOURCE"; run_update "$FAKE_OK"
grep -qx "source=$FAKE_SOURCE" "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:소스"
grep -qx 'job=1' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:작업표시"
grep -qx 'trigger=absent' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:트리거남음"
grep -q '"state":"running"' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:running없음"
{ status_has '"state":"succeeded"' && status_has '"request":"2027-01-15T08:00:00Z"' && status_has '"exitCode":0' \
  && status_has "\"log\":\"$FAKE_HOME/Library/Logs/Nook/update.log\""; } || UPDATE_FAILS="$UPDATE_FAILS 성공:상태"
[ ! -e "$SUPPORT_DIR/update-request" ] && [ ! -e "$SUPPORT_DIR/update.lock" ] || UPDATE_FAILS="$UPDATE_FAILS 성공:뒷정리"
request "$FAKE_SOURCE"; run_update "$FAKE_FAIL"
{ status_has '"state":"failed"' && status_has '"exitCode":3' && status_has '"reason":"install-failed"'; } || UPDATE_FAILS="$UPDATE_FAILS 실패:상태"
request "$OUTSIDE_SOURCE"; run_update "$FAKE_OK"
{ [ ! -e "$SEEN" ] && status_has '"reason":"outside-plugin-cache"'; } || UPDATE_FAILS="$UPDATE_FAILS 캐시밖"
BEFORE="$(cat "$SUPPORT_DIR/update-status.json" 2>/dev/null)"; run_update "$FAKE_OK"
{ [ ! -e "$SEEN" ] && [ "$(cat "$SUPPORT_DIR/update-status.json" 2>/dev/null)" = "$BEFORE" ]; } || UPDATE_FAILS="$UPDATE_FAILS 트리거없음"
INSTALL_SH="$PKG/scripts/install.sh"
UPDATE_PLIST_BODY="$(sed -n '/<<UPDATE_PLIST$/,/^UPDATE_PLIST$/p' "$INSTALL_SH")"
for key in WatchPaths '$UPDATE_TRIGGER' LimitLoadToSessionType StandardOutPath StandardErrorPath '$UPDATE_SCRIPT'; do
  grep -qF "$key" <<<"$UPDATE_PLIST_BODY" || UPDATE_FAILS="$UPDATE_FAILS 등록:$key"
done
grep -qE 'RunAtLoad|KeepAlive' <<<"$UPDATE_PLIST_BODY" && UPDATE_FAILS="$UPDATE_FAILS 등록:RunAtLoad·KeepAlive"
grep -q 'if \[ "${NOOK_UPDATE_JOB:-}" = 1 \]; then' "$INSTALL_SH" || UPDATE_FAILS="$UPDATE_FAILS 등록:작업안분기"
if [ -z "$UPDATE_FAILS" ]; then
  ok "업데이트 작업: 트리거 지움 · running → succeeded/failed · 캐시 밖 거부 · 재발화 무시 · 등록 모양"
else
  fail "업데이트 작업:$UPDATE_FAILS"; tail -5 "$DIST/update.out" 2>/dev/null
fi

# 13. 화면 디자인 (#1474). 화면 코드(Sources/Nook 중 Design/ 밖)는 여백 · 간격 · 모서리 · 글꼴 크기를 토큰 이름으로만 쓴다.
#     숫자를 직접 쓰면 화면마다 값이 어긋나도 컴파일 · 테스트에 신호가 없다. 주석 줄은 보지 않는다.
#     프레임 치수(윈도우 폭 · 목록 최대 높이 · 점 크기)는 화면 고유 레이아웃이라 보지 않는다(README 「화면 디자인」).
#     카드 재질(SwiftUI 재질)은 Design/GlassCard.swift 한 곳에만 있고, 시스템 유리 효과(glassEffect)는 어디에도 쓰지 않는다
#     (내용 카드에 걸면 크기가 바뀔 때 배경이 사라지고 뒤 글자가 비쳤다, #1474).
APP_UI="$SOURCES/Nook"
RAW_NUMBER='\.padding\([^)]*[0-9]|spacing:[[:space:]]*[0-9]|[Rr]adius:[[:space:]]*[0-9]|size:[[:space:]]*[0-9]|NSEdgeInsets\([^)]*[0-9]'
RAW_NUMBERS="$(grep -rnE --include='*.swift' "$RAW_NUMBER" "$APP_UI" | grep -v "^$APP_UI/Design/" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
GLASS='\.glassEffect[[:space:]]*\(|\.(ultraThin|thin|regular|thick|ultraThick|bar)Material\b'
GLASS_OUTSIDE="$(grep -rnE --include='*.swift' "$GLASS" "$APP_UI" | grep -v "^$APP_UI/Design/GlassCard.swift:" || true)"
GLASS_EFFECT="$(grep -rnE --include='*.swift' '\.glassEffect[[:space:]]*\(' "$APP_UI" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
if [ -f "$APP_UI/Design/Tokens.swift" ] && [ -z "$RAW_NUMBERS" ] && [ -z "$GLASS_OUTSIDE" ] && [ -z "$GLASS_EFFECT" ]; then
  ok "화면 코드는 토큰 이름만 쓰고 재질은 카드 부품 한 곳, 시스템 유리 효과 없음"
else
  fail "화면 코드에 숫자 직접 사용 또는 카드 밖 유리 효과:"; echo "$RAW_NUMBERS$GLASS_OUTSIDE$GLASS_EFFECT"
fi

# 14. 자격 증명 전달은 포트 어댑터 패턴이다 (ADR-0053 「컴포넌트 다이어그램」, #1485).
#     판정 · 조립(에이전트 요청 처리 · 단축키 입력 · XPC 수신)과 포트는 구체 어댑터 타입 · 키 입력기 · 프로세스 생성 · 실행기를 직접 쓰지 않는다.
#     대상에 닿는 길은 포트로 부른 어댑터뿐이다. 예외: 마지막 수단 nook run 은 AgentService 가 실행기 프로토콜(CommandRunning)로 띄운다.
#     구체 어댑터를 만들어 등록하는 자리는 앱 조립(AppDelegate.swift)뿐이다. 주석 줄은 보지 않는다.
# 단축키 입력은 선택 창(PickerController)이 없어지고 TypingController 가 맡는다 (#1507).
CORE_FILES=("$SOURCES/NookCore/AgentService.swift" "$SOURCES/NookCore/CredentialDelivery.swift" "$SOURCES/Nook/TypingController.swift" "$SOURCES/Nook/AgentListener.swift")
CONCRETE='\b(SSHAdapter|APIAdapter|ProgramAdapter|TypingAdapter|ChildProcessRunner|Process|NSTask|KeyTyper[[:space:]]*\.[[:space:]]*type)\b'
DIRECT="$(grep -nE "$CONCRETE" "${CORE_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
MISSING_CORE=""; for file in "${CORE_FILES[@]}"; do [ -f "$file" ] || MISSING_CORE="$MISSING_CORE $(basename "$file")"; done
ASSEMBLY="$(grep -rlnE --include='*.swift' '\b(SSHAdapter|APIAdapter|ProgramAdapter|TypingAdapter)[[:space:]]*\(' "$SOURCES/Nook" | grep -v '/Nook/AppDelegate.swift$' || true)"
if [ -z "$DIRECT$MISSING_CORE$ASSEMBLY" ] && grep -q 'port: CredentialDeliveryPort' "$SOURCES/NookCore/AgentService.swift" \
  && grep -q 'port: CredentialDeliveryPort' "$SOURCES/Nook/TypingController.swift"; then
  ok "판정 · 조립은 자격 증명 전달 포트만 거치고 구체 어댑터 · 프로세스를 직접 쓰지 않음(마지막 수단 run 예외)"
else
  fail "판정 · 조립이 포트를 거치지 않는다:$MISSING_CORE"; echo "$DIRECT$ASSEMBLY"
fi

# 15. 화면 문구 금지 낱말 (#1485, 이슈 「용어」). 화면 코드(Sources/Nook)와 화면 문구를 만드는 NookCore 파일(ScreenState.swift)의
#     문자열 리터럴에 「칸」 · 「역할」 · 「커넥터」 · 「사용법」 · 「지문」(사용자 확인 뜻)을 쓰지 않는다. 표준 말은 필드 · 용도 · 어댑터 · 인증 방식 · Touch ID 다.
#     예외: 생체 정보 뜻의 「등록된 지문」 · 「지문을 등록」은 둔다(Nook 이 다루지 않는 macOS 의 지문 등록을 가리킨다).
#     주석 줄은 보지 않는다. 한 줄의 리터럴만 보고, 여러 줄 리터럴은 쓰지 않는다.
SCREEN_FILES=("$SOURCES"/Nook/*.swift "$SOURCES"/Nook/Design/*.swift "$SOURCES/NookCore/ScreenState.swift")
FORBIDDEN_WORDS="$(grep -nE '"[^"]*"' "${SCREEN_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' \
  | perl -ne 'my ($loc, $code) = /^([^:]+:[0-9]+):(.*)$/ or next; while ($code =~ /"((?:[^"\\]|\\.)*)"/g) { my $text = $1; $text =~ s/등록된 지문|지문을 등록//g; print "$loc: $1\n" if $text =~ /(칸|역할|커넥터|사용법|지문)/ }' || true)"
if [ -f "$SOURCES/NookCore/ScreenState.swift" ] && [ -z "$FORBIDDEN_WORDS" ]; then
  ok "화면 문구에 금지 낱말(칸 · 역할 · 커넥터 · 사용법 · 사용자 확인 뜻의 지문) 없음"
else
  fail "화면 문구에 금지 낱말:"; echo "$FORBIDDEN_WORDS"
fi

# 16. 상단 바 아이콘이 가려져도 앱 다시 열기로 설정에 닿는다 (#1507). 팝오버 · 설정의 입구가 아이콘 하나뿐이면
#     메뉴 막대가 좁을 때 Nook 에 갈 길이 없다. 다시 열기 처리가 설정 윈도우를 띄우는지 본다.
REOPEN="$(awk '/func applicationShouldHandleReopen/{f=1} f{print} f&&/^    }/{exit}' "$SOURCES/Nook/AppDelegate.swift" 2>/dev/null)"
if printf '%s' "$REOPEN" | grep -q 'openSettings('; then
  ok "앱을 다시 열면 설정 윈도우가 뜬다(아이콘이 가려졌을 때의 입구)"
else
  fail "앱 다시 열기가 설정 윈도우를 띄우지 않는다"
fi

# 17. 전역 단축키는 하나(⌃⌥⌘L)이고 관리 윈도우를 연다 (DESIGN.md 「흐름」 단축키 입력, #1507).
#     단축키를 더하면 사람이 외울 것이 늘고, 단축키가 관리 윈도우가 아닌 다른 창을 열면 입력 · 관리의 입구가 다시 갈린다.
#     등록 호출(RegisterEventHotKey)은 소스 전체에 하나, 그 등록을 부르는 자리(hotKey.register)도 하나이고,
#     그 자리가 부르는 openFromHotKey 는 앞 앱을 기억하고 설정(관리) 윈도우를 띄운다. 주석 줄은 보지 않는다.
HOTKEY_REGS="$(grep -rnE --include='*.swift' 'RegisterEventHotKey[[:space:]]*\(' "$SOURCES" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' | wc -l | tr -d ' ')"
HOTKEY_CALLS="$(grep -rnE --include='*.swift' 'hotKey\.register[[:space:]]*\{' "$SOURCES" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
HOTKEY_OPEN="$(awk '/private func openFromHotKey/{f=1} f{print} f&&/^    }/{exit}' "$SOURCES/Nook/AppDelegate.swift" 2>/dev/null)"
if [ "$HOTKEY_REGS" = "1" ] && [ "$(printf '%s\n' "$HOTKEY_CALLS" | grep -c .)" = "1" ] \
  && printf '%s' "$HOTKEY_CALLS" | grep -q 'openFromHotKey()' \
  && printf '%s' "$HOTKEY_OPEN" | grep -q 'rememberFrontApp()' && printf '%s' "$HOTKEY_OPEN" | grep -q 'showSettings('; then
  ok "전역 단축키 등록은 하나이고 앞 앱을 기억한 뒤 관리 윈도우를 연다"
else
  fail "전역 단축키 등록이 하나가 아니거나 관리 윈도우를 열지 않는다: 등록=$HOTKEY_REGS"; echo "$HOTKEY_CALLS"
fi

# 18. 입력은 관리 윈도우 항목 줄의 「입력」 버튼으로만 한다 (#1507). 키보드로 고르는 입력 전용 목록 윈도우와 그 키 처리가 없고,
#     입력은 Nook 윈도우를 내린 뒤 앞 앱 대조(InputDecision)를 통과해야만 포트로 넘긴다.
#     - 선택 창 파일(PickerController.swift · PickerFlow.swift)이 없다
#     - 화면 코드 · NookCore 에 검색 칸 키 처리(doCommandBy) · Enter 선택(insertNewline) · 검색 입력란(NSSearchField)이 없다(팝오버 패널은 키 처리가 없어 보지 않는다)
#     - TypingController 는 앱을 내리고(NSApp.hide) 대조한 뒤에 deliver 를 부른다(파일 안 순서)
TYPING="$SOURCES/Nook/TypingController.swift"
KEY_LIST="$(grep -rnE --include='*.swift' 'doCommandBy|insertNewline|NSSearchField' "$SOURCES" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
HIDE_AT="$(grep -n 'NSApp\.hide(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DECIDE_AT="$(grep -n 'InputDecision\.decide(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
GUARD_AT="$(grep -n 'guard decision == \.type else' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DELIVER_AT="$(grep -n 'port\.deliver(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DELIVERS="$(grep -c 'port\.deliver(' "$TYPING" 2>/dev/null || true)"
if [ ! -e "$SOURCES/Nook/PickerController.swift" ] && [ ! -e "$SOURCES/NookCore/PickerFlow.swift" ] && [ -z "$KEY_LIST" ] \
  && [ -n "$HIDE_AT" ] && [ -n "$DECIDE_AT" ] && [ -n "$GUARD_AT" ] && [ -n "$DELIVER_AT" ] && [ "$DELIVERS" = "1" ] \
  && [ "$HIDE_AT" -lt "$DECIDE_AT" ] && [ "$DECIDE_AT" -lt "$GUARD_AT" ] && [ "$GUARD_AT" -lt "$DELIVER_AT" ]; then
  ok "입력 전용 목록 윈도우와 키보드 입력 경로가 없고, 입력은 윈도우를 내리고 앞 앱 대조 뒤에만 포트로 넘김"
else
  fail "입력 전용 목록 · 키보드 입력 경로가 남았거나 앞 앱 대조 순서가 다르다: hide=$HIDE_AT decide=$DECIDE_AT guard=$GUARD_AT deliver=$DELIVER_AT($DELIVERS)"; echo "$KEY_LIST"
fi

# 19. 입력 · 복사로 진입 목적을 이루면 윈도우를 닫는다 (#1507 유저 플로우 1 · 2). 닫지 않으면 비밀을 꺼낸 뒤에도 관리 화면이 남는다.
APPD="$SOURCES/Nook/AppDelegate.swift"
COPY_BODY="$(awk '/private func copyField\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
CLOSE_BODY="$(awk '/private func closeAfterPurpose\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
if grep -q 'typing.onTyped = .*closeAfterPurpose' "$APPD" 2>/dev/null && printf '%s' "$COPY_BODY" | grep -q 'closeAfterPurpose()' \
  && grep -q 'onTyped?()' "$SOURCES/Nook/TypingController.swift" 2>/dev/null \
  && printf '%s' "$CLOSE_BODY" | grep -q 'itemViewWindow?.dismiss()' \
  && printf '%s' "$CLOSE_BODY" | grep -q 'settingsWindow?.window?.close()' \
  && printf '%s' "$CLOSE_BODY" | grep -q 'typing.forget()'; then
  ok "입력 · 복사를 마치면 조회 화면과 관리 윈도우를 닫는다"
else
  fail "입력 · 복사 뒤 윈도우를 닫지 않는다"
fi

# 20. 하위 진입(수정 · 참조 추가)은 같은 항목끼리 함께 열지 않고, 저장 없이 닫으면 연 조회 화면으로 돌아간다 (#1507 유저 플로우 3 · 4).
#     판정 함수(SameItemWindows)는 단위 테스트가 보고, 여기서는 두 진입이 그 판정을 거치는지와 돌아가는 배선을 본다.
EDIT_BODY="$(awk '/private func editItem\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
REF_BODY="$(awk '/private func openReference\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
RETURNS=1
for W in RegisterWindowController ReferenceWindowController; do
  WB="$(awk '/func windowWillClose\(/{f=1} f{print} f&&/^    }/{exit}' "$SOURCES/Nook/$W.swift" 2>/dev/null)"
  printf '%s' "$WB" | grep -q 'onCancelled?(id)' || RETURNS=0
  WF="$SOURCES/Nook/$W.swift"
  grep -q 'window.delegate = self' "$WF" || RETURNS=0
  # 열 때 돌아갈 항목을 적고, 저장하면 비운다(저장은 onSaved 가 조회 화면을 연다)
  PB="$(awk '/    func present\(/{f=1} f{print} f&&/^    }/{exit}' "$WF")"
  printf '%s' "$PB" | grep -Eq 'returnItemID = (itemID|form\.editingID)' || RETURNS=0
  grep -B2 'onSaved?(' "$WF" | grep -q 'returnItemID = nil' || RETURNS=0
done
# 참조 추가의 Touch ID 취소는 저장하지 않고 닫는다(닫히면 조회 화면으로 돌아간다)
grep -A3 '"not-confirmed"' "$SOURCES/Nook/ReferenceWindowController.swift" | grep -q 'window?.close()' || RETURNS=0
if printf '%s' "$EDIT_BODY" | grep -q 'SameItemWindows.conflicts(open: reference.openItemID' \
  && printf '%s' "$REF_BODY" | grep -q 'SameItemWindows.conflicts(open: editor.openItemID' \
  && [ "$(grep -c 'onCancelled = { \[weak self\] id in self?.openItem(id) }' "$APPD")" -eq 2 ] && [ "$RETURNS" -eq 1 ]; then
  ok "같은 항목의 하위 진입은 함께 열지 않고, 취소하면 조회 화면으로 돌아간다"
else
  fail "하위 진입의 같은 항목 판정 또는 조회 화면 복귀 배선이 없다"
fi

# 21. 설계 시나리오마다 확인하는 것이 있다 (DESIGN.md 「시나리오 확인」, #1514). 설계에 동작을 더하고 테스트를 빠뜨려도 다른 신호가 없다.
#     그림의 종료 · 계속 지점에 번호가 있고, 번호마다 표에 줄이 있고, 표가 가리키는 테스트 · 자체 점검이 실제로 있는지 본다.
#     테스트가 통과하는지는 1번이 본다.
if SCENARIO_GAPS="$(python3 -I - "$PKG" "$0" <<'PY'
import re, sys
pkg, selftest = sys.argv[1:]
design = open(f"{pkg}/DESIGN.md", encoding="utf-8").read()
tests = open(f"{pkg}/Tests/NookCoreTests/ScenarioTests.swift", encoding="utf-8").read()
checks = set(re.findall(r"^# (\d+)\. ", open(selftest, encoding="utf-8").read(), re.M))
gaps, drawn = [], set()
for title, body in re.findall(r"```mermaid\n---\ntitle: (\d+)\..*?\n---\n(.*?)```", design, re.S):
    for node in re.findall(r"\(\[(.*?)\]\)", body):
        node = node.strip('"')
        if node.startswith("시작"):
            continue
        number = re.match(r"(\d+)-\d+ ", node)
        if not number or number[1] != title:
            gaps.append(f"그림 {title}: 번호가 없거나 다르다: {node}")
        else:
            drawn.add(number[0].strip())
rows = dict(re.findall(r"^\| (\d+-\d+) \|.*\| ([^|]+) \|$", design, re.M))
written = {f"{a}-{b}" for a, b in re.findall(r"func test_시나리오_(\d+)_(\d+)_", tests)}
if not drawn or not rows or not written:
    gaps.append(f"읽지 못했다: 그림 {len(drawn)} · 표 {len(rows)} · 테스트 {len(written)}")
gaps += [f"표에 없는 그림 번호: {n}" for n in sorted(drawn - set(rows))]
promised = set()
for number, means in rows.items():
    for mean in means.strip().split(" · "):
        if mean == "테스트":
            promised.add(number)
        elif mean.startswith("자체 점검 "):
            if mean[6:] not in checks:
                gaps.append(f"{number}: 없는 자체 점검: {mean}")
        elif mean != "사람":
            gaps.append(f"{number}: 모르는 확인: {mean}")
gaps += [f"테스트가 없다: {n}" for n in sorted(promised - written)]
gaps += [f"표가 가리키지 않는 테스트: {n}" for n in sorted(written - promised)]
print("\n".join(gaps))
sys.exit(1 if gaps else 0)
PY
)"; then
  ok "설계 시나리오의 번호마다 테스트 · 자체 점검 · 사람 확인 중 하나가 있다"
else
  fail "설계 시나리오와 확인이 어긋난다:"; echo "$SCENARIO_GAPS"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
