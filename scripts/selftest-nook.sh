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
code_lines() { grep -rnE --include='*.swift' "$1" "${@:2}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true; }  # 주석 줄을 뺀 소스 줄
DIST="$(mktemp -d)"
trap 'rm -rf "$DIST"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "OK   $1"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

# 1. 단위 테스트 (정규화 · 앞 앱 대조 · 마스킹 · 항목 모델 · 금고 파일 봉인 · 회전 · 임시 키체인 왕복)
TEST_LOG="$DIST/swift-test.log"
if (cd "$PKG" && swift test >"$TEST_LOG" 2>&1); then ok "swift test"; else fail "swift test"; fi
grep -E "Executed [0-9]+ tests|error:|failed" "$TEST_LOG" | tail -3

# 2. 애드혹 서명으로 번들 빌드 (build.sh 의 서명 검증 포함). 내는 것은 Nook.app 하나이고 모듈은 그 안에 있다 (#1488).
BUNDLES="$DIST/bundles"
APP="$BUNDLES/Nook.app"
MODULES_IN_APP="$APP/Contents/Resources/Modules"
SECRETS_APP="$MODULES_IN_APP/secrets.nookmodule"
CAPTURE_APP="$MODULES_IN_APP/capture.nookmodule"
mkdir -p "$BUNDLES"
if NOOK_SIGN_ID=- NOOK_DIST="$BUNDLES" bash "$PKG/scripts/build.sh" >"$DIST/build.log" 2>&1 && [ "$(ls -A "$BUNDLES")" = "Nook.app" ]; then
  ok "build.sh (애드혹, Nook.app 하나)"
else
  fail "build.sh (애드혹, Nook.app 하나)"; grep -E "error:|build.sh:" "$DIST/build.log" | head -5
fi

# 3. 하드닝 런타임 플래그 (build.sh 와 따로 본다). 셸과 모든 모듈, Secrets 안의 명령줄 도구(nook, #1468)를 본다. 실행 파일은 앱마다 하나뿐이다.
# 출력을 다 받은 뒤 본다. grep -q 로 바로 물리면 codesign 이 SIGPIPE 로 끝나 pipefail 에 걸린다
has_runtime() { local details; details="$(codesign -d --verbose=4 "$1" 2>&1)"; grep -Eq '^CodeDirectory .*flags=.*runtime' <<<"$details"; }
UNHARDENED=""
for code in "$APP" "$MODULES_IN_APP"/*.nookmodule; do
  has_runtime "$code" && [ "$(ls "$code/Contents/MacOS" 2>/dev/null | grep -c .)" = 1 ] || UNHARDENED="$UNHARDENED ${code##*/}"
done
if [ -z "$UNHARDENED" ]; then
  ok "서명 runtime 플래그 (셸 · 모듈)"
else
  fail "서명 runtime 플래그:$UNHARDENED"
fi
CLI_BIN="$SECRETS_APP/Contents/Helpers/nook"
if has_runtime "$CLI_BIN" && [ "$(ls "$SECRETS_APP/Contents/MacOS" 2>/dev/null)" = "NookSecrets" ] \
  && [ "$(find "$APP" -type d -name Helpers)" = "$SECRETS_APP/Contents/Helpers" ] && codesign --verify --strict "$CLI_BIN" 2>/dev/null; then
  ok "명령줄 도구는 Secrets 의 Contents/Helpers/nook 하나이고 서명 runtime 플래그가 있음"
else
  fail "명령줄 도구가 Secrets 의 Contents/Helpers/nook 에 없거나 runtime 서명이 아니다"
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
#     - Logger 는 AppLog.swift 에 한 번, os_log · NSLog 는 0번이고 두 로그 파일(AppLog · 셸의 ShellLog) 밖에서는 셋 다 쓰지 않는다
#     - AppLog.result 호출의 host 인자는 nil 이나 이미 정규화된 변수 host 뿐이다(여러 줄 호출 포함)
APPLOG="$SOURCES/NookSecrets/AppLog.swift"
FUNCS="$(grep -cE '(^|[^A-Za-z_])func[[:space:]]' "$APPLOG" || true)"
INITS="$(grep -E '^[[:space:]]*([a-z]+[[:space:]]+)*init[?!]?[[:space:]]*\(' "$APPLOG" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ \{.*$//' | sort | tr '\n' '|')"
EXPECTED_INITS='init(_ outcome: KeyTyper.Outcome)|init(error: Error)|init(status: OSStatus)|init(stringLiteral value: StaticString)|'
EXTENSIONS="$(grep -rnE --include='*.swift' 'extension[[:space:]]+(AppLog|LogCode|ShellLog)\b' "$SOURCES" || true)"
LOGGER_IN="$(grep -cE '\bLogger[[:space:]]*\(' "$APPLOG" || true)"
RAW_IN="$(grep -cE '\b(os_log|NSLog)[[:space:]]*\(' "$APPLOG" || true)"
OUTSIDE="$(grep -rnE --include='*.swift' '\bLogger[[:space:]]*\(|\bos_log[[:space:]]*\(|\bNSLog[[:space:]]*\(' "$SOURCES" | grep -vE '/(NookSecrets/AppLog|NookShell/ShellLog)\.swift:' || true)"
CALLS_TOTAL="$(cat "$SOURCES"/NookSecrets/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(/g; print $n')"
CALLS_OK="$(cat "$SOURCES"/NookSecrets/*.swift | perl -0777 -ne 'my $n=()=/AppLog\.result\s*\(\s*"[^"]*"\s*,\s*host:\s*(?:nil|host)\s*,/g; print $n')"
# 셸 로그(ShellLog.swift, #1488)도 같은 모양으로 고정한다: func 하나, 인자는 StaticString · Module? · Code, Code 의 생성자는 정해진 셋.
SHELL_LOG="$SOURCES/NookShell/ShellLog.swift"
SHELL_INITS="$(grep -E '^[[:space:]]*([a-z]+[[:space:]]+)*init[?!]?[[:space:]]*\(' "$SHELL_LOG" 2>/dev/null | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ \{.*$//' | sort | tr '\n' '|')"
SHELL_LOG_OK=0
if [ "$(grep -cE '(^|[^A-Za-z_])func[[:space:]]' "$SHELL_LOG" 2>/dev/null)" = "1" ] \
  && grep -Eq 'static func result\(_ action: StaticString, _ module: Module\? = nil, code: Code\)' "$SHELL_LOG" \
  && [ "$SHELL_INITS" = 'init(error: Error)|init(status: OSStatus)|init(stringLiteral text: StaticString)|' ] \
  && grep -Eq '^[[:space:]]*let text: String' "$SHELL_LOG" && ! grep -Eq '\bvar text\b|ExpressibleByStringInterpolation' "$SHELL_LOG" \
  && [ "$(grep -cE '\bLogger[[:space:]]*\(' "$SHELL_LOG")" = "1" ] && ! grep -Eq '\b(os_log|NSLog)[[:space:]]*\(' "$SHELL_LOG"; then
  SHELL_LOG_OK=1
fi
if [ "$FUNCS" = "1" ] && [ "$SHELL_LOG_OK" = "1" ] \
  && grep -Eq 'static func result\(_ action: StaticString, host: HostName\?, code: LogCode\)' "$APPLOG" \
  && [ "$INITS" = "$EXPECTED_INITS" ] \
  && grep -Eq '^[[:space:]]*let text: String' "$APPLOG" && ! grep -Eq '\bvar text\b' "$APPLOG" \
  && ! grep -q 'ExpressibleByStringInterpolation' "$APPLOG" \
  && [ -z "$EXTENSIONS" ] && [ "$LOGGER_IN" = "1" ] && [ "$RAW_IN" = "0" ] && [ -z "$OUTSIDE" ] \
  && [ "$CALLS_TOTAL" -gt 0 ] && [ "$CALLS_TOTAL" = "$CALLS_OK" ]; then
  ok "앱 로그 통로가 허용 목록과 같음 (Secrets · 셸)"
else
  fail "앱 로그 통로가 허용 목록과 다르다: func=$FUNCS init=$INITS Logger=$LOGGER_IN raw=$RAW_IN calls=$CALLS_OK/$CALLS_TOTAL 셸=$SHELL_LOG_OK($SHELL_INITS)"; echo "$EXTENSIONS$OUTSIDE"
fi

# 4c. 하위 앱은 모두 삭제 약속을 지킨다 (docs/removal-policy.md, #1565). 빠진 앱은 지워도 데이터가 남는다.
REMOVAL_GAPS=""
for code in "$MODULES_IN_APP"/*.nookmodule; do
  exe="$(plutil -extract CFBundleExecutable raw -o - "$code/Contents/Info.plist" 2>/dev/null)"; id="$(basename "$code" .nookmodule)"
  [ "$(plutil -extract NookRemovesData raw -o - "$code/Contents/Info.plist" 2>/dev/null)" = true ] || REMOVAL_GAPS="$REMOVAL_GAPS $id:번들표시"
  grep -q "^ModuleRemoval.runIfRequested(\.$id" "$SOURCES/$exe/main.swift" 2>/dev/null || REMOVAL_GAPS="$REMOVAL_GAPS $id:main"
  grep -qi "^| $id | " "$PKG/docs/removal-policy.md" 2>/dev/null || REMOVAL_GAPS="$REMOVAL_GAPS $id:정책서"
done
if [ -z "$REMOVAL_GAPS" ] && [ -f "$APP/Contents/Resources/uninstall.sh" ]; then ok "하위 앱이 모두 삭제 정책을 따름"; else fail "삭제 정책을 따르지 않는 앱:$REMOVAL_GAPS"; fi

# 5. 클립보드는 SecretClipboard.swift 한 자리에서만 쓴다 (ADR-0051 예외, #1422, #1466).
#    입구는 허용 목록이다: 암호 생성기가 만든 새 암호(copyGenerated, #1571) · 조회 화면에서 고른 금고 항목의 텍스트 필드(copyField, #1507) · 새 금고의 복구 코드(copyRecoveryCode, #1488) ·
#    입력 흐름의 파일 키 붙여 넣기(placeForPaste, 2초 뒤 지움) · 등록 화면의 「붙여 넣기로 추가」(takeFileKeyText, 읽은 뒤 지움) (#1544).
#    팝오버 회전이 없어져 보류 값 복사(copyPending)는 제외했다(#1472). 그 자리는 숨김 표시를 달고 지운다. 읽기는 takeFileKeyText 한 줄뿐이다.
CLIP="$SOURCES/NookSecrets/SecretClipboard.swift"
#    화면 캡처는 이미지만 쓴다(NookCaptureKit/CaptureOutput.swift 한 자리, setData 하나 · 읽기 없음, #1488). 금고를 쓰는 코드와 프로세스가 달라 비밀 값에 닿지 않는다.
PASTEBOARD="$(grep -rln --include='*.swift' 'NSPasteboard' "$SOURCES" | grep -vE '/NookSecrets/SecretClipboard.swift$|/NookCaptureKit/CaptureOutput.swift$' || true)"
CAPTURE_CLIP="$SOURCES/NookCaptureKit/CaptureOutput.swift"
CAPTURE_WRITES="$(grep -cE 'setData\(png, forType: \.png\)' "$CAPTURE_CLIP" 2>/dev/null || true)"
CAPTURE_OTHER="$(grep -nE 'setString|writeObjects|string\(forType|readObjects|data\(forType|propertyList\(forType|pasteboardItems' "$CAPTURE_CLIP" 2>/dev/null || true)"
CAPTURE_IMPORTS="$(grep -rnE --include='*.swift' 'import Nook(Core|Keychain)' "$SOURCES/NookCapture" "$SOURCES/NookCaptureKit" || true)"
CLIP_READ="$(grep -nE 'string\(forType|readObjects|data\(forType|propertyList\(forType|pasteboardItems' "$CLIP" 2>/dev/null | grep -vxE '[0-9]+:        guard let text = board\.string\(forType: \.string\), !text\.isEmpty else \{ return nil \}' || true)"
# 읽은 자리 바로 다음 줄이 지우기여야 한다. 읽기만 하고 남기면 키가 클립보드에 그대로 있다.
CLIP_TAKE="$(grep -A1 -E 'guard let text = board\.string\(forType: \.string\)' "$CLIP" 2>/dev/null | grep -c 'board.clearContents()' || true)"
# 문자열을 받는 함수는 private 이어야 한다. 화면에 입력 중인 값(String)을 넘길 길이 없게 한다.
CLIP_OPEN="$(grep -nE 'func[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*:[[:space:]]*String' "$CLIP" 2>/dev/null | grep -v 'private' || true)"
# private 이 아닌 함수의 시그니처가 허용 목록과 같아야 한다. 입구가 하나 더 생기면 여기서 걸린다.
CLIP_ENTRIES="$(grep -E '^[[:space:]]*static func' "$CLIP" 2>/dev/null | sed -E 's/^[[:space:]]+//; s/[[:space:]]*\{.*$//' | sort | tr '\n' '|')"
EXPECTED_CLIP_ENTRIES='static func copyField(_ field: ResolvedField)|static func copyGenerated(_ session: GeneratorSession)|static func copyRecoveryCode(_ code: RecoveryCode)|static func placeForPaste(_ step: TypingStep)|static func takeFileKeyText() -> String?|'
if [ -z "$PASTEBOARD$CAPTURE_OTHER$CAPTURE_IMPORTS" ] && [ "$CAPTURE_WRITES" = "1" ] && [ -f "$CLIP" ] && grep -q 'org.nspasteboard.ConcealedType' "$CLIP" \
  && grep -q 'clearAfter: TimeInterval = 60' "$CLIP" && grep -q 'changeCount == written' "$CLIP" && grep -q 'clearContents()' "$CLIP" \
  && grep -q 'clearAfterPaste: TimeInterval = 2' "$CLIP" \
  && [ -z "$CLIP_READ" ] && [ "$CLIP_TAKE" = "1" ] && [ -z "$CLIP_OPEN" ] && [ "$CLIP_ENTRIES" = "$EXPECTED_CLIP_ENTRIES" ]; then
  ok "클립보드는 허용한 입구만 (새 암호 · 금고 필드 · 새 복구 코드 · 파일 키 붙여 넣기 · 붙여 넣기로 추가, 숨김 표시 · 지움 · 읽은 뒤 지움), 캡처는 이미지만 쓰고 금고 코드와 떨어져 있음"
else
  fail "클립보드 사용이 예외 밖이다: entries=$CLIP_ENTRIES"; echo "$PASTEBOARD$CLIP_READ$CLIP_OPEN$CAPTURE_OTHER$CAPTURE_IMPORTS"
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

# 9. 빌드 산출물(번들 · 컴파일 캐시)의 기본 자리는 소스 폴더 밖이다. 사람이 받아 둔 레포에 산출물을 남기지 않는다.
#    swift build 호출(앱 · 명령줄 도구 · 경로 조회)은 모두 같은 컴파일 캐시 자리를 쓴다.
BUILD_SH="$PKG/scripts/build.sh"
SWIFT_BUILDS="$(grep -cE '^[^#]*swift build' "$BUILD_SH")"
if grep -qF 'DIST="${NOOK_DIST:-$HOME/Library/Caches/Nook/dist}"' "$BUILD_SH" \
  && [ "$SWIFT_BUILDS" -ge 2 ] && [ "$(grep -cE '^[^#]*swift build.*--scratch-path "\$SCRATCH"' "$BUILD_SH")" -eq "$SWIFT_BUILDS" ]; then
  ok "빌드 산출물 기본 자리가 설치본 밖"
else
  fail "build.sh 의 번들 · 컴파일 캐시 기본 자리가 설치본 밖이 아니다"
fi

# 10. 에이전트 XPC 리스너는 AgentListener.swift 한 곳에서만 만들고, 연결 서명 요건을 건 뒤에 연다 (ADR-0053 실측 3, #1468).
#     요건을 만들 수 없으면(애드혹) 열지 않는 분기가 있어야 한다.
AGENT_LISTENER="$SOURCES/NookSecrets/AgentListener.swift"
LISTENERS="$(grep -rnE --include='*.swift' 'NSXPCListener[[:space:]]*\(' "$SOURCES" | grep -v '/NookSecrets/AgentListener.swift:' || true)"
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
LAUNCH_PATTERN='withApplicationAt|openApplication|com\.apple\.Terminal|NSAppleScript|OSAScript|launchctl|open\(URL\(fileURLWithPath|(install|modules)\.sh|update\.(sh|command)|/scripts/'
#     예외는 설치된 모듈을 여는 ModuleLauncher.swift 의 호출 한 줄이고 11b 가 본다. 모듈 설치 · 제거도 ModuleRequest 로 요청만 쓴다 (#1488).
LAUNCHES="$(grep -rnE --include='*.swift' "$LAUNCH_PATTERN" "$SOURCES" | grep -vE '/NookShell/ModuleLauncher\.swift:[0-9]+:.*openApplication\(at: NookPaths\.app\(module\)' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
if [ -z "$LAUNCHES" ] && grep -q 'UpdateTrigger()\.submit(' "$SOURCES/NookShell/AppUpdater.swift" 2>/dev/null \
  && grep -rqE --include='*.swift' '(^|[^A-Za-z])ModuleRequest\(' "$SOURCES/NookShell"; then
  ok "앱은 설치 명령 · 터미널을 띄우지 않고 업데이트 · 모듈 작업을 깨우기만 함"
else
  fail "앱 소스에 설치 명령 · 터미널 실행이 있거나 트리거 쓰기가 없다:"; echo "$LAUNCHES"
fi

# 11b. 모듈은 각자 별도 앱이고 셸이 연다 (#1488). 번들 ID 가 다르고 Nook 번들 밖에서 떠야 화면 녹화 권한이 셸 · 금고 앱에 붙지 않는다.
#      - 여는 자리는 ModuleLauncher.swift 하나이고, 여는 호출은 하나 · 대상은 설치 자리의 앱(NookPaths.app)뿐이다. 캡처는 셸이 시작할 때 대기로 띄운다
#      - 셸 번들 안에 .app 이 없다. 있으면 설치하지 않은 모듈이 앱으로 등록되고, 그 안에서 뜨면 권한이 「Nook」으로 올라간다
#      - 신호 이름은 ModuleSignal.swift 한 곳에만 있다. 두 프로세스에 따로 적으면 달라져도 오류가 없다
#      - 캡처 앱은 번들 ID 가 따로이고, 화면 캡처 API 는 NookCapture 밖에 없다(runtime 서명은 3 이 본다). 셸과 모든 모듈에 아이콘이 있다
LAUNCHER="$SOURCES/NookShell/ModuleLauncher.swift"
NESTED_APPS="$(find "$APP/Contents" -name '*.app' 2>/dev/null)"
CAPTURE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CAPTURE_APP/Contents/Info.plist" 2>/dev/null || true)"
RAW_SIGNALS="$(grep -rnE --include='*.swift' 'Notification\.Name\("io\.github|postNotificationName' "$SOURCES" | grep -v '/NookModules/ModuleSignal.swift:' || true)"
CAPTURE_API="$(grep -rnE --include='*.swift' 'ScreenCaptureKit|CG(Request|Preflight)ScreenCaptureAccess|CGWindowListCreateImage' "$SOURCES" | grep -vE '/NookCapture(Kit)?/' || true)"
NO_ICON=""; for code in "$APP" "$MODULES_IN_APP"/*.nookmodule; do [ -s "$code/Contents/Resources/AppIcon.icns" ] || NO_ICON="$NO_ICON ${code##*/}"; done
# 아이콘이 서로 같으면 Dock · 권한 목록에서 앱이 구분되지 않는다.
SAME_ICON="$(find "$APP" -name AppIcon.icns -exec shasum {} + | cut -d" " -f1 | sort | uniq -d)"; [ -z "$SAME_ICON" ] || NO_ICON="$NO_ICON 같은아이콘"
if [ "$(grep -cE 'openApplication\(|NSWorkspace\.shared\.open\(' "$LAUNCHER" 2>/dev/null)" = "1" ] \
  && grep -qF 'openApplication(at: NookPaths.app(module)' "$LAUNCHER" && grep -qF '"--standby"' "$LAUNCHER" \
  && grep -qF 'ModuleLauncher.standby(' "$SOURCES/NookShell/ShellDelegate.swift" \
  && grep -rqF 'ModuleSignal.open.observe(.capture)' "$SOURCES/NookCaptureKit" \
  && [ -z "$NESTED_APPS$RAW_SIGNALS$CAPTURE_API$NO_ICON" ] && [ "$CAPTURE_ID" = "io.github.idean3885.nook.capture" ]; then
  ok "모듈은 별도 앱이고 여는 자리 · 신호 이름이 한 곳, 화면 캡처 API 는 캡처 앱에만 있음 · 앱 아이콘 있음"
else
  fail "모듈 앱 분리 · 여는 자리 · 신호 이름 · 앱 아이콘이 어긋난다: id=$CAPTURE_ID 아이콘 없음:${NO_ICON:- 없음}"; echo "$CAPTURE_API$NESTED_APPS$RAW_SIGNALS"
fi

# 12. 업데이트 작업 (#1470, #1525). 로컬에 만든 가짜 릴리즈와 가짜 설치 명령으로 업데이트 스크립트를 실제로 돌린다.
#     HOME 을 임시 폴더로 바꿔 실제 설정 폴더 · 설치된 앱을 건드리지 않는다.
#     - 성공: 트리거를 지우고, 태그의 소스(같은 이름의 브랜치가 아님)로 설치하고, 도는 동안 running · 끝나면 succeeded, 받은 것을 지운다
#     - 실패: 설치 명령의 종료 코드로 failed
#     - 설치하지 않음: 없는 태그(download-failed) · 요청과 다른 버전(version-mismatch) · 설치된 것보다 높지 않은 버전(not-newer) · 모양이 다른 태그(bad-request)
#     - 사람의 curl 설정을 쓰지 않는다
#     - 트리거 없음(지운 변경으로 다시 뜸): 상태를 건드리지 않는다
#     받을 곳은 스크립트에 고정되어 있고, install.sh 의 작업 등록은 트리거를 보고(WatchPaths) 로그로 내보내며 RunAtLoad · KeepAlive 가 없고, 작업 안에서는 자기 등록을 내리지 않는다.
UPDATE_SH="$PKG/scripts/update.sh"
FAKE_HOME="$(cd "$DIST" && pwd -P)/home"
SUPPORT_DIR="$FAKE_HOME/Library/Application Support/Nook"
RELEASES="$FAKE_HOME/releases"; FAKE_APP="$FAKE_HOME/Nook.app"; FAKE_TMP="$FAKE_HOME/tmp"
mkdir -p "$SUPPORT_DIR" "$RELEASES" "$FAKE_APP/Contents" "$FAKE_TMP"
publish() {  # publish <tags|heads> <이름> <앱 버전> <표시> → GitHub 의 소스 묶음과 같은 자리 · 같은 모양(맨 위 폴더 하나)
  local tree="$FAKE_HOME/tree"; rm -rf "$tree"; mkdir -p "$tree/repo-$2/apps/nook/scripts" "$RELEASES/archive/refs/$1"
  printf '%s\n' "$3" > "$tree/repo-$2/apps/nook/VERSION"; echo "# $4" > "$tree/repo-$2/apps/nook/scripts/install.sh"
  tar -czf "$RELEASES/archive/refs/$1/$2.tar.gz" -C "$tree" "repo-$2"
}
publish tags v10.11.0 0.11.0 old
publish tags v10.12.0 0.12.0 release
publish heads v10.12.0 0.12.0 branch; publish heads trick 0.12.0 branch
publish heads v10.14.0 0.14.0 branch-only   # 태그 없이 브랜치만 있다
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>0.11.5</string></dict></plist>' > "$FAKE_APP/Contents/Info.plist"
# 사람의 curl 설정이 쓰이면 파일 주소를 쓸 수 없어 받기가 실패한다.
printf 'proto = "=https"\n' > "$FAKE_HOME/.curlrc"
FAKE_OK="$DIST/fake-install-ok"; FAKE_FAIL="$DIST/fake-install-fail"; SEEN="$DIST/fake-install-seen"
cat > "$FAKE_OK" <<FAKE
#!/usr/bin/env bash
{ echo "source=\$(cat "\$1/scripts/install.sh")"; echo "job=\${NOOK_UPDATE_JOB:-}"; echo "stage=\$(cat "\$NOOK_UPDATE_STAGE")"; [ -e "$SUPPORT_DIR/update-request" ] && echo trigger=present || echo trigger=absent
  cat "$SUPPORT_DIR/update-status.json"; } > "$SEEN"
exit 0
FAKE
printf '#!/usr/bin/env bash\necho ran > "%s"\nexit 3\n' "$SEEN" > "$FAKE_FAIL"
chmod +x "$FAKE_OK" "$FAKE_FAIL"
request() {  # request <태그> <버전>
  printf '{"requestedAt":"2027-01-15T08:00:00Z","tag":"%s","version":"%s"}' "$1" "$2" > "$SUPPORT_DIR/update-request"
}
run_update() {  # run_update <가짜 설치 명령>
  rm -f "$SEEN"
  HOME="$FAKE_HOME" TMPDIR="$FAKE_TMP" NOOK_UPDATE_REPOSITORY="file://$RELEASES" NOOK_UPDATE_APP="$FAKE_APP" NOOK_UPDATE_INSTALL="$1" \
    bash "$UPDATE_SH" >>"$DIST/update.out" 2>&1
}
status_has() { grep -q "$1" "$SUPPORT_DIR/update-status.json" 2>/dev/null; }
not_installed() { [ ! -e "$SEEN" ] && status_has '"state":"failed"' && status_has "\"reason\":\"$1\""; }
UPDATE_FAILS=""
request v10.12.0 0.12.0; run_update "$FAKE_OK"
grep -qx 'source=# release' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:태그소스"
grep -qx 'job=1' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:작업표시"
grep -qx 'stage=downloading' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:단계"
{ grep -q '^  report_stage signing$' "$PKG/scripts/install.sh" && grep -q '^report_stage installing$' "$PKG/scripts/install.sh"; } || UPDATE_FAILS="$UPDATE_FAILS 단계:서명·설치"
grep -qx 'trigger=absent' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:트리거남음"
grep -q '"state":"running"' "$SEEN" 2>/dev/null || UPDATE_FAILS="$UPDATE_FAILS 성공:running없음"
{ status_has '"state":"succeeded"' && status_has '"request":"2027-01-15T08:00:00Z"' && status_has '"exitCode":0' \
  && status_has "\"log\":\"$FAKE_HOME/Library/Logs/Nook/update.log\""; } || UPDATE_FAILS="$UPDATE_FAILS 성공:상태"
request v10.12.0 0.12.0; run_update "$FAKE_FAIL"
{ status_has '"state":"failed"' && status_has '"exitCode":3' && status_has '"reason":"install-failed"'; } || UPDATE_FAILS="$UPDATE_FAILS 실패:상태"
request v10.13.0 0.13.0; run_update "$FAKE_OK"; not_installed download-failed || UPDATE_FAILS="$UPDATE_FAILS 없는태그"
request v10.14.0 0.14.0; run_update "$FAKE_OK"; not_installed download-failed || UPDATE_FAILS="$UPDATE_FAILS 태그아닌브랜치"
request v10.12.0 0.13.0; run_update "$FAKE_OK"; not_installed version-mismatch || UPDATE_FAILS="$UPDATE_FAILS 다른버전"
request v10.11.0 0.11.0; run_update "$FAKE_OK"; not_installed not-newer || UPDATE_FAILS="$UPDATE_FAILS 낮은버전"
for tag in trick main '--upload-pack=x' 'v10.12.0/../x' ''; do
  request "$tag" 0.12.0; run_update "$FAKE_OK"; not_installed bad-request || UPDATE_FAILS="$UPDATE_FAILS 태그모양:$tag"
done
# Nook 은 바뀌었는데 안의 앱을 바꾸지 못하면 사유가 다르다. 다시 업데이트해서 풀리지 않는다.
FAKE_APPS="$DIST/fake-install-apps"; printf '#!/usr/bin/env bash\nsed -i "" s/0.11.5/0.12.0/ "%s"\nexit 75\n' "$FAKE_APP/Contents/Info.plist" > "$FAKE_APPS"; chmod +x "$FAKE_APPS"
request v10.12.0 0.12.0; run_update "$FAKE_APPS"
{ status_has '"state":"failed"' && status_has '"reason":"apps-failed"'; } || UPDATE_FAILS="$UPDATE_FAILS 안의앱실패"
sed -i "" s/0.12.0/0.11.5/ "$FAKE_APP/Contents/Info.plist"; sed -i "" 's/^exit 75$/exit 1/' "$FAKE_APPS"
request v10.12.0 0.12.0; run_update "$FAKE_APPS"
{ status_has '"state":"failed"' && status_has '"reason":"setup-failed"'; } || UPDATE_FAILS="$UPDATE_FAILS 마무리실패"
{ grep -q '^APP_FETCH_FAILED=76$' "$PKG/scripts/app.sh" && grep -q '^APP_MISMATCH=78$' "$PKG/scripts/app.sh"; } || UPDATE_FAILS="$UPDATE_FAILS 앱종료코드"
{ grep -q '^APPS_FAILED=75$' "$PKG/scripts/install.sh" && grep -q 'exit "$APPS_FAILED"' "$PKG/scripts/install.sh"; } || UPDATE_FAILS="$UPDATE_FAILS 종료코드"
sed -i "" s/0.12.0/0.11.5/ "$FAKE_APP/Contents/Info.plist"
for pair in 76:download-failed 78:app-mismatch; do
  printf '#!/usr/bin/env bash\nexit %s\n' "${pair%%:*}" > "$FAKE_FAIL"
  request v10.12.0 0.12.0; run_update "$FAKE_FAIL"; status_has "\"reason\":\"${pair#*:}\"" || UPDATE_FAILS="$UPDATE_FAILS 사유:$pair"
done
# 이미 돌고 있으면 겹쳐 돌지 않는다.
BEFORE="$(cat "$SUPPORT_DIR/update-status.json")"; mkdir "$SUPPORT_DIR/update.lock"; echo $$ > "$SUPPORT_DIR/update.lock/pid"
request v10.12.0 0.12.0; run_update "$FAKE_OK"
{ [ ! -e "$SEEN" ] && [ "$(cat "$SUPPORT_DIR/update-status.json")" = "$BEFORE" ] && [ -d "$SUPPORT_DIR/update.lock" ]; } || UPDATE_FAILS="$UPDATE_FAILS 겹쳐돎"
rm -rf "$SUPPORT_DIR/update.lock" "$SUPPORT_DIR/update-request"
grep -A6 'if updates.resume() || hasNotes {' "$SOURCES/NookShell/ShellDelegate.swift" | grep -q 'self.open(.home)' || UPDATE_FAILS="$UPDATE_FAILS 다시켜면홈"
# 판정(UpdateWait)은 단위 테스트가 보고, 여기서는 켜져 있는 앱이 그 판정으로 기다림을 끝내는지 본다.
grep -A1 'wait.isLost(progress' "$SOURCES/NookShell/UpdateFlow.swift" | grep -q 'stopWaiting()' || UPDATE_FAILS="$UPDATE_FAILS 기다림끝냄"
# 마친 뒤의 문구를 홈에 두면 지울 때를 놓쳐 계속 남는다. 새 버전 번호로 보인다 (#1562).
grep -q 'updateNotice = "업데이트를 마쳤습니다' "$SOURCES/NookShell/UpdateFlow.swift" && UPDATE_FAILS="$UPDATE_FAILS 마친문구남음"
grep -A1 'action: actions.update)' "$SOURCES/NookShell/ShellPanelView.swift" | grep -q 'buttonKind(.callToAction)' || UPDATE_FAILS="$UPDATE_FAILS 업데이트버튼모양"
grep -q 'IconButton(.refresh, help: "업데이트 확인", action: actions.checkUpdate)' "$SOURCES/NookShell/ShellPanelView.swift" || UPDATE_FAILS="$UPDATE_FAILS 확인아이콘"
{ [ ! -e "$SUPPORT_DIR/update-request" ] && [ ! -e "$SUPPORT_DIR/update.lock" ] && [ ! -e "$SUPPORT_DIR/update-stage" ] && [ -z "$(ls -A "$FAKE_TMP")" ]; } || UPDATE_FAILS="$UPDATE_FAILS 뒷정리"
BEFORE="$(cat "$SUPPORT_DIR/update-status.json" 2>/dev/null)"; run_update "$FAKE_OK"
{ [ ! -e "$SEEN" ] && [ "$(cat "$SUPPORT_DIR/update-status.json" 2>/dev/null)" = "$BEFORE" ]; } || UPDATE_FAILS="$UPDATE_FAILS 트리거없음"
grep -qF 'REPOSITORY="${NOOK_UPDATE_REPOSITORY:-https://github.com/idean3885/claude-ops-agent}"' "$UPDATE_SH" || UPDATE_FAILS="$UPDATE_FAILS 받을곳"
INSTALL_SH="$PKG/scripts/install.sh"
UPDATE_PLIST_BODY="$(sed -n '/<<UPDATE_PLIST$/,/^UPDATE_PLIST$/p' "$INSTALL_SH")"
for key in WatchPaths '$UPDATE_TRIGGER' LimitLoadToSessionType StandardOutPath StandardErrorPath '$UPDATE_SCRIPT'; do
  grep -qF "$key" <<<"$UPDATE_PLIST_BODY" || UPDATE_FAILS="$UPDATE_FAILS 등록:$key"
done
grep -qE 'RunAtLoad|KeepAlive' <<<"$UPDATE_PLIST_BODY" && UPDATE_FAILS="$UPDATE_FAILS 등록:RunAtLoad·KeepAlive"
grep -q 'if \[ "${NOOK_UPDATE_JOB:-}" = 1 \]; then' "$INSTALL_SH" || UPDATE_FAILS="$UPDATE_FAILS 등록:작업안분기"
if [ -z "$UPDATE_FAILS" ]; then
  ok "업데이트 작업: 공개 릴리즈의 태그만 받아 더 높은 버전만 설치 · running → succeeded/failed · 받은 것 지움 · 재발화 무시 · 등록 모양"
else
  fail "업데이트 작업:$UPDATE_FAILS"; tail -5 "$DIST/update.out" 2>/dev/null
fi

# 13. 화면 디자인 (#1474). 화면 코드(셸 · Secrets)와 공통 부품(NookUI 중 Tokens.swift 밖)은 여백 · 간격 · 모서리 · 글꼴 크기를 토큰 이름으로만 쓴다.
#     숫자를 직접 쓰면 화면마다 값이 어긋나도 컴파일 · 테스트에 신호가 없다. 주석 줄은 보지 않는다.
#     프레임 치수(윈도우 폭 · 목록 최대 높이 · 점 크기)는 화면 고유 레이아웃이라 보지 않는다(docs/design/screens.md).
#     카드 재질(SwiftUI 재질)은 NookUI/GlassCard.swift 한 곳에만 있고, 시스템 유리 효과(glassEffect)는 어디에도 쓰지 않는다
#     (내용 카드에 걸면 크기가 바뀔 때 배경이 사라지고 뒤 글자가 비쳤다, #1474).
UI_PARTS="$SOURCES/NookUI"
SCREENS=("$SOURCES/NookShell" "$SOURCES/NookSecrets" "$UI_PARTS")
RAW_NUMBER='\.padding\([^)]*[0-9]|spacing:[[:space:]]*[0-9]|[Rr]adius:[[:space:]]*[0-9]|size:[[:space:]]*[0-9]|NSEdgeInsets\([^)]*[0-9]'
RAW_NUMBERS="$(grep -rnE --include='*.swift' "$RAW_NUMBER" "${SCREENS[@]}" | grep -v "^$UI_PARTS/Tokens.swift:" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
GLASS='\.glassEffect[[:space:]]*\(|\.(ultraThin|thin|regular|thick|ultraThick|bar)Material\b'
GLASS_OUTSIDE="$(grep -rnE --include='*.swift' "$GLASS" "${SCREENS[@]}" | grep -v "^$UI_PARTS/GlassCard.swift:" || true)"
GLASS_EFFECT="$(grep -rnE --include='*.swift' '\.glassEffect[[:space:]]*\(' "${SCREENS[@]}" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
# 가로선은 공통 부품 SeparatorLine 하나로만 그린다 (#1552). 화면마다 Divider() 를 쓰면 두께 · 색 · 끝 모양이 갈린다.
RAW_DIVIDER="$(grep -rnE --include='*.swift' '\bDivider[[:space:]]*\(' "${SCREENS[@]}" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
grep -q 'public struct SeparatorLine' "$UI_PARTS/Components.swift" 2>/dev/null || RAW_DIVIDER="$RAW_DIVIDER SeparatorLine 부품 없음"
# 스크롤은 공통 부품 ScrollArea 하나로만 만든다 (#1552). 화면마다 ScrollView 를 쓰면 막대 · 가장자리 흐림이 갈리고, 막대가 폭을 흔든다.
RAW_SCROLL="$(grep -rnE --include='*.swift' '\bScrollView[[:space:]]*[({]' "${SCREENS[@]}" | grep -v "^$UI_PARTS/ScrollArea.swift:" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
# 상태 점은 공통 부품 StatusDot 하나로만 그린다 (#1552). 화면마다 Circle() 에 색 · 크기를 두면 신호등 색이 갈린다.
RAW_DOT="$(grep -rnE --include='*.swift' '\bCircle[[:space:]]*\(' "${SCREENS[@]}" | grep -v "^$UI_PARTS/" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
RAW_DIVIDER="$RAW_DIVIDER$RAW_SCROLL$RAW_DOT"
if [ -f "$UI_PARTS/Tokens.swift" ] && [ -z "$RAW_NUMBERS" ] && [ -z "$GLASS_OUTSIDE" ] && [ -z "$GLASS_EFFECT" ] && [ -z "$RAW_DIVIDER" ]; then
  ok "화면 코드는 토큰 이름만 쓰고 재질은 카드 부품 한 곳, 시스템 유리 효과 없음, 가로선은 SeparatorLine · 스크롤은 ScrollArea · 상태 점은 StatusDot 하나"
else
  fail "화면 코드에 숫자 직접 사용 · 카드 밖 유리 효과 · 공통 부품 밖 가로선 · 스크롤 · 상태 점:"; echo "$RAW_NUMBERS$GLASS_OUTSIDE$GLASS_EFFECT$RAW_DIVIDER"
fi

# 13b. 테두리 없는 버튼에는 모두 호버 배경이 있다 (docs/design/screens.md, #1488). 빠져도 컴파일 · 테스트에 신호가 없다.
#      셸 · Secrets · 공통 부품은 .buttonStyle(.plain) 바로 다음 줄이 호버 부품이고, Nook Capture 는 NSButton 을 직접 만들지 않는다.
HOVER_MISSING="$(find "${SCREENS[@]}" -name '*.swift' -exec awk '
  FNR == 1 { plain = 0 }
  plain { if ($0 !~ /\.(hoverHighlight|textButtonHover)\(\)/) print FILENAME ":" FNR - 1; plain = 0 }
  /\.buttonStyle\(\.(plain|borderless)\)/ { plain = 1 }' {} +)"
HOVER_MISSING="$HOVER_MISSING$(grep -rnE --include='*.swift' 'NSButton\([^)]+\)' "$SOURCES/NookCaptureKit" || true)"
# 메뉴 항목(MenuItem)은 macOS 메뉴가 그려 뺀다(#1558).
# 글자 버튼도 모두 .buttonKind 를 거쳐 호버 음영을 받는다 (#1552). 아이콘 · 토글 부품과 테두리 없는 버튼(.plain)은 위에서 본다.
HOVER_MISSING="$HOVER_MISSING$(find "${SCREENS[@]}" -name '*.swift' -exec awk '
  FNR == 1 { open = 0 }
  open && /\.buttonKind\(|\.buttonStyle\(\.(plain|borderless)\)/ { open = 0 }
  open && FNR - start > 8 { print FILENAME ":" start; open = 0 }
  /(^|[^A-Za-z])Button\(/ && !/(IconButton|HoverButton|ToggleIcon)\(/ && !/\/\/ 메뉴 항목$/ { if (open) print FILENAME ":" start; open = !/\.buttonKind\(|\.buttonStyle\(\.(plain|borderless)\)/; start = FNR }
  END { if (open) print FILENAME ":" start }' {} +)"
# 버튼 크기는 ButtonSize 하나다 (#1571). 화면에서 크기를 따로 정하면 나란히 놓인 버튼의 높이가 달라진다. 진행 표시(ProgressView)는 버튼이 아니다.
HOVER_MISSING="$HOVER_MISSING$(find "$SOURCES" -name '*.swift' -exec awk '
  FNR == 1 { before = "" }
  /\.controlSize\(/ && !/controlSize\(ButtonSize\./ && before !~ /ProgressView\(/ && !/ProgressView\(/ { print FILENAME ":" FNR " 버튼 크기" }
  { before = $0 }' {} +)"
# 글자를 누르면 펼쳐지는 메뉴는 textMenuLook 으로 버튼과 같은 크기를 받는다. 모양을 직접 정하면 크기가 빠진다.
HOVER_MISSING="$HOVER_MISSING$(grep -rn --include='*.swift' '\.menuStyle(' "$SOURCES" | grep -v 'controlSize(ButtonSize\.' || true)"
MENUS="$(grep -rhE --include='*.swift' '(^|[^A-Za-z])Menu\(' "$SOURCES" | grep -vcE '^[[:space:]]*//' || true)"
[ "$MENUS" = "$(grep -rh --include='*.swift' '\.textMenuLook()' "$SOURCES" | grep -vcE '^[[:space:]]*//' || true)" ] || HOVER_MISSING="$HOVER_MISSING 글자 메뉴 모양"
if [ -z "$HOVER_MISSING" ] && grep -q 'HoverStyle.opacity' "$UI_PARTS/Tokens.swift" \
  && grep -q 'HoverStyle.opacity' "$SOURCES/NookCaptureKit/HoverButton.swift"; then
  ok "테두리 없는 버튼과 글자 버튼은 모두 공통 호버와 같은 크기를 쓴다 (셸 · Secrets · Capture)"
else
  fail "호버가 없거나 크기를 따로 정한 버튼:"; echo "$HOVER_MISSING"
fi

# 13e. 항목 줄은 누르지 않고, 상세로 가는 길은 줄마다 보이는 「상세 · 수정」 버튼이다 (docs/design/screens.md, #1552).
#     「입력」 버튼이 있는 줄은 눌러 볼 생각을 하지 않아, 줄 클릭으로 두면 상세 · 수정이 숨는다.
LINE_FILE="$SOURCES/NookSecrets/ItemListLine.swift"
if grep -q 'IconButton(\.detail, help: "상세 · 수정")' "$LINE_FILE" && ! grep -qE 'Button \{ open\(|\.contentShape\(' "$LINE_FILE" \
  && grep -q 'case detail = "square.and.pencil"' "$SOURCES/NookDesign/ActionIcon.swift"; then
  ok "항목 줄은 상세 · 수정 버튼으로 들어가고 줄 자체는 누르지 않는다"
else
  fail "항목 줄에 상세 · 수정 버튼이 없거나 줄을 누르는 자리가 남아 있다"
fi

# 13f. 모든 앱 화면의 톱니바퀴는 셸이 settings 신호를 보내고, 각 앱이 그 신호로 자기 설정을 연다 (#1552).
#     신호 구독이 빠지면 톱니바퀴를 눌러도 아무 일이 없는데 화면 · 빌드 · 단위 테스트에는 신호가 없다.
SHELL_SRC="$SOURCES/NookShell"
if grep -q 'deliver(\.settings, to:' "$SHELL_SRC/ShellDelegate.swift" \
  && grep -q 'IconButton(\.settings' "$SHELL_SRC/ShellPanelView.swift" \
  && grep -q 'ModuleSignal\.settings\.observe(\.secrets) { \[weak self\] _ in self?\.openSettings(focus: \.vault) }' "$SOURCES/NookSecrets/AppDelegate.swift" \
  && grep -q 'ModuleSignal\.settings\.observe(\.capture) { \[weak self\] _ in self?\.openSettings() }' "$SOURCES/NookCaptureKit/CaptureApp.swift"; then
  ok "앱 화면 톱니바퀴는 settings 신호로 Secrets 금고 설정 · Capture 설정을 연다"
else
  fail "앱 화면 톱니바퀴 → settings 신호 → 앱 설정 열기 연결이 빠졌다"
fi

# 13g. Monitor 가 잰 값은 metrics 신호로만 셸에 오고 셸이 메뉴 막대에 그린다 (docs/design/monitor.md, #1562).
#     Monitor 가 AppKit 을 실으면 메모리가 세 배가 되고, 닫힌 팝오버에 값을 넘기면 CPU 를 더 쓴다. 둘 다 동작은 같아 다른 신호가 없다.
#     한쪽이 빠지면 Nook 아이콘만 보이는데 빌드 · 단위 테스트에는 신호가 없다. 측정 코드가 셸에 들어오면 설치하지 않은 사람에게도 실행된다.
MONITOR_SRC="$SOURCES/NookMonitorKit"
MEASURE_OUTSIDE="$(code_lines 'host_statistics|mach_host_self' "$SOURCES" | grep -v "^$MONITOR_SRC/" || true)"
MONITOR_UI="$(code_lines 'import[[:space:]]+(AppKit|SwiftUI|Cocoa|NookUI|NookDesign)' "$MONITOR_SRC" "$SOURCES/NookMonitor" "$SOURCES/NookModules" || true)"
if grep -q 'ModuleSignal\.metrics\.post(\.monitor' "$MONITOR_SRC/MonitorApp.swift" \
  && grep -q 'ModuleSignal\.metrics\.observe(\.monitor)' "$SHELL_SRC/ShellDelegate.swift" \
  && grep -q 'StatusIcon\.make(sample, showing: model\.metrics\.ordered)' "$SHELL_SRC/ShellDelegate.swift" \
  && grep -q 'if monitorPageOpen { model\.sample = sample }' "$SHELL_SRC/ShellDelegate.swift" \
  && [ -z "$MEASURE_OUTSIDE$MONITOR_UI" ]; then
  ok "Monitor 가 잰 점유율을 셸이 메뉴 막대에 그리고, 측정 코드는 Monitor 에만, 화면 코드는 Monitor 밖에만 있다"
else
  fail "Monitor 측정 → metrics 신호 → 메뉴 막대 연결이 빠졌거나 측정 코드가 밖에 있거나 화면 코드를 싣는다"; echo "$MEASURE_OUTSIDE$MONITOR_UI"
fi

# 13d. 금고가 열리면 이전 스키마의 금고를 바로 옮겨 저장한다 (#1576). 앱이 잠금의 알림에 잇지 않으면, 삭제 예정이던 항목이 처음에는 보이다가 다음에 열 때 사라진다.
if awk '/lock\.onUnlock = / { on = NR } on && NR <= on + 2 && /migrateVault\(\)/ { found = 1 } END { exit !found }' "$SOURCES/NookSecrets/AppDelegate.swift" \
  && grep -q 'vault\.persistMigration()' "$SOURCES/NookSecrets/AppDelegate.swift"; then
  ok "금고가 열리면 이전 스키마를 바로 옮겨 저장한다"
else
  fail "금고가 열릴 때(VaultLock.onUnlock) 이전 스키마를 옮겨 저장하지 않는다"
fi

# 13h. 항목 삭제는 체크 박스가 있는 확인을 거친다 (ADR-0064, #1576). 확인 없이 지우거나 버튼을 처음부터 켜 두면, 복구할 수 없는 삭제가 습관적인 클릭으로 끝난다.
#     Return 으로 지워져도 같다. 그 항목의 편집 화면을 열어 둔 채 지우면 거기서 저장할 때 항목이 다시 생겨, 묻기 전에 막는다.
if awk '/DeletionPrompt\.ask\(/ { asked = NR } /\$0\.delete\(id: / { if (!asked || NR > asked + 1) bad = 1; found = 1 } END { exit !(found && !bad) }' "$SOURCES/NookSecrets/AppDelegate.swift" \
  && grep -q 'isEnabled = confirmation\.allowsDeletion' "$SOURCES/NookSecrets/DeletionPrompt.swift" \
  && grep -qE '^[[:space:]]*delete\.keyEquivalent = ""$' "$SOURCES/NookSecrets/DeletionPrompt.swift" \
  && awk '/private func delete\(_ id: UUID\)/ { on = 1 } on && /conflicts\(open: registerWindow\?/ && /conflicts\(open: referenceWindow\?/ { guarded = NR } on && /DeletionPrompt\.ask\(/ { asked = NR; on = 0 } END { exit !(guarded && asked && guarded < asked) }' "$SOURCES/NookSecrets/AppDelegate.swift" \
  && [ -z "$(code_lines '\.delete\(id: ' "$SOURCES/NookSecrets" | grep -v '/AppDelegate.swift:' || true)" ]; then
  ok "항목 삭제는 체크 박스를 켜야 하는 확인을 거치고, Return 으로 지우지 못하며, 그 항목을 고치는 화면이 열려 있으면 막는다"
else
  fail "항목 삭제가 체크 박스 확인을 거치지 않거나, Return 으로 지워지거나, 고치는 화면이 열린 채 지운다"
fi

# 13i. 제목 있는 윈도우 · 시트는 모두 크기를 조절한다 (#1576). 빠진 화면은 조절되지 않을 뿐이라 빌드 · 테스트에 신호가 없다. 금고 윈도우는 스스로 정한다.
FIXED_WINDOWS=""
for file in $(grep -rlE --include='*.swift' '(GlassWindow|GlassPanel|NSWindow)\(contentRect' "$SOURCES/NookSecrets" "$SOURCES/NookCaptureKit" "$SOURCES/NookShell"); do
  made="$(grep -cE '(GlassWindow|GlassPanel|NSWindow)\(contentRect' "$file")"
  sized="$(grep -cE 'WindowSizing\((window|sheet), key: |styleMask: \[[^]]*\.resizable' "$file" || true)"
  [ "$made" = "$sized" ] || FIXED_WINDOWS="$FIXED_WINDOWS $(basename "$file")($sized/$made)"
done
if [ -z "$FIXED_WINDOWS" ]; then ok "모든 윈도우 · 시트의 크기를 조절한다"; else fail "크기를 조절하지 못하는 윈도우:$FIXED_WINDOWS"; fi

# 13c. 버튼 이름에 「…」을 붙이지 않는다 (docs/design/screens.md, #1488).
ELLIPSIS="$(code_lines '(Button\(|button: )"[^"]*…"' "$SOURCES")"
if [ -z "$ELLIPSIS" ]; then ok "버튼 이름에 줄임표가 없다"; else fail "버튼 이름의 줄임표:"; echo "$ELLIPSIS"; fi

# 14. 자격 증명 전달은 포트 어댑터 패턴이다 (ADR-0053 「컴포넌트 다이어그램」, #1485).
#     판정 · 조립(에이전트 요청 처리 · 단축키 입력 · XPC 수신)과 포트는 구체 어댑터 타입 · 키 입력기 · 프로세스 생성 · 실행기를 직접 쓰지 않는다.
#     대상에 닿는 길은 포트로 부른 어댑터뿐이다. 명령을 직접 띄우는 실행기 프로토콜(CommandRunning · CommandLaunch)도 쓰지 않는다(ADR-0059 결정 1).
#     구체 어댑터를 만들어 등록하는 자리는 앱 조립(AppDelegate.swift)뿐이다. 주석 줄은 보지 않는다.
# 단축키 입력은 선택 창(PickerController)이 없어지고 TypingController 가 맡는다 (#1507).
CORE_FILES=("$SOURCES/NookCore/AgentService.swift" "$SOURCES/NookCore/CredentialDelivery.swift" "$SOURCES/NookSecrets/TypingController.swift" "$SOURCES/NookSecrets/AgentListener.swift")
CONCRETE='\b(SSHAdapter|APIAdapter|ProgramAdapter|TypingAdapter|ChildProcessRunner|CommandRunning|CommandLaunch|Process|NSTask|KeyTyper[[:space:]]*\.[[:space:]]*type)\b'
DIRECT="$(grep -nE "$CONCRETE" "${CORE_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
MISSING_CORE=""; for file in "${CORE_FILES[@]}"; do [ -f "$file" ] || MISSING_CORE="$MISSING_CORE $(basename "$file")"; done
ASSEMBLY="$(grep -rlnE --include='*.swift' '\b(SSHAdapter|APIAdapter|ProgramAdapter|TypingAdapter)[[:space:]]*\(' "$SOURCES/NookSecrets" "$SOURCES/NookShell" | grep -v '/NookSecrets/AppDelegate.swift$' || true)"
if [ -z "$DIRECT$MISSING_CORE$ASSEMBLY" ] && grep -q 'port: CredentialDeliveryPort' "$SOURCES/NookCore/AgentService.swift" \
  && grep -q 'port: CredentialDeliveryPort' "$SOURCES/NookSecrets/TypingController.swift"; then
  ok "판정 · 조립은 자격 증명 전달 포트만 거치고 구체 어댑터 · 실행기 · 프로세스를 직접 쓰지 않음"
else
  fail "판정 · 조립이 포트를 거치지 않는다:$MISSING_CORE"; echo "$DIRECT$ASSEMBLY"
fi

# 15. 화면 문구 금지 낱말 (#1485, 이슈 「용어」). 화면 코드(셸 · Secrets · 공통 부품)와 화면 문구를 만드는 파일(NookModules · NookCore/ScreenState.swift)의
#     문자열 리터럴에 「칸」 · 「역할」 · 「커넥터」 · 「사용법」 · 「지문」(사용자 확인 뜻)을 쓰지 않는다. 표준 말은 필드 · 용도 · 어댑터 · 인증 방식 · Touch ID 다.
#     예외: 생체 정보 뜻의 「등록된 지문」 · 「지문을 등록」은 둔다(Nook 이 다루지 않는 macOS 의 지문 등록을 가리킨다).
#     주석 줄은 보지 않는다. 한 줄의 리터럴만 보고, 여러 줄 리터럴은 쓰지 않는다.
SCREEN_FILES=("$SOURCES"/NookShell/*.swift "$SOURCES"/NookSecrets/*.swift "$SOURCES"/NookUI/*.swift "$SOURCES"/NookModules/*.swift "$SOURCES/NookCore/ScreenState.swift")
FORBIDDEN_WORDS="$(grep -nE '"[^"]*"' "${SCREEN_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' \
  | perl -ne 'my ($loc, $code) = /^([^:]+:[0-9]+):(.*)$/ or next; while ($code =~ /"((?:[^"\\]|\\.)*)"/g) { my $text = $1; $text =~ s/등록된 지문|지문을 등록//g; print "$loc: $1\n" if $text =~ /(칸|역할|커넥터|사용법|지문)/ }' || true)"
if [ -f "$SOURCES/NookCore/ScreenState.swift" ] && [ -z "$FORBIDDEN_WORDS" ]; then
  ok "화면 문구에 금지 낱말(칸 · 역할 · 커넥터 · 사용법 · 사용자 확인 뜻의 지문) 없음"
else
  fail "화면 문구에 금지 낱말:"; echo "$FORBIDDEN_WORDS"
fi

# 16. 상단 바 아이콘이 가려져도 앱 다시 열기로 닿는다 (#1507). 팝오버 · 설정의 입구가 아이콘 하나뿐이면 메뉴 막대가 좁을 때 Nook 에 갈 길이 없다.
#     Nook(셸)을 다시 열면 셸 화면이, Nook Secrets 를 다시 열면 설정 윈도우가 뜨는지 본다.
func_body() { awk -v name="func $2(" 'index($0, name){f=1} f{print} f&&/^    }/{exit}' "$1" 2>/dev/null; }  # func_body <파일> <함수 이름>
SHELL_MAIN="$SOURCES/NookShell/ShellDelegate.swift"
REOPEN_SECRETS="$(func_body "$SOURCES/NookSecrets/AppDelegate.swift" applicationShouldHandleReopen)"
REOPEN_SHELL="$(func_body "$SHELL_MAIN" applicationShouldHandleReopen)"
if grep -q 'openSettings(' <<<"$REOPEN_SECRETS" && grep -Eq '(^|[^A-Za-z.])open\(\.' <<<"$REOPEN_SHELL"; then
  ok "앱을 다시 열면 셸 화면 · Secrets 설정 윈도우가 뜬다(아이콘이 가려졌을 때의 입구)"
else
  fail "앱 다시 열기가 셸 화면 · Secrets 설정 윈도우를 띄우지 않는다"
fi

# 17. 전역 단축키는 둘이고 셸 한 곳만 등록한다 (#1488). 눌리면 그 모듈에 open 을 보낸다.
#     ⌃⌥⌘L 은 Secrets 의 금고 윈도우를 열고(docs/design/secrets.md 「흐름」 단축키 입력, #1507), F1 은 화면 캡처만 시작한다.
#     단축키를 더하면 사람이 외울 것이 늘고, 단축키가 금고 윈도우가 아닌 다른 창을 열면 입력 · 관리의 입구가 다시 갈린다.
#     - 등록 호출(RegisterEventHotKey)은 소스 전체에 하나이고 셸의 GlobalHotKey.swift 에 있다. 키는 모듈 목록(Module.hotKey) 또는
#       사람이 바꾼 설정(HotKeySettings, #1552)에서만 온다. 바꾼 키는 판정(rejection)을 거친 뒤에만 등록한다
#     - 단축키를 만드는 자리 · 등록을 부르는 자리는 하나씩이고, 눌리면 start → deliver(.open) → ModuleLauncher.deliver 다
#     - launchd 가 맡은 모듈(Secrets)은 앱으로 열지 않고 서비스를 불러 launchd 가 띄우게 한다. 앱으로 열면 nook 요청이 왔을 때 하나가 더 뜬다
#     - Secrets 는 open 을 받으면 openFromHotKey 로 앞 앱을 기억하고 설정(관리) 윈도우를 띄운다. 주석 줄은 보지 않는다.
HOTKEY_REGS="$(code_lines 'RegisterEventHotKey[[:space:]]*\(' "$SOURCES")"
HOTKEY_MADE="$(code_lines '(^|[^A-Za-z])GlobalHotKey\(' "$SOURCES")"
HOTKEY_CALLS="$(code_lines '\.register[[:space:]]*\{' "$SOURCES")"
HOTKEY_KEYS="$(code_lines 'kVK_' "$SOURCES/NookShell" "$SOURCES/NookModules")"
HOTKEY_OPEN="$(func_body "$SOURCES/NookSecrets/AppDelegate.swift" openFromHotKey)"
HOTKEY_START="$(func_body "$SHELL_MAIN" start)"
HOTKEY_SEND="$(func_body "$SHELL_MAIN" deliver)"
HOTKEY_WAKE="$(func_body "$SOURCES/NookShell/ModuleLauncher.swift" deliver | grep -nE 'wake\(service\)|launch\(module' | head -1)"
HOTKEY_FAILS=""
{ [ "$(grep -c . <<<"$HOTKEY_REGS")" = 1 ] && grep -q '/NookShell/GlobalHotKey.swift:' <<<"$HOTKEY_REGS"; } || HOTKEY_FAILS="$HOTKEY_FAILS 등록자리"
HOTKEY_APPLY="$(func_body "$SHELL_MAIN" apply)"
REJECT_AT="$(grep -n 'hotKeySettings\.rejection(' <<<"$HOTKEY_APPLY" | head -1 | cut -d: -f1)"
MAKE_AT="$(grep -n 'makeHotKey(hotKey, for: module)' <<<"$HOTKEY_APPLY" | head -1 | cut -d: -f1)"
{ [ "$(grep -c . <<<"$HOTKEY_MADE")" = 1 ] && grep -q '/NookShell/.*GlobalHotKey(hotKey)' <<<"$HOTKEY_MADE" && [ -z "$HOTKEY_KEYS" ] \
  && grep -A1 'guard let key = hotKeySettings\.hotKey(for: module) else { return }' "$SHELL_MAIN" | grep -q 'makeHotKey(key, for: module)' \
  && [ -n "$REJECT_AT" ] && [ -n "$MAKE_AT" ] && [ "$REJECT_AT" -lt "$MAKE_AT" ] \
  && [ "$(grep -c 'makeHotKey(' "$SHELL_MAIN")" = 3 ]; } || HOTKEY_FAILS="$HOTKEY_FAILS 목록밖키"
{ [ "$(grep -c . <<<"$HOTKEY_CALLS")" = 1 ] && grep -q '/NookShell/.*start(module)' <<<"$HOTKEY_CALLS"; } || HOTKEY_FAILS="$HOTKEY_FAILS 눌렀을때"
# 「기본값으로」도 판정을 거친다 (#1552): 판정 없이 저장하면 다른 모듈이 이미 쓰는 기본 키로 두 모듈이 같은 키가 된다.
HOTKEY_RESET="$(func_body "$SHELL_MAIN" resetHotKey)"
{ grep -q 'if let hotKey = module\.hotKey { apply(hotKey, to: module) }' <<<"$HOTKEY_RESET" && ! grep -q '\.save(' <<<"$HOTKEY_RESET"; } || HOTKEY_FAILS="$HOTKEY_FAILS 기본값판정"
grep -q 'deliver(\.open, to: module)' <<<"$HOTKEY_START" || HOTKEY_FAILS="$HOTKEY_FAILS 여는자리"
grep -q 'ModuleLauncher\.deliver(signal, to: module' <<<"$HOTKEY_SEND" || HOTKEY_FAILS="$HOTKEY_FAILS open보내기"
grep -q 'wake(service)' <<<"$HOTKEY_WAKE" || HOTKEY_FAILS="$HOTKEY_FAILS launchd가띄움"
grep -rqE --include='*.swift' 'ModuleSignal\.open\.observe\(\.secrets\).*openFromHotKey\(\)' "$SOURCES/NookSecrets" || HOTKEY_FAILS="$HOTKEY_FAILS open받기"
{ grep -q 'rememberFrontApp()' <<<"$HOTKEY_OPEN" && grep -q 'showSettings(' <<<"$HOTKEY_OPEN"; } || HOTKEY_FAILS="$HOTKEY_FAILS 관리윈도우"
[ "$(grep -cE 'hotKey: HotKey\(' "$SOURCES/NookModules/Module.swift")" = 2 ] || HOTKEY_FAILS="$HOTKEY_FAILS 개수"
if [ -z "$HOTKEY_FAILS" ]; then
  ok "전역 단축키는 셸이 모듈 목록(사람이 바꾼 키는 판정 뒤)의 둘만 등록하고 open 을 보낸다: 금고 윈도우(앞 앱을 기억한 뒤 연다) · 화면 캡처"
else
  fail "전역 단축키:$HOTKEY_FAILS"; echo "$HOTKEY_REGS$HOTKEY_MADE$HOTKEY_CALLS$HOTKEY_KEYS"
fi

# 18. 입력은 금고 윈도우 항목 줄의 「입력」 버튼으로만 한다 (#1507). 키보드로 고르는 입력 전용 목록 윈도우와 그 키 처리가 없고,
#     입력은 Nook 윈도우를 내린 뒤 앞 앱 대조(InputDecision)를 통과해야만 포트로 넘긴다.
#     - 선택 창 파일(PickerController.swift · PickerFlow.swift)이 없다
#     - 화면 코드 · NookCore 에 검색 칸 키 처리(doCommandBy) · Enter 선택(insertNewline) · 검색 입력란(NSSearchField)이 없다(팝오버 패널은 키 처리가 없어 보지 않는다)
#     - TypingController 는 앱을 내리고(NSApp.hide) 대조한 뒤에 deliver 를 부른다(파일 안 순서)
TYPING="$SOURCES/NookSecrets/TypingController.swift"
KEY_LIST="$(grep -rnE --include='*.swift' 'doCommandBy|insertNewline|NSSearchField' "$SOURCES" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
HIDE_AT="$(grep -n 'NSApp\.hide(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DECIDE_AT="$(grep -n 'InputDecision\.decide(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
GUARD_AT="$(grep -n 'guard decision == \.type else' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DELIVER_AT="$(grep -n 'port\.deliver(' "$TYPING" 2>/dev/null | head -1 | cut -d: -f1)"
DELIVERS="$(grep -c 'port\.deliver(' "$TYPING" 2>/dev/null || true)"
if [ ! -e "$SOURCES/NookSecrets/PickerController.swift" ] && [ ! -e "$SOURCES/NookCore/PickerFlow.swift" ] && [ -z "$KEY_LIST" ] \
  && [ -n "$HIDE_AT" ] && [ -n "$DECIDE_AT" ] && [ -n "$GUARD_AT" ] && [ -n "$DELIVER_AT" ] && [ "$DELIVERS" = "1" ] \
  && [ "$HIDE_AT" -lt "$DECIDE_AT" ] && [ "$DECIDE_AT" -lt "$GUARD_AT" ] && [ "$GUARD_AT" -lt "$DELIVER_AT" ]; then
  ok "입력 전용 목록 윈도우와 키보드 입력 경로가 없고, 입력은 윈도우를 내리고 앞 앱 대조 뒤에만 포트로 넘김"
else
  fail "입력 전용 목록 · 키보드 입력 경로가 남았거나 앞 앱 대조 순서가 다르다: hide=$HIDE_AT decide=$DECIDE_AT guard=$GUARD_AT deliver=$DELIVER_AT($DELIVERS)"; echo "$KEY_LIST"
fi

# 19. 입력으로 진입 목적을 이루면 윈도우를 닫는다 (#1507 유저 플로우 1). 닫지 않으면 비밀을 넣은 뒤에도 관리 화면이 남는다.
#     복사는 닫지 않고 토스트로 알린다 (#1564 유저 플로우 2). 상세에서는 여러 필드를 이어서 복사한다.
APPD="$SOURCES/NookSecrets/AppDelegate.swift"
COPY_BODY="$(awk '/private func copyField\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
CLOSE_BODY="$(awk '/private func closeAfterPurpose\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
if grep -q 'typing.onTyped = .*closeAfterPurpose' "$APPD" 2>/dev/null && ! printf '%s' "$COPY_BODY" | grep -qE 'closeAfterPurpose\(|dismiss\(|close\(' \
  && printf '%s' "$COPY_BODY" | grep -q 'itemViewWindow?.notify(FieldCopy.notice(' \
  && grep -q 'onTyped?()' "$SOURCES/NookSecrets/TypingController.swift" 2>/dev/null \
  && printf '%s' "$CLOSE_BODY" | grep -q 'itemViewWindow?.dismiss()' \
  && printf '%s' "$CLOSE_BODY" | grep -q 'settingsWindow?.window?.close()'; then
  ok "입력을 마치면 조회 화면과 금고 윈도우를 닫고, 복사는 닫지 않고 알린다"
else
  fail "입력 뒤 윈도우를 닫지 않거나, 복사가 윈도우를 닫거나 알리지 않는다"
fi

# 19b. 다시 쓰는 윈도우는 쓰고 있는 화면에 뜬다. 옮기지 않으면 지난번 화면에 그대로 떠서 열리지 않은 것으로 보인다.
#      자리 계산(WindowFit.origin)은 단위 테스트가 보고, 여기서는 윈도우마다 그 계산을 거치는지 본다.
UNPLACED="$(grep -lE 'NSWindowController' "$SOURCES"/NookSecrets/*.swift | while read -r W; do grep -q 'moveToFocusedScreen(' "$W" || echo "$W"; done)"
if [ -z "$UNPLACED" ] && grep -q 'WindowFit.origin(' "$SOURCES/NookSecrets/FocusedScreen.swift" 2>/dev/null; then
  ok "Secrets 의 윈도우는 모두 쓰고 있는 화면에 뜬다"
else
  fail "쓰고 있는 화면으로 옮기지 않는 윈도우: $UNPLACED"
fi

# 19c. 앱 버전은 쌓아 두었다가 릴리즈할 때 한 번만 오른다. PR 마다 올리면 로컬 설치본과 릴리즈의 번호가 같아져 새 버전이 안내되지 않는다.
BUMP_LAB="$(mktemp -d)"
printf '0.2.3\n' > "$BUMP_LAB/VERSION"; printf '# 변경 기록\n\n## 0.2.3 (2026-01-01)\n\n- 이전\n' > "$BUMP_LAB/CHANGELOG.md"
bump() { NOOK_BUMP_DIR="$BUMP_LAB" bash "$PKG/scripts/bump.sh" "$@"; }
BUMP_FAILS=""
[ -z "$(bump next)$(bump release)" ] || BUMP_FAILS="$BUMP_FAILS 빈릴리즈"
bump add minor capture feat 1 "추가" >/dev/null; bump add patch secrets fix 2 "고침" >/dev/null
# 말풍선에 그대로 보이므로 특수 문자 · 문장 끝 · 60자 넘는 줄은 쌓지 않는다 (#1552).
! bump add patch secrets fix 3 "「붙여 넣기」 수정" 2>/dev/null && ! bump add patch secrets fix 3 "고친다" 2>/dev/null || BUMP_FAILS="$BUMP_FAILS 거절"
[ "$(cat "$BUMP_LAB/VERSION")" = 0.2.3 ] || BUMP_FAILS="$BUMP_FAILS 쌓을때올림"
[ "$(bump next)" = 0.3.0 ] && [ "$(bump release)" = 0.3.0 ] && [ "$(cat "$BUMP_LAB/VERSION")" = 0.3.0 ] || BUMP_FAILS="$BUMP_FAILS 릴리즈번호"
[ "$(grep -c '^- ' "$BUMP_LAB/CHANGELOG.md")" = 3 ] && ! grep -qE 'Unreleased|\[minor' "$BUMP_LAB/CHANGELOG.md" \
  && grep -q '^### Capture$' "$BUMP_LAB/CHANGELOG.md" && grep -q '^#### 기능 추가 및 개선$' "$BUMP_LAB/CHANGELOG.md" && grep -q '^- 고침 (\[#2\](https://github.com/idean3885/claude-ops-agent/issues/2))$' "$BUMP_LAB/CHANGELOG.md" || BUMP_FAILS="$BUMP_FAILS 변경기록"
[ -z "$(bump release)" ] && [ "$(cat "$BUMP_LAB/VERSION")" = 0.3.0 ] || BUMP_FAILS="$BUMP_FAILS 두번올림"
grep -q 'apps/nook/scripts/bump.sh release' "$PKG/../../.github/workflows/release.yml" || BUMP_FAILS="$BUMP_FAILS 워크플로"
# 앱은 릴리즈에서 한 번만 빌드한다. PR 마다 빌드하면 러너와 보관 용량만 쓰고 릴리즈에는 쓰이지 않는다 (#1560).
[ "$(sed -n '/^on:/,/^[a-z]*:$/p' "$PKG/../../.github/workflows/nook-build.yml" | grep -cE '^  [a-z_]+:')" = 1 ] \
  && grep -q '^  workflow_call:' "$PKG/../../.github/workflows/nook-build.yml" \
  && grep -q '^ *retention-days: 1$' "$PKG/../../.github/workflows/nook-build.yml" || BUMP_FAILS="$BUMP_FAILS 릴리즈에서만빌드"
# 바뀐 점 말풍선의 원천이 앱에 들어간다.
grep -q 'CHANGELOG.md" "$APP/Contents/Resources/CHANGELOG.md"' "$PKG/scripts/build.sh" || BUMP_FAILS="$BUMP_FAILS 앱에변경기록"
rm -rf "$BUMP_LAB"
if [ -z "$BUMP_FAILS" ]; then
  ok "앱 버전은 쌓을 때 그대로이고 릴리즈할 때 한 번만 오르며, 변경 기록은 분류와 이슈 링크로 끊긴다"
else
  fail "앱 버전 올리기:$BUMP_FAILS"
fi

# 20. 하위 진입(수정 · 참조 추가)은 같은 항목끼리 함께 열지 않고, 저장 없이 닫으면 연 조회 화면으로 돌아간다 (#1507 유저 플로우 3 · 4).
#     판정 함수(SameItemWindows)는 단위 테스트가 보고, 여기서는 두 진입이 그 판정을 거치는지와 돌아가는 배선을 본다.
EDIT_BODY="$(awk '/private func editItem\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
REF_BODY="$(awk '/private func openReference\(/{f=1} f{print} f&&/^    }/{exit}' "$APPD" 2>/dev/null)"
RETURNS=1
for W in RegisterWindowController ReferenceWindowController; do
  WB="$(awk '/func windowWillClose\(/{f=1} f{print} f&&/^    }/{exit}' "$SOURCES/NookSecrets/$W.swift" 2>/dev/null)"
  printf '%s' "$WB" | grep -q 'onCancelled?(id)' || RETURNS=0
  WF="$SOURCES/NookSecrets/$W.swift"
  grep -q 'window.delegate = self' "$WF" || RETURNS=0
  # 열 때 돌아갈 항목을 적고, 저장하면 비운다(저장은 onSaved 가 조회 화면을 연다)
  PB="$(awk '/    func present\(/{f=1} f{print} f&&/^    }/{exit}' "$WF")"
  printf '%s' "$PB" | grep -Eq 'returnItemID = (itemID|form\.editingID)' || RETURNS=0
  grep -B2 'onSaved?(' "$WF" | grep -q 'returnItemID = nil' || RETURNS=0
done
# 참조 추가의 Touch ID 취소는 저장하지 않고 닫는다(닫히면 조회 화면으로 돌아간다)
grep -A3 '"not-confirmed"' "$SOURCES/NookSecrets/ReferenceWindowController.swift" | grep -q 'window?.close()' || RETURNS=0
if printf '%s' "$EDIT_BODY" | grep -q 'SameItemWindows.conflicts(open: reference.openItemID' \
  && printf '%s' "$REF_BODY" | grep -q 'SameItemWindows.conflicts(open: editor.openItemID' \
  && [ "$(grep -c 'onCancelled = { \[weak self\] id in self?.openItem(id) }' "$APPD")" -eq 2 ] && [ "$RETURNS" -eq 1 ]; then
  ok "같은 항목의 하위 진입은 함께 열지 않고, 취소하면 조회 화면으로 돌아간다"
else
  fail "하위 진입의 같은 항목 판정 또는 조회 화면 복귀 배선이 없다"
fi

# 21. 설계 시나리오마다 확인하는 것이 있다 (docs/design/secrets.md 「시나리오 확인」, #1514). 설계에 동작을 더하고 테스트를 빠뜨려도 다른 신호가 없다.
#     그림의 종료 · 계속 지점에 번호가 있고, 번호마다 표에 줄이 있고, 표가 가리키는 테스트 · 자체 점검이 실제로 있는지 본다.
#     테스트가 통과하는지는 1번이 본다.
if SCENARIO_GAPS="$(python3 -I - "$PKG" "$0" <<'PY'
import re, sys
pkg, selftest = sys.argv[1:]
design = open(f"{pkg}/docs/design/secrets.md", encoding="utf-8").read()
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

# 22. 셸 번들 안에 모든 모듈이 들어 있고 서명이 맞다 (docs/design/nook.md, #1488). 설치는 빌드하지 않고 여기 든 앱을 복사만 한다.
#     - 모듈 목록(modules.json)과 소스의 Module.swift 가 같고, 목록의 모든 모듈이 Modules/<id>.nookmodule 에 있다. 설치 스크립트도 들어 있다
#     - 이름을 .app 으로 바꿔 복사해도 서명이 유효하다. 안의 앱이 달라지면 셸의 서명 확인이 실패한다
with_modules() { ( . "$PKG/scripts/modules.sh"; "$@" ); }  # modules.sh 의 함수를 부른다
bundle_id_of() { load_module "$1" "$2" && echo "$M_BUNDLE_ID"; }
check_bundle() {  # check_bundle <Nook.app> → 어긋난 것을 한 줄에 낸다
  local app="$1" list="$1/Contents/Resources/modules.json" work ids id gaps=""
  work="$(mktemp -d "$DIST/bundle.XXXXXX")"
  ids="$(with_modules module_ids "$list")"
  [ "$(sort <<<"$ids")" = "$(sed -nE 's/^[[:space:]]*id: "([a-z0-9-]+)".*/\1/p' "$SOURCES/NookModules/Module.swift" | sort)" ] || gaps="$gaps 목록"
  [ "$(ls "$app/Contents/Resources/Modules" 2>/dev/null | sort)" = "$(sed 's/$/.nookmodule/' <<<"$ids" | sort)" ] || gaps="$gaps 모듈폴더"
  cmp -s "$PKG/scripts/modules.sh" "$app/Contents/Resources/modules.sh" || gaps="$gaps 설치스크립트"
  codesign --verify --deep --strict "$app" 2>/dev/null && [ "$(with_modules signed_identifier "$app")" = "io.github.idean3885.nook.shell" ] || gaps="$gaps 셸서명"
  for id in $ids; do
    ditto "$app/Contents/Resources/Modules/$id.nookmodule" "$work/$id.app" && codesign --verify --deep --strict "$work/$id.app" 2>/dev/null || gaps="$gaps $id:복사본서명"
    [ "$(with_modules signed_identifier "$work/$id.app")" = "$(with_modules bundle_id_of "$list" "$id")" ] || gaps="$gaps $id:번들ID"
    ditto "$app" "$work/changed-$id.app"
    printf 'x' >> "$work/changed-$id.app/Contents/Resources/Modules/$id.nookmodule/Contents/Info.plist"
    codesign --verify --deep --strict "$work/changed-$id.app" 2>/dev/null && gaps="$gaps $id:바뀌어도통과"
  done
  printf '%s' "$gaps"
}
BUNDLE_GAPS="$(check_bundle "$APP")"
if [ -d "$APP" ] && [ -z "$BUNDLE_GAPS" ]; then
  ok "셸 번들 안에 모든 모듈이 들어 있고, 복사해도 서명이 유효하며, 안의 앱이 바뀌면 셸의 서명 확인이 실패한다"
else
  fail "셸 번들 안의 모듈:$BUNDLE_GAPS"
fi

# 23. 셸과 캡처는 금고 코드를 싣지 않고, 셸은 화면 녹화 · 손쉬운 사용 권한을 쓰지 않는다 (docs/design/nook.md, #1488).
#     셸에 하나라도 들어오면 macOS 권한이 셸로 올라가거나 금고 목록이 Secrets 프로세스 밖으로 나온다. 공용 부품에 들어와도 셸 · 캡처에 실린다.
VAULT_IMPORTS="$(code_lines 'import[[:space:]]+([a-z]+[[:space:]]+)?Nook(Core|Keychain)' "$SOURCES/NookShell" "$SOURCES/NookCapture" "$SOURCES/NookCaptureKit" "$SOURCES/NookMonitor" "$SOURCES/NookMonitorKit" "$SOURCES/NookUI" "$SOURCES/NookDesign" "$SOURCES/NookModules")"
VAULT_DEPENDS="$(grep -E 'arget\(name: "(NookShell|NookCapture|NookCaptureKit|NookMonitor|NookMonitorKit|NookUI|NookDesign|NookModules)"' "$PKG/Package.swift" | grep -E '"Nook(Core|Keychain)"' || true)"
SHELL_RIGHTS="$(code_lines 'ScreenCaptureKit|CG(Request|Preflight)|CGWindowList|CGDisplayCreateImage|AXIsProcessTrusted|AXUIElement|CGEvent|IOHID' "$SOURCES/NookShell" "$SOURCES/NookUI" "$SOURCES/NookDesign" "$SOURCES/NookModules")"
if [ -f "$SHELL_MAIN" ] && [ -z "$VAULT_IMPORTS$VAULT_DEPENDS$SHELL_RIGHTS" ]; then
  ok "셸 · 캡처 · 공용 부품에 금고 코드가 없고, 셸에 화면 녹화 · 손쉬운 사용 API 가 없다"
else
  fail "셸 · 캡처에 금고 코드 또는 셸에 권한이 필요한 API:"; echo "$VAULT_IMPORTS$VAULT_DEPENDS$SHELL_RIGHTS"
fi

# 24. 모듈 설치 · 제거 · 동기화와 설치 명령 (docs/design/nook.md, #1488). 스크립트를 실제로 돌린다.
#     build.sh 로 만든 번들(실행 파일만 작은 대역, 애드혹 서명)을 쓰고, HOME · 앱 자리 · launchctl · open 같은 명령은 모두 가짜다.
#     가짜 명령은 등록 · 실행 상태를 폴더에 적어, 실제 launchd · 실행 중인 앱 · /Applications 를 건드리지 않는다.
LAB="$(cd "$DIST" && pwd -P)/lab"
FAKE_BIN="$LAB/bin"; STUB_BIN="$LAB/stub"; FAKE_SWIFT="$LAB/swift-bin"
mkdir -p "$FAKE_BIN" "$STUB_BIN" "$FAKE_SWIFT"
cat > "$FAKE_BIN/fake" <<'FAKE'
#!/bin/bash
state="$HOME/fake-state"; name="$(basename "$0")"; last="${!#}"
mkdir -p "$state"; echo "$name $*" >> "$state/log"
start() {  # start <앱>
  local id exe
  id="$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist")" || return 1
  exe="$(plutil -extract CFBundleExecutable raw -o - "$1/Contents/Info.plist")"
  [ -x "$1/Contents/MacOS/$exe" ] && echo "$id" > "$state/run-$exe"
}
case "$name" in
  launchctl)
    case "$1" in
      print) [ -e "$state/reg-${2##*/}" ] ;;
      bootout)
        [ ! -e "$state/stuck-${2##*/}" ] || exit 5
        program="$(cat "$state/reg-${2##*/}" 2>/dev/null)" || exit 3
        rm -f "$state/reg-${2##*/}"
        [ -e "$state/hold-$(basename "$program")" ] || rm -f "$state/run-$(basename "$program")" ;;
      bootstrap)
        label="$(plutil -extract Label raw -o - "$3")"; program="$(plutil -extract ProgramArguments.0 raw -o - "$3")"
        if [ -e "$state/fail-$label" ] || [ -e "$state/reg-$label" ]; then exit 5; fi
        echo "$program" > "$state/reg-$label"
        if [ "$(plutil -extract RunAtLoad raw -o - "$3" 2>/dev/null)" = true ]; then start "${program%/Contents/MacOS/*}"; fi
        exit 0 ;;
      *) exit 64 ;;
    esac ;;
  open)
    app=""; reply=""
    while [ $# -gt 0 ]; do case "$1" in --stdout) reply="$2"; shift ;; --args) break ;; *.app) app="$1" ;; esac; shift; done
    if [ -n "$reply" ]; then echo "accessibility=true" > "$reply"; elif [ -n "$app" ]; then start "$app"; fi ;;
  osascript)
    case "$*" in *"display dialog"*) [ ! -e "$state/say-cancel" ]; exit ;; esac
    for run in "$state"/run-*; do if [ "$(cat "$run" 2>/dev/null)" = "$last" ] && [ ! -e "$state/hold-${run##*/run-}" ]; then rm -f "$run"; fi; done ;;
  pgrep) [ -e "$state/run-$last" ] ;;
  pkill) [ -e "$state/hard-$last" ] || rm -f "$state/run-$last" ;;
  sw_vers) cat "$state/macos" 2>/dev/null || echo 14.5 ;;
  # 키체인. 인증서마다 파일 하나다.
  security)
    name="$(printf '%s\n' "$@" | sed -n '/^-c$/{n;p;}')"
    case "$1" in
      find-certificate) [ -e "$state/cert-$name" ] ;;
      delete-*) [ ! -e "$state/keep-cert" ] && rm -f "$state/cert-$name" ;;
    esac ;;
  # 실제 tccutil 처럼 앱이 자리에 있을 때만 된다.
  tccutil) for app in "$HOME/Library/Application Support/Nook"/*.app "$HOME/Apps/Nook.app"; do [ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)" = "$last" ] && { echo "$last" >> "$state/revoked"; exit 0; }; done; exit 64 ;;
esac
FAKE
chmod +x "$FAKE_BIN/fake"
for command in launchctl open osascript pgrep pkill defaults tccutil security sw_vers; do ln -s fake "$FAKE_BIN/$command"; done
# 개발 도구를 부르면 기록하고 실패한다. 설치 · 업데이트는 개발 도구 없이 끝나야 한다 (#1533).
NO_DEV="$LAB/no-dev"; mkdir -p "$NO_DEV"
for tool in git swift swiftc xcrun xcodebuild xcode-select clang cc make lipo python3; do
  printf '#!/bin/bash\necho "%s $*" >> "%s"\nexit 1\n' "$tool" "$LAB/dev-used" > "$NO_DEV/$tool"; chmod +x "$NO_DEV/$tool"
done
# 가짜 swift 는 빌드하지 않고 대역 실행 파일의 자리만 알려 준다. 모듈 목록 · 아이콘을 만드는 NookAssets 만 진짜다.
printf '#!/bin/bash\ncase "$*" in *--show-bin-path*) echo "%s" ;; esac\n' "$STUB_BIN" > "$FAKE_SWIFT/swift"; chmod +x "$FAKE_SWIFT/swift"
# 앱의 대역은 삭제 약속(--remove-data)만 흉내 낸다. 진짜 앱은 HOME 을 바꿔도 실제 금고를 지우므로 여기서 부르지 않는다.
# 백업을 지울지의 답은 fake-state/delete-backup 이다. 진짜 앱이 지우는 것은 VaultRemovalTests 가 본다.
cat > "$LAB/remove-data" <<'REMOVE'
#!/bin/bash
state="$HOME/fake-state"; ns="$HOME/Library/Application Support/Nook"
echo "remove-data $1" >> "$state/log"
[ ! -e "$state/refuse-$1" ] || exit 1
if [ "$1" = NookSecrets ]; then
  rm -f "$ns/vault.nook" "$ns/settings.json" "$ns/password-rules.json" "$ns/remaining-originals.json"
  [ ! -e "$state/delete-backup" ] || rm -rf "$HOME/Documents/Nook 백업"
fi
exit 0
REMOVE
chmod +x "$LAB/remove-data"
stub_build() {  # stub_build <이름> → $LAB/<이름>/Nook.app
  local exe
  for exe in NookShell NookSecrets NookCapture NookMonitor NookCLI; do
    printf '#include <string.h>\n#include <unistd.h>\nconst char *build = "%s-%s"; int main(int c, char **v) { if (c > 1 && !strcmp(v[1], "--remove-data")) return execl("%s", "remove-data", "%s", (char *)0); return build[0] == 0; }\n' "$1" "$exe" "$LAB/remove-data" "$exe" | cc -x c -o "$STUB_BIN/$exe" - || return 1
  done
  PATH="$FAKE_SWIFT:$PATH" NOOK_SIGN_ID=- NOOK_DIST="$LAB/$1" NOOK_SCRATCH="$LAB/scratch" bash "$PKG/scripts/build.sh" >>"$LAB/build.log" 2>&1
}
LAB_READY=0
if (cd "$PKG" && swift build --product NookAssets) >"$LAB/build.log" 2>&1 && cp "$(cd "$PKG" && swift build --show-bin-path)/NookAssets" "$STUB_BIN/" \
  && stub_build v1 && stub_build v2; then LAB_READY=1; fi

if [ "$LAB_READY" = 0 ]; then
  fail "모듈 설치 시험을 준비하지 못했다(대역 번들):"; tail -5 "$LAB/build.log"
else
  # 설치하는 사람에게 컴파일러 경고 · 서명 줄을 보이지 않고, 실패하면 이유를 보인다.
  NOISE="$(grep -v '^build\.sh: ' "$DIST/build.log")"
  BROKEN="$(PATH="$FAKE_SWIFT:$PATH" NOOK_SIGN_ID="없는 서명 신원" NOOK_DIST="$LAB/broken" NOOK_SCRATCH="$LAB/scratch" bash "$PKG/scripts/build.sh" 2>&1)" && BROKEN="성공했다"
  if [ -z "$NOISE" ] && grep -q 'no identity found' <<<"$BROKEN" && grep -q '^build.sh: 실패했다' <<<"$BROKEN"; then
    ok "빌드는 단계만 보이고, 실패하면 원인을 보인다"
  else
    fail "빌드 출력:"; head -5 <<<"$NOISE$BROKEN"
  fi

  BUNDLE_GAPS="$(check_bundle "$LAB/v1/Nook.app")"
  if [ -z "$BUNDLE_GAPS" ] && [ "$(ls -A "$LAB/v1")" = "Nook.app" ]; then ok "build.sh 의 조립 · 서명 (대역 실행 파일)"; else fail "build.sh 의 조립 · 서명 (대역 실행 파일):$BUNDLE_GAPS"; fi

  new_home() {  # new_home <이름> → 빈 가짜 HOME. 가짜 launchd 의 상태도 그 안에 있다
    H="$LAB/home-$1"; NS="$H/Library/Application Support/Nook"; SHELL_AT="$H/Apps/Nook.app"; LA="$H/Library/LaunchAgents"; STATE="$H/fake-state"
    mkdir -p "$H/Apps" "$STATE"
  }
  lab() {  # lab [환경 변수...] -- <스크립트> [인자...]
    local vars=(); while [ "$1" != -- ]; do vars+=("$1"); shift; done; shift
    env -i PATH="$NO_DEV:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$LAB" HOME="$H" NOOK_SHELL_APP="$SHELL_AT" NOOK_TEST_BIN="$FAKE_BIN" NOOK_TEST_ADHOC=1 \
      ${vars[@]+"${vars[@]}"} /bin/bash "$@" >"$LAB/last.log" 2>&1
  }
  install_nook() { lab NOOK_DIST="$LAB/$1" "${@:2}" -- "$PKG/scripts/install.sh"; }  # install_nook <번들 이름> [환경 변수...]
  modules() { lab -- "$SHELL_AT/Contents/Resources/modules.sh" "$@"; }
  expect() { local name="$1"; shift; "$@" || { LAB_FAILS="$LAB_FAILS $name"; tail -3 "$LAB/last.log" | sed "s/^/  [$name] /"; }; }  # expect <이름> <명령...>
  refuse() { local name="$1"; shift; "$@" && LAB_FAILS="$LAB_FAILS $name"; return 0; }
  code_is() { local want="$1" code=0; shift; "$@" || code=$?; [ "$code" -eq "$want" ]; }
  put_shell() { if [ -e "$SHELL_AT" ]; then mv "$SHELL_AT" "$(mktemp -d "$LAB/old.XXXXXX")/"; fi; ditto "$LAB/$1/Nook.app" "$SHELL_AT"; }  # 설치된 셸을 새 번들로 바꾼다
  adhoc() { codesign --force --options runtime -s - "$@" 2>/dev/null; }
  plist() { plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
  running_app() { [ -e "$STATE/run-$1" ]; }
  same_app() { cmp -s "$NS/$1/Contents/MacOS/$2" "$LAB/$3/Nook.app/Contents/Resources/Modules/$4.nookmodule/Contents/MacOS/$2" && codesign --verify --deep --strict "$NS/$1" 2>/dev/null; }
  secrets_is() { same_app "Nook Secrets.app" NookSecrets "$1" secrets; }
  capture_is() { same_app "Nook Capture.app" NookCapture "$1" capture; }
  no_modules() { [ -z "$(find "$NS" -maxdepth 1 -name '*.app')" ]; }
  clean_after() { [ ! -e "$NS/modules.lock" ] && [ ! -e "$NS/.modules-work" ] && [ ! -e "$NS/module-request" ]; }
  put_request() { printf '{"action":"%s","module":"%s","request":"2027-01-15T08:00:00Z"}' "$1" "$2" > "$NS/module-request"; }
  job_status() { [ "$(plist "$NS/module-status.json" "$1")" = "$2" ]; }
  put_vault() { mkdir -p "$NS" "$H/Documents/Nook 백업"; echo vault > "$NS/vault.nook"; echo settings > "$NS/settings.json"; echo backup > "$H/Documents/Nook 백업/vault.nook"; }
  backup_only() { [ ! -e "$NS/vault.nook" ] && [ ! -e "$NS/settings.json" ] && [ "$(cat "$H/Documents/Nook 백업/vault.nook")" = backup ]; }
  vault_kept() { [ "$(cat "$NS/vault.nook" "$NS/settings.json" "$H/Documents/Nook 백업/vault.nook" | tr '\n' ,)" = vault,settings,backup, ]; }
  link_at() { [ "$(readlink "$H/.local/bin/nook")" = "$1" ]; }
  report() { if [ -z "$LAB_FAILS" ]; then ok "$1"; else fail "$1:$LAB_FAILS"; fi; LAB_FAILS=""; }
  LAB_FAILS=""

  # 셸이 필요한 동안만 띄우는 모듈(Monitor, #1562). 설치 · 업데이트 명령이 띄우면 셸 번호를 몰라 바로 끝나고 설치가 실패로 보인다.
  # 화면 코드가 없어 종료 요청을 받지 못하므로(hold) 제거할 때 기다리지 않고 바로 끝낸다.
  new_home monitor
  monitor_is() { same_app "Nook Monitor.app" NookMonitor "$1" monitor; }
  expect 준비 install_nook v1
  expect 설치 modules install monitor
  expect 앱 monitor_is v1
  expect 업데이트 install_nook v2
  expect 업데이트:앱 monitor_is v2
  refuse 설치명령이띄움 grep -q '^open .*Nook Monitor.app' "$STATE/log"
  refuse 실행 running_app NookMonitor
  : > "$STATE/run-NookMonitor"; : > "$STATE/hold-NookMonitor"; mv "$STATE/log" "$STATE/log.install"
  printf '{"overrides":{"monitor":{"key":"M"},"capture":{"key":"C"}}}' > "$NS/hotkeys.json"
  expect 제거 modules remove monitor
  expect 바로끝냄 test "$(grep -E '^(osascript|pkill)' "$STATE/log" | grep -v 'display dialog' | cut -d' ' -f1 | tr '\n' ,)" = "pkill,"
  refuse 남은프로세스 running_app NookMonitor
  # Nook 이 가진 Monitor 의 설정도 지운다. 다른 앱의 것은 둔다 (#1565).
  for key in menuBarMetrics menuBarMetricsInterval; do expect "Nook의설정:$key" grep -qx "defaults delete io.github.idean3885.nook.shell $key" "$STATE/log"; done
  expect Nook의단축키 test "$(plist "$NS/hotkeys.json" overrides.capture.key),$(plutil -extract overrides.monitor.key raw -o /dev/null "$NS/hotkeys.json" >/dev/null 2>&1 && echo 남음)" = "C,"
  refuse 남은앱 test -e "$NS/Nook Monitor.app"
  report "Monitor 는 설치 명령이 띄우지 않고, 제거하면 바로 끝나 남지 않는다"

  # 새 설치: 모듈 0개. 셸 · 모듈 작업 · 업데이트 작업만 등록하고 안내한다. 모듈 작업은 요청 파일만 보고 스스로 시작하지 않는다.
  new_home fresh
  expect 설치 install_nook v1
  expect 모듈없음 no_modules
  expect 셸실행 running_app NookShell
  refuse Secrets등록 test -e "$LA/io.github.idean3885.nook.plist"
  refuse 명령줄링크 test -L "$H/.local/bin/nook"
  refuse 이전설치표식 test -e "$NS/migrate-secrets"
  expect 안내 grep -q '설치된 앱 없음. 상단 바의 Nook 에서 필요한 것을 설치한다' "$LAB/last.log"
  refuse 손쉬운사용확인 grep -q 'check-accessibility' "$STATE/log"
  for label in shell modules update; do expect "등록:$label" test -e "$STATE/reg-io.github.idean3885.nook.$label"; done
  JOB_PLIST="$LA/io.github.idean3885.nook.modules.plist"
  expect 작업:요청파일 test "$(plist "$JOB_PLIST" WatchPaths.0)" = "$NS/module-request"
  expect 작업:스크립트 test "$(plist "$JOB_PLIST" ProgramArguments.1) $(plist "$JOB_PLIST" ProgramArguments.2)" = "$SHELL_AT/Contents/Resources/modules.sh job"
  expect 작업:로그 test "$(plist "$JOB_PLIST" StandardErrorPath)" = "$H/Library/Logs/Nook/modules.log"
  refuse 작업:스스로시작 grep -qE 'RunAtLoad|KeepAlive' "$JOB_PLIST"
  expect 셸:로그인때실행 test "$(plist "$LA/io.github.idean3885.nook.shell.plist" RunAtLoad)" = true
  report "새 설치는 모듈 0개이고 셸 · 모듈 작업 · 업데이트 작업만 등록한다"

  # 요청 → 설치. 이어서 업데이트는 설치된 모듈만 바꾼다.
  put_vault; put_request install secrets
  expect 작업 modules job
  for pair in state=succeeded request=2027-01-15T08:00:00Z action=install module=secrets; do expect "상태:$pair" job_status "${pair%%=*}" "${pair#*=}"; done
  expect 앱 secrets_is v1
  expect 실행 running_app NookSecrets
  expect 서비스 grep -q '<key>io.github.idean3885.nook.agent</key>' "$LA/io.github.idean3885.nook.plist"
  expect 링크 link_at "$NS/Nook Secrets.app/Contents/Helpers/nook"
  expect 뒷정리 clean_after
  # 「다시 설치」: 이미 설치된 앱에 낸 설치 요청은 앱만 바꾼다. 데이터 삭제를 부르면 금고가 사라진다 (#1565).
  put_request install secrets; expect 다시설치 modules job; expect 다시설치:상태 job_status state succeeded
  expect 다시설치:앱 secrets_is v1; expect 다시설치:실행 running_app NookSecrets; expect 다시설치:금고 vault_kept
  refuse 다시설치:데이터삭제 grep -q '^remove-data' "$STATE/log"; refuse 다시설치:권한회수 test -e "$STATE/revoked"
  BEFORE="$(cat "$NS/module-status.json")"
  expect 요청없는작업 modules job
  expect 요청없으면상태그대로 test "$(cat "$NS/module-status.json")" = "$BEFORE"
  mv "$STATE/log" "$STATE/log.install"
  expect 업데이트 install_nook v2 NOOK_UPDATE_JOB=1
  expect 업데이트:권한확인 grep -q "open .*Nook Secrets.app --args --check-accessibility" "$STATE/log"
  refuse 업데이트:작업등록내림 grep -qE 'launchctl bootout .*nook\.(update|modules)$' "$STATE/log"
  expect 업데이트:셸 cmp -s "$SHELL_AT/Contents/MacOS/NookShell" "$LAB/v2/Nook.app/Contents/MacOS/NookShell"
  expect 업데이트:Secrets secrets_is v2
  refuse 업데이트:권한회수 test -e "$STATE/revoked"
  refuse 업데이트:설치안한Capture test -e "$NS/Nook Capture.app"
  expect 캡처설치 modules install capture
  expect 캡처:앱 capture_is v2
  expect 캡처:대기로띄움 grep -qF "open -g $NS/Nook Capture.app --args --standby" "$STATE/log"
  expect 금고보존 vault_kept
  report "설치 요청이 상태 파일로 끝나고, 업데이트는 설치된 모듈만 바꾸며 작업 등록을 내리지 않는다"

  # 삭제 (#1565): 정상 종료를 먼저 요청하고, 데이터는 앱이 스스로 지운다. 그 뒤 업데이트해도 되살아나지 않는다.
  # 앱이 데이터를 지우지 못하거나 이전 버전이라 지울 줄 모르면 앱을 남긴다.
  : > "$STATE/refuse-NookSecrets"; put_request remove secrets
  expect 못지움 code_is 1 modules job; expect 못지움:사유 job_status reason data-failed
  expect 못지움:앱 secrets_is v2; expect 못지움:실행 running_app NookSecrets; expect 못지움:금고 vault_kept; rm "$STATE/refuse-NookSecrets"
  : > "$STATE/say-cancel"; expect 취소 code_is 1 modules remove secrets; expect 취소:그대로 secrets_is v2; expect 취소:금고 vault_kept; rm "$STATE/say-cancel"
  mv "$STATE/log" "$STATE/log.update"; put_request remove secrets
  expect 작업 modules job
  expect 상태 job_status state succeeded
  refuse 앱 test -e "$NS/Nook Secrets.app"
  refuse 등록 test -e "$LA/io.github.idean3885.nook.plist"
  refuse launchd등록 test -e "$STATE/reg-io.github.idean3885.nook"
  refuse 링크 test -L "$H/.local/bin/nook"
  expect 종료요청 grep -q '^osascript .*io.github.idean3885.nook$' "$STATE/log"
  refuse 강제종료 grep -q '^pkill' "$STATE/log"
  expect 다른모듈은그대로 capture_is v2
  expect 데이터는앱이지움 grep -qx "remove-data NookSecrets" "$STATE/log"; expect 백업은답한대로 backup_only
  expect 업데이트 install_nook v1
  refuse 업데이트뒤되살아남 test -e "$NS/Nook Secrets.app"
  expect 업데이트:캡처 capture_is v1
  mv "$STATE/log" "$STATE/log.remove"; : > "$STATE/hold-NookCapture"
  expect 끝나지않는앱제거 modules remove capture
  expect 기다린뒤강제 test "$(grep -E '^(osascript|pkill)' "$STATE/log" | grep -v 'display dialog' | cut -d' ' -f1 | tr '\n' ,)" = "osascript,pkill,"
  expect 없는모듈제거 modules remove capture
  expect 다시설치 modules install secrets
  report "삭제는 정상 종료를 먼저 요청하고 데이터를 앱이 지우며, 지우지 못하면 앱을 남기고, 업데이트해도 되살아나지 않는다"

  # 셸 교체 실패 (#1525). 업데이트가 어디서 실패하든 쓰던 Nook 이 그대로 돌고 있어야 한다.
  shell_is() { cmp -s "$SHELL_AT/Contents/MacOS/NookShell" "$LAB/$1/Nook.app/Contents/MacOS/NookShell" && codesign --verify --deep --strict "$SHELL_AT" 2>/dev/null; }
  shell_kept() { shell_is v1 && running_app NookShell && [ -z "$(find "$H/Apps" -maxdepth 1 -name '.Nook.app.*')" ]; }
  expect 교체전 install_nook v1; expect 교체전:셸 shell_kept
  mkdir -p "$LAB/tampered"; ditto "$LAB/v2/Nook.app" "$LAB/tampered/Nook.app"; echo x >> "$LAB/tampered/Nook.app/Contents/Resources/modules.json"
  mv "$STATE/log" "$STATE/log.swap"
  refuse 서명다름 install_nook tampered NOOK_UPDATE_JOB=1; expect 서명다름:쓰던앱 shell_kept
  refuse 서명다름:앱을끝냄 grep -q '^osascript .*nook.shell$' "$STATE/log"
  # 앱을 끝낸 뒤 바꾸지 못한다(잠긴 파일).
  chflags uchg "$SHELL_AT"
  refuse 바꾸지못함 install_nook v2 NOOK_UPDATE_JOB=1
  chflags nouchg "$SHELL_AT"; expect 바꾸지못함:쓰던앱 shell_kept
  expect 바꾸지못함:끝냈다가다시띄움 grep -q '^osascript .*nook.shell$' "$STATE/log"
  # 쓰던 앱을 옆으로 옮긴 뒤 새 앱을 놓지 못한다. 새 앱을 옮기는 mv 만 실패하게 한다.
  mkdir -p "$LAB/mv-fails"; printf '#!/bin/bash\ncase "$1" in */.Nook.app.new) exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$LAB/mv-fails/mv"; chmod +x "$LAB/mv-fails/mv"
  refuse 놓지못함 install_nook v2 NOOK_UPDATE_JOB=1 PATH="$LAB/mv-fails:/usr/bin:/bin:/usr/sbin:/sbin"; expect 놓지못함:쓰던앱 shell_kept
  # 앱은 끝냈는데 등록을 내리지 못한다. 등록이 남아 있어도 앱은 다시 떠야 한다.
  : > "$STATE/stuck-io.github.idean3885.nook.shell"
  refuse 등록못내림 install_nook v2 NOOK_UPDATE_JOB=1; expect 등록못내림:쓰던앱 shell_kept
  rm "$STATE/stuck-io.github.idean3885.nook.shell"
  # 쓰던 앱 안에 잠긴 파일이 있다. 이미 놓은 새 앱을 지우지 않고 설치를 마친다.
  chflags uchg "$SHELL_AT/Contents/Resources/modules.json"
  expect 잠긴파일 install_nook v2 NOOK_UPDATE_JOB=1; expect 잠긴파일:새앱 shell_is v2; expect 잠긴파일:실행 running_app NookShell
  expect 잠긴파일:뒷정리 test -z "$(find "$H/Apps" -maxdepth 1 -name '.Nook.app.*')"
  expect 다시이전앱 install_nook v1
  # 바꾸는 도중에 끊겨 쓰던 앱이 옆에만 있다. 이번에도 실패하지만 쓰던 앱은 돌아온다.
  mv "$SHELL_AT" "$H/Apps/.Nook.app.old"
  refuse 끊긴뒤 install_nook tampered NOOK_UPDATE_JOB=1; expect 끊긴뒤:쓰던앱 shell_kept
  expect 다시하면됨 install_nook v2 NOOK_UPDATE_JOB=1; expect 다시하면됨:새앱 shell_is v2
  expect 원래대로 install_nook v1
  report "Nook 을 바꾸다 실패하면 쓰던 Nook 이 그대로 남아 돌고 있다"

  # 거부: 목록에 없는 id 와 서명이 맞지 않는 앱. 쓰던 앱은 그대로 돌고 있어야 한다.
  for id in nosuch ../secrets '' 'secrets/../capture'; do expect "모르는id:$id" code_is 65 modules install "$id"; expect "모르는id제거:$id" code_is 65 modules remove "$id"; done
  put_request install nosuch
  expect 모르는id:작업 code_is 65 modules job
  expect 모르는id:상태 job_status reason bad-request
  refuse 모르는id:상태에실음 grep -q nosuch "$NS/module-status.json"
  refused() {  # refused <이름> [환경 변수...] → bad-signature 이고 쓰던 Secrets 가 그대로면 통과
    local name="$1"; shift; put_request install secrets
    expect "$name:거부" code_is 1 lab "$@" -- "$SHELL_AT/Contents/Resources/modules.sh" job
    expect "$name:사유" job_status reason bad-signature
    expect "$name:쓰던앱" secrets_is v1; expect "$name:실행중" running_app NookSecrets; expect "$name:뒷정리" clean_after
  }
  # 애드혹은 인증서가 없어, 시험용 표시가 없으면 같은 인증서로 보지 않는다.
  refused 인증서없음 NOOK_TEST_ADHOC=
  INNER="$SHELL_AT/Contents/Resources/Modules/secrets.nookmodule"
  cp "$STUB_BIN/NookCLI" "$INNER/Contents/MacOS/NookSecrets"; refused 안의앱이바뀜
  adhoc "$SHELL_AT"; refused 안의앱이바뀐채셸만다시서명
  adhoc --identifier io.example.other "$INNER"; adhoc "$SHELL_AT"; refused 다른번들ID
  put_shell v1; adhoc --identifier io.example.shell "$SHELL_AT"; refused 다른셸
  # 인증서가 있는 서명의 대조. macOS 에 든 앱 둘은 같은 인증서이고, 인증서가 없는 애드혹 앱과는 다르다.
  signer() { lab -- -c '. "$1"; same_signer "$2" "$3"' bash "$PKG/scripts/modules.sh" "$@"; }
  expect 인증서:같음 signer /System/Applications/Calculator.app /System/Applications/Chess.app
  refuse 인증서:한쪽만 signer /System/Applications/Calculator.app "$LAB/v1/Nook.app"
  report "목록에 없는 id 와 서명이 맞지 않는 앱은 설치하지 않고, 쓰던 앱을 그대로 둔다"

  # 실패 · 중단: 바꿔치기 도중에 끊긴 앱의 복구(강제로 끝난 작업의 잠금 포함), 띄우기 · 복사 실패의 사유, 작업 중단.
  put_shell v2
  mkdir -p "$NS/.modules-work" "$NS/modules.lock"; echo 999999 > "$NS/modules.lock/pid"
  mv "$NS/Nook Secrets.app" "$NS/.modules-work/Nook Secrets.app.previous"
  expect 끊긴교체복구 modules sync
  expect 끊긴교체복구:앱 secrets_is v2
  : > "$STATE/fail-io.github.idean3885.nook"; put_request install secrets
  expect 띄우기실패 code_is 1 modules job
  expect 띄우기실패:사유 job_status reason launch-failed
  rm "$STATE/fail-io.github.idean3885.nook"; expect 띄우기실패뒤다시 modules install secrets
  mv "$SHELL_AT/Contents/Resources/Modules/secrets.nookmodule" "$LAB/taken-out"; adhoc "$SHELL_AT"
  put_request install secrets
  expect 복사실패 code_is 1 modules job
  expect 복사실패:사유 job_status reason copy-failed
  expect 복사실패:쓰던앱 secrets_is v2; expect 복사실패:실행중 running_app NookSecrets
  put_shell v2; : > "$STATE/hold-NookSecrets"; : > "$STATE/hard-NookSecrets"; put_request install secrets
  modules job & JOB_PID=$!
  for _ in $(seq 25); do job_status state running && break; sleep 0.2; done
  expect 중단:진행중 job_status state running
  for _ in $(seq 50); do JOB="$(cat "$NS/modules.lock/pid" 2>/dev/null)" && [ -n "$JOB" ] && break; sleep 0.1; done
  kill -TERM "${JOB:-$JOB_PID}"; wait "$JOB_PID" 2>/dev/null
  expect 중단:사유 job_status reason interrupted; expect 중단:쓰던앱 secrets_is v2; expect 중단:뒷정리 clean_after
  rm "$STATE/hold-NookSecrets" "$STATE/hard-NookSecrets" "$H/.local/bin/nook"; echo mine > "$H/.local/bin/nook"
  expect 남의명령:설치 modules install secrets; expect 남의명령:제거 modules remove secrets
  expect 남의명령:보존 test "$(cat "$H/.local/bin/nook")" = mine
  report "설치가 실패하거나 끊겨도 쓰던 앱과 사유가 남고, Nook 이 만들지 않은 nook 은 건드리지 않는다"

  # 이전 버전에서 올라오기. Secrets 를 이어서 설치하고, 중간에 실패해 다시 실행해도 빠지지 않는다. 있던 캡처 앱도 바꾼다.
  old_nook() {  # old_nook <앱 자리> → 모듈 구조 이전의 Nook 이 돌고 있는 상태
    mkdir -p "$1/Contents/MacOS" "$1/Contents/Helpers" "$LA" "$H/.local/bin"
    cp "$STUB_BIN/NookShell" "$1/Contents/MacOS/Nook"; cp "$STUB_BIN/NookCLI" "$1/Contents/Helpers/nook"
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.idean3885.nook</string><key>CFBundleExecutable</key><string>Nook</string></dict></plist>' > "$1/Contents/Info.plist"
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>io.github.idean3885.nook</string><key>ProgramArguments</key><array><string>%s/Contents/MacOS/Nook</string></array><key>RunAtLoad</key><true/></dict></plist>' "$1" > "$LA/io.github.idean3885.nook.plist"
    HOME="$H" "$FAKE_BIN/launchctl" bootstrap gui/0 "$LA/io.github.idean3885.nook.plist"; ln -sfn "$1/Contents/Helpers/nook" "$H/.local/bin/nook"
    expect 이전버전실행중 running_app Nook
  }
  moved_up() { secrets_is "$1" && running_app NookSecrets && ! running_app Nook && link_at "$NS/Nook Secrets.app/Contents/Helpers/nook" && [ ! -e "$NS/migrate-secrets" ] && vault_kept; }
  new_home upgrade; put_vault; old_nook "$SHELL_AT"; ditto "$LAB/v1/Nook.app/Contents/Resources/Modules/capture.nookmodule" "$NS/Nook Capture.app"
  : > "$STATE/fail-io.github.idean3885.nook.shell"
  refuse 셸실행에서실패 install_nook v2 NOOK_UPDATE_JOB=1
  expect 실패뒤:셸은새것 test "$(plist "$SHELL_AT/Contents/Info.plist" CFBundleIdentifier)" = io.github.idean3885.nook.shell
  rm "$STATE/fail-io.github.idean3885.nook.shell" "$LA/io.github.idean3885.nook.plist"
  : > "$STATE/fail-io.github.idean3885.nook"
  refuse Secrets실행에서실패 install_nook v2 NOOK_UPDATE_JOB=1
  expect 모듈이실패해도셸은실행 running_app NookShell
  rm "$STATE/fail-io.github.idean3885.nook"; mv "$STATE/log" "$STATE/log.failed"
  expect 다시실행 install_nook v2 NOOK_UPDATE_JOB=1
  # 셸을 먼저 띄우면 셸이 바꾸는 중인 캡처를 연다.
  expect 다시실행:모듈뒤에셸 awk '/^open .*Nook Capture.app/ { app = NR } /^launchctl bootstrap .*nook\.shell\.plist/ { shell = NR } END { exit !(app && shell > app) }' "$STATE/log"
  expect 다시실행:Secrets moved_up v2
  expect 다시실행:캡처 capture_is v2
  expect 업데이트작업안:모듈작업등록 test -e "$STATE/reg-io.github.idean3885.nook.modules"
  expect 제거 modules remove secrets; expect 제거뒤업데이트 install_nook v1
  expect 제거:권한회수 grep -qx io.github.idean3885.nook "$STATE/revoked"
  refuse 제거뒤되살아남 test -e "$NS/Nook Secrets.app"
  # 앱을 지운 직후에 멈춘 이전 버전: 이전 앱을 가리키는 LaunchAgent 만 남았다.
  new_home upgrade-agent-only; put_vault; old_nook "$SHELL_AT"; mv "$SHELL_AT" "$H/gone"
  expect 앱없이LaunchAgent만 install_nook v1; expect 앱없이LaunchAgent만:Secrets moved_up v1
  # 홈 폴더 아래에 설치하던 버전(#1507 이전).
  new_home upgrade-home-folder; put_vault; old_nook "$H/Applications/Nook.app"
  expect 홈폴더설치본 install_nook v1; expect 홈폴더설치본:Secrets moved_up v1; refuse 홈폴더설치본:남음 test -e "$H/Applications/Nook.app"
  # 올라오던 중에 사람이 Secrets 를 제거하면 다음 실행이 되살리지 않는다.
  new_home upgrade-then-remove; put_vault; old_nook "$SHELL_AT"; : > "$STATE/fail-io.github.idean3885.nook"
  refuse 올라오다실패 install_nook v1; rm "$STATE/fail-io.github.idean3885.nook"
  expect 올라오다제거 modules remove secrets; expect 올라오다제거:다시실행 install_nook v1
  refuse 올라오다제거:되살아남 test -e "$NS/Nook Secrets.app"
  # 금고 파일만 남은 것은 이전 설치의 근거가 아니다.
  new_home vault-only; put_vault; expect 금고만 install_nook v1; expect 금고만:모듈없음 no_modules
  report "이전 버전에서 올라오면 Secrets 와 캡처를 이어서 설치하고, 실패 뒤 다시 실행해도 빠지지 않으며, 제거한 것은 되살리지 않는다"

  # Nook 전체 삭제 (docs/removal-policy.md, #1565): 안의 앱 → Nook 순서로 지우고 남는 것이 없다.
  uninstall() { lab -- "$PKG/scripts/uninstall.sh" "$@"; }
  put_uninstall() { printf '{"action":"uninstall","request":"2027-01-15T08:00:00Z"}' > "$NS/module-request"; }
  traces() {  # 지운 뒤 남은 것. 백업과 시험 도구의 파일은 뺀다
    find "$H" \( -type f -o -type l -o -name '*.app' -o -path "$NS" \) ! -path "$STATE/*" ! -path "$H/Documents/*"
    ls "$STATE" | grep -E '^(reg|run|cert)-'
  }
  clean() { [ -z "$(traces)" ] || { traces | sed 's/^/  남음 /'; return 1; }; }
  full_home() {  # full_home <이름> → 앱 셋과 앱 · 작업이 쓰면서 남기는 것이 모두 있는 상태
    local file id
    new_home "$1"
    expect "$1:설치" install_nook v1; put_vault
    for id in secrets capture monitor; do expect "$1:$id" modules install "$id"; done
    for file in password-rules.json remaining-originals.json update-status.json update-notified module-status.json hotkeys.json usage.log; do echo x > "$NS/$file"; done
    echo 'ops-agent local code signing' > "$NS/signing-key-acl-v2"; : > "$STATE/cert-ops-agent local code signing"
    mkdir -p "$H/Library/Logs/Nook" "$H/Library/Caches/Nook/dist" "$H/Library/Caches/Nook/build" "$H/Library/Preferences"
    echo x > "$H/Library/Logs/Nook/modules.log"; echo x > "$H/Library/Caches/Nook/build/x"
    for id in nook nook.shell nook.capture nook.monitor; do
      echo x > "$H/Library/Preferences/io.github.idean3885.$id.plist"
      mkdir -p "$H/Library/Caches/io.github.idean3885.$id"; echo x > "$H/Library/Caches/io.github.idean3885.$id/x"
    done
    mv "$STATE/log" "$STATE/log.install"
  }
  whole() { secrets_is v1 && capture_is v1 && monitor_is v1 && vault_kept && running_app NookShell && running_app NookSecrets && [ -e "$STATE/cert-ops-agent local code signing" ]; }

  full_home uninstall
  : > "$STATE/say-cancel"; expect 취소 code_is 1 uninstall; expect 취소:그대로 whole; rm "$STATE/say-cancel"
  expect 옵션거부 code_is 64 uninstall --delete-vault; expect 옵션거부:그대로 whole
  : > "$STATE/log"; : > "$STATE/delete-backup"
  expect 삭제 uninstall; expect 삭제:흔적없음 clean; refuse 삭제:백업 test -e "$H/Documents/Nook 백업"
  expect 삭제:한번만물음 test "$(grep -c 'display dialog' "$STATE/log")" = 1
  expect 삭제:앱이모두스스로지움 test "$(grep -c '^remove-data ' "$STATE/log")" = 3
  # Nook 이 먼저 끝나면 실패했을 때 알릴 곳이 없다.
  expect 삭제:Nook은마지막 awk '/^remove-data / { app = NR } /^osascript .*nook.shell$/ { shell = NR } END { exit !(app && shell > app) }' "$STATE/log"
  for id in nook nook.capture nook.monitor nook.shell; do expect "삭제:권한회수:$id" grep -qx "io.github.idean3885.$id" "$STATE/revoked"; done
  expect 한번더 uninstall; expect 한번더:흔적없음 clean
  expect 다시설치 install_nook v2; expect 다시설치:모듈없음 no_modules
  report "Nook 삭제는 한 번 묻고 안의 앱 → Nook 순서로 지우며, 앱 · 등록 · 권한 · 금고 · 백업 · 인증서가 남지 않는다"

  # Nook 화면에서 삭제: launchd 작업이 자기가 든 앱까지 지운다. 이미 확인받아 다시 묻지 않는다. 작업 등록은 맨 끝에 내린다.
  full_home uninstall-job
  put_uninstall; expect 작업 modules job; expect 작업:흔적없음 clean
  refuse 작업:다시물음 grep -q 'display dialog' "$STATE/log"
  expect 작업:백업은답한대로 test "$(cat "$H/Documents/Nook 백업/vault.nook")" = backup
  expect 작업:등록은맨끝 test "$(grep '^launchctl bootout' "$STATE/log" | tail -1 | sed 's/.*\///')" = io.github.idean3885.nook.modules
  # 한 앱이 지우지 못하면 멈춘다. Nook 은 계속 돌고, 다시 삭제할 수 있다.
  full_home uninstall-stops
  : > "$STATE/refuse-NookSecrets"; put_uninstall
  expect 멈춤 code_is 1 modules job; expect 멈춤:사유 job_status reason data-failed; expect 멈춤:어느앱 job_status module secrets
  expect 멈춤:Nook running_app NookShell; expect 멈춤:Secrets secrets_is v1; expect 멈춤:금고 vault_kept; expect 멈춤:작업등록 test -e "$STATE/reg-io.github.idean3885.nook.modules"
  rm "$STATE/refuse-NookSecrets"; put_uninstall; expect 다시삭제 modules job; expect 다시삭제:흔적없음 clean
  # 삭제할 줄 모르는 이전 버전의 앱이 있으면 아무것도 지우기 전에 멈춘다. 부르면 지우지 않고 떠 버린다.
  full_home uninstall-old-app
  for app in "$NS/Nook Secrets.app" "$SHELL_AT/Contents/Resources/Modules/secrets.nookmodule"; do plutil -remove NookRemovesData "$app/Contents/Info.plist"; adhoc "$app"; done
  adhoc "$SHELL_AT"
  expect 이전앱 code_is 1 uninstall; refuse 이전앱:부름 grep -q '^remove-data' "$STATE/log"; expect 이전앱:캡처그대로 capture_is v1; expect 이전앱:금고 vault_kept
  report "Nook 화면에서 삭제하면 자기 작업까지 정리하고, 한 앱이라도 지우지 못하면 Nook 을 남기고 멈춘다"

  # Nook 이 없거나(휴지통에 버림) 이전 버전이어도 지운다. 이름이 같은 다른 앱과 남의 nook 명령은 두고 간다.
  full_home no-shell; mv "$SHELL_AT" "$STATE/shell-gone"; expect 셸없이 uninstall; expect 셸없이:흔적없음 clean
  # 지울 수 없는 것은 자리를 알린다: 금고를 지울 Secrets 가 어디에도 없을 때, 키체인이 거부할 때.
  new_home friend-old; put_vault; old_nook "$SHELL_AT"; expect 이전버전 uninstall
  refuse 이전버전:실행중 running_app Nook; refuse 이전버전:앱 test -e "$SHELL_AT"; expect 이전버전:금고 vault_kept; expect 이전버전:안내 grep -qF "$NS" "$LAB/last.log"
  full_home cert-stays; : > "$STATE/keep-cert"; expect 인증서거부 uninstall
  expect 인증서거부:안내 grep -q '키체인 접근에서 「ops-agent local code signing」' "$LAB/last.log"; expect 인증서거부:표식 test -f "$NS/signing-key-acl-v2"
  new_home friend-other; mkdir -p "$SHELL_AT/Contents" "$H/.local/bin"; echo mine > "$H/.local/bin/nook"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.nook</string></dict></plist>' > "$SHELL_AT/Contents/Info.plist"
  expect 다른앱 uninstall; expect 다른앱:보존 test -f "$SHELL_AT/Contents/Info.plist"; expect 남의명령:보존 test -f "$H/.local/bin/nook"
  report "Nook 이 없어도 삭제되고, 지우지 못한 것은 자리를 알리며, Nook 이 만들지 않은 것은 두고 간다"

  # 설치 전 점검. 맞지 않으면 아무것도 바꾸기 전에 할 일을 알리고 멈춘다.
  new_home preflight
  blocked() { code_is 69 install_nook v1 && grep -q "$1" "$LAB/last.log" && [ ! -e "$SHELL_AT" ] && [ ! -e "$NS" ]; }
  echo 12.7.6 > "$STATE/macos"; expect 낮은macOS blocked 'macOS 13 이상'; rm "$STATE/macos"
  echo 13.6 > "$STATE/macos"; expect 맞는macOS install_nook v1
  expect 캡처안내 grep -q 'Capture 는 macOS 14 이상' "$LAB/last.log"
  report "설치 전에 macOS 를 확인하고, 맞지 않으면 할 일을 알리고 멈춘다"

  # 릴리즈의 앱 받기 (ADR-0057, #1533). 릴리즈 포장과 같은 함수로 묶고, 받기 → 대조 → 다시 서명 → 교체를 실제로 돌린다.
  TAG="v$(tr -d '[:space:]' < "$PKG/../../VERSION")"; SERVER="$LAB/releases"; mkdir -p "$SERVER/$TAG"
  pack() { /bin/bash -c '. "$1/modules.sh"; . "$1/app.sh"; pack_app "$2" "$3"' bash "$PKG/scripts" "$LAB/$1/Nook.app" "$2"; }
  release_install() { lab NOOK_DIST="$H/dist" NOOK_RELEASES_URL="file://$SERVER" NOOK_SIGN_ID=- -- "$PKG/scripts/install.sh" "$@"; }
  # 이 맥의 신원으로 서명하는지: 시험은 애드혹 신원을 쓰므로, 서명 명령이 명령줄 도구 · 모듈 · 셸에 모두 불렸는지 본다.
  resigned() {
    local log="$LAB/sign-log" code; mkdir -p "$LAB/sign-bin"; : > "$log"
    printf '#!/bin/bash\ncase "$*" in *--sign*) echo "$*" >> "%s" ;; esac\nexec /usr/bin/codesign "$@"\n' "$log" > "$LAB/sign-bin/codesign"; chmod +x "$LAB/sign-bin/codesign"
    lab NOOK_DIST="$H/dist" NOOK_RELEASES_URL="file://$SERVER" NOOK_SIGN_ID=- PATH="$LAB/sign-bin:$NO_DEV:/usr/bin:/bin:/usr/sbin:/sbin" -- "$PKG/scripts/install.sh" || return 1
    for code in Helpers/nook secrets.nookmodule capture.nookmodule Nook.app; do grep -qE -- "--options runtime .*--sign - .*$code\$" "$log" || return 1; done
  }
  exe_is() { grep -aq "$1-NookShell" "$SHELL_AT/Contents/MacOS/NookShell" && codesign --verify --deep --strict "$SHELL_AT" 2>/dev/null && running_app NookShell; }
  kept() { local want="$1"; shift; code_is "$want" release_install "$@" && exe_is "$NOW"; }
  new_home release; printf 'proto = "=https"\n' > "$H/.curlrc"; NOW=v1
  expect 포장 pack v1 "$SERVER/$TAG"
  expect 받아설치 release_install; expect 받아설치:앱 exe_is v1
  expect 받아설치:모듈 modules install secrets
  expect 다시서명 resigned
  # 원본과 다르면 멈추고 쓰던 앱이 그대로 돈다. 서버에는 다른 앱(v2)을 두어, 설치되면 드러나게 한다.
  expect 새앱포장 pack v2 "$SERVER/$TAG"
  cp -R "$SERVER" "$LAB/releases.good"; restore() { rm -rf "${SERVER:?}"; cp -R "$LAB/releases.good" "$SERVER"; }
  printf x >> "$SERVER/$TAG/Nook.zip"; expect 바뀐앱 kept 78; restore
  rm "$SERVER/$TAG/Nook.zip.sha256"; expect 체크섬없음 kept 76; restore
  : > "$SERVER/$TAG/Nook.zip.sha256"; expect 빈체크섬 kept 78; restore
  rm "$SERVER/$TAG/Nook.zip"; expect 앱없음 kept 76; restore
  expect 깨진서명:포장 pack tampered "$SERVER/$TAG"; expect 깨진서명 kept 78; restore
  mkdir -p "$LAB/oldver"; ditto "$LAB/v2/Nook.app" "$LAB/oldver/Nook.app"
  plutil -replace CFBundleShortVersionString -string 0.0.1 "$LAB/oldver/Nook.app/Contents/Info.plist"; adhoc "$LAB/oldver/Nook.app"
  expect 다른버전:포장 pack oldver "$SERVER/$TAG"; expect 다른버전 kept 78; restore
  # --from: 폴더의 앱도 같은 대조 · 서명을 지난다.
  mkdir -p "$LAB/candidate"; expect 후보:포장 pack v2 "$LAB/candidate"
  cp -R "$LAB/candidate" "$LAB/candidate-bad"; printf x >> "$LAB/candidate-bad/Nook.zip"
  expect 바뀐후보 kept 78 --from "$LAB/candidate-bad"
  expect 없는폴더 kept 64 --from "$LAB/nosuch"
  rm -rf "${SERVER:?}"; expect 후보설치 release_install --from "$LAB/candidate"; expect 후보설치:앱 exe_is v2
  expect 개발도구안씀 test ! -e "$LAB/dev-used"
  [ ! -e "$LAB/dev-used" ] || sort -u "$LAB/dev-used" | head -5
  report "릴리즈의 앱을 개발 도구 없이 받아 원본과 대조하고 다시 서명해 설치하며, 다르면 쓰던 앱을 그대로 둔다"

  # 시험용 환경 변수는 실제 홈 · 실제 앱 자리와 함께 쓸 수 없다. 이 변수로 실제 설치의 같은 인증서 확인을 끄지 못하게 한다.
  # 막지 못해도 아무것도 바뀌지 않게 목록에 없는 id 로 부른다(막으면 64, 막지 못하면 65).
  REAL_HOME="$(eval "echo ~$(id -un)")"
  guard() { code_is 64 lab "$@" -- "$PKG/scripts/modules.sh" remove nosuch; }
  new_home inside; ln -s "$REAL_HOME" "$LAB/real-home"
  expect 격리되면실행 code_is 65 lab -- "$PKG/scripts/modules.sh" remove nosuch
  expect 실제홈 guard HOME="$REAL_HOME"
  expect 실제홈링크 guard HOME="$LAB/real-home"
  expect 실제앱자리 guard NOOK_SHELL_APP=/Applications/Nook.app
  expect 실제앱자리:대소문자 guard NOOK_SHELL_APP=/applications/Nook.app
  expect 기본앱자리 guard NOOK_SHELL_APP=
  expect 실제명령 guard NOOK_TEST_BIN=
  # 릴리즈 주소 변수만 켜도 시험 모드다. 실제 홈에서 이 변수로 받을 앱의 출처를 바꿀 수 없다.
  expect 릴리즈주소만 guard HOME="$REAL_HOME" NOOK_SHELL_APP= NOOK_TEST_BIN= NOOK_TEST_ADHOC= NOOK_RELEASES_URL=http://127.0.0.1:9/
  new_home outside; mkdir -p "$LAB/elsewhere"; ln -s "$LAB/elsewhere" "$H/Library"
  expect 밖을가리키는홈 guard HOME="$H"
  expect 설치명령도막음 code_is 64 install_nook v1
  expect 막으면쓰지않음 test -z "$(ls -A "$LAB/elsewhere")"
  report "시험용 환경 변수는 실제 홈 · 앱 자리 · 명령에서 켤 수 없다"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
