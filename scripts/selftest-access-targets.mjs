#!/usr/bin/env node
/**
 * selftest-access-targets.mjs — 접근 대상 허용 목록 가드 자체 점검 (#1327).
 *
 * `access-targets-rules.mjs` 나 `pre-tool-use.mjs` 의 접근 대상 블록, `action-gate-allow.sh` 의 긴급 갈래를 고쳤으면 돌린다.
 * 가드는 발동할 때만 존재가 드러나므로 조용히 무력화되면 신호가 없다.
 * 실제 훅을 실행한다. 클러스터 · 서버에는 닿지 않는다(명령은 판정만 받고 실행되지 않는다).
 * HOME 을 임시 경로로 돌려 사용자의 마커 · kubeconfig · 목록을 건드리지 않고, OPS_AGENT_ACCESS_TARGETS 로 목록 파일을 바꾼다.
 *
 * 사용: node scripts/selftest-access-targets.mjs
 * 종료 코드: 실패 1, 전부 통과 0
 */
import { spawnSync } from 'child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync, readFileSync, realpathSync } from 'fs';
import { tmpdir } from 'os';
import { fileURLToPath } from 'url';
import { dirname, join } from 'path';

const here = dirname(fileURLToPath(import.meta.url));
const hook = join(here, 'pre-tool-use.mjs');
const allowScript = join(here, 'action-gate-allow.sh');
const MARK = '[ops-agent 접근 대상 허용 목록';
const GATE_MARK = '[ops-agent 한시 권한';

const base = realpathSync(mkdtempSync(join(tmpdir(), 'ops-access-targets-')));
const HOME = join(base, 'home');
mkdirSync(join(HOME, '.kube'), { recursive: true });
const kubeconfig = (path, current) => {
  const head = 'apiVersion: v1\nkind: Config\nclusters: []\ncontexts:\n- name: dev-ctx\n  context: {cluster: c1}\n- name: prod-ctx\n  context: {cluster: c2}\n';
  writeFileSync(path, head + (current === undefined ? '' : `current-context: ${current}\n`));
  return path;
};
// 한 파일에 비운영 · 운영 컨텍스트가 섞여 있고 current-context 가 운영이다
const KC_SHARED = kubeconfig(join(base, 'kc-shared'), 'prod-ctx');
const KC_DEV = kubeconfig(join(base, 'kc-dev'), 'dev-ctx');
const KC_UNLISTED = kubeconfig(join(base, 'kc-unlisted'), 'other-ctx');
const KC_STOPPED = kubeconfig(join(base, 'kc-stopped'), 'stopped-ctx');
const KC_NOCUR = kubeconfig(join(base, 'kc-nocurrent'));
const KC_EMPTYCUR = kubeconfig(join(base, 'kc-emptycurrent'), '""');
kubeconfig(join(HOME, '.kube', 'config'), 'home-ctx');
// kubeconfig 키만 있는 항목: 파일 경로로 대조한다 (~ 전개)
const KC_LEGACY = kubeconfig(join(HOME, '.kube', 'legacy'), 'legacy-ctx');

const LIST = join(base, 'access-targets.local.json');
writeFileSync(LIST, JSON.stringify({
  kube: [
    { context: 'dev-ctx', mode: 'all' },
    { context: 'prod-ctx', mode: 'scoped', namespaces: ['app'], clusterResources: ['nodes'] },
    { kubeconfig: '~/.kube/legacy', mode: 'all' },
    { context: 'stopped-ctx', mode: 'all', stopped: { since: '2026-11-25', reason: '노드 전체 중지', source: '사이트 상태 자산' } },
  ],
  ssh: [{ host: 'bastion.example.com' }, { host: 'app.example.com' }, { host: 'down.example.com', stopped: { reason: '서버 반납' } }],
  db: [
    { host: 'db.example.com', mode: 'scoped', schemas: ['app'] },
    { host: 'db-dev.example.com', mode: 'all' },
    { host: 'db-stopped.example.com', mode: 'all', stopped: { since: '2026-11-25', reason: 'DB 중지' } },
    { host: 'db-noreason.example.com', mode: 'all', stopped: { since: '2026-11-25' } },
  ],
}));
const MISSING = join(base, 'none.json');
const EMPTY_KITS = join(base, 'toolkits-empty');
mkdirSync(EMPTY_KITS);

const MARKER_DIR = join(HOME, '.claude', 'ops-agent', '.cache');
const MARKER = join(MARKER_DIR, 'action-gate-allow.json');
const writeMarker = scopes => { mkdirSync(MARKER_DIR, { recursive: true }); writeFileSync(MARKER, JSON.stringify({ expiresAt: Date.now() + 600000, scopes })); };
const clearMarker = () => rmSync(MARKER, { force: true });

const bash = command => ['Bash', { command }];
// [이름, 도구, 입력, 기대(pass|deny|gate), 옵션 { list, env, marker }]
// gate = 접근 대상은 통과하고 기존 한시 권한이 막는다
const CASES = [
  // kube
  ['미등록 kube 차단', ...bash(`kubectl --kubeconfig ${KC_UNLISTED} get pods -n app`), 'deny'],
  ['기본 ~/.kube/config 미등록 차단', ...bash('kubectl get pods -n app'), 'deny'],
  ['all 대상 통과', ...bash(`kubectl --kubeconfig ${KC_DEV} get pods -A`), 'pass'],
  ['scoped 범위 안 통과', ...bash(`kubectl --kubeconfig ${KC_SHARED} get pods -n app`), 'pass'],
  ['scoped 범위 안 붙여 쓴 -napp 통과', ...bash(`kubectl --kubeconfig=${KC_SHARED} logs deploy/x -napp`), 'pass'],
  ['scoped 범위 밖 차단', ...bash(`kubectl --kubeconfig ${KC_SHARED} get pods -n kube-system`), 'deny'],
  ['scoped -A 차단', ...bash(`kubectl --kubeconfig ${KC_SHARED} get pods -A`), 'deny'],
  ['scoped --all-namespaces 차단', ...bash(`kubectl --kubeconfig ${KC_SHARED} get secrets --all-namespaces`), 'deny'],
  ['scoped 네임스페이스 미지정 차단', ...bash(`kubectl --kubeconfig ${KC_SHARED} get pods`), 'deny'],
  ['clusterResources 통과', ...bash(`kubectl --kubeconfig ${KC_SHARED} get nodes`), 'pass'],
  ['clusterResources 밖 클러스터 조회 차단', ...bash(`kubectl --kubeconfig ${KC_SHARED} get namespaces`), 'deny'],
  ['같은 파일 --context 비운영(all) 통과', ...bash(`kubectl --kubeconfig ${KC_SHARED} --context dev-ctx get pods -A`), 'pass'],
  ['같은 파일 --context 운영(scoped) 범위 규칙', ...bash(`kubectl --kubeconfig ${KC_SHARED} --context=prod-ctx get pods -A`), 'deny'],
  ['비운영 파일에서 --context 운영 범위 밖 차단', ...bash(`kubectl --kubeconfig ${KC_DEV} --context prod-ctx get pods -n kube-system`), 'deny'],
  ['current-context 없는 파일 차단', ...bash(`kubectl --kubeconfig ${KC_NOCUR} get pods -n app`), 'deny'],
  ['current-context 빈 값 파일 차단', ...bash(`kubectl --kubeconfig ${KC_EMPTYCUR} get pods -n app`), 'deny'],
  ['없는 kubeconfig 파일 차단', ...bash(`kubectl --kubeconfig ${join(base, 'nope')} get pods -n app`), 'deny'],
  ['kubeconfig 키 항목 ~ 경로 통과', ...bash('kubectl --kubeconfig ~/.kube/legacy get pods'), 'pass'],
  ['export KUBECONFIG 체인 미등록 차단', ...bash(`export KUBECONFIG=${KC_UNLISTED} && kubectl get pods -n app`), 'deny'],
  ['export KUBECONFIG 체인 등록 통과', ...bash(`export KUBECONFIG=${KC_DEV}; kubectl get pods`), 'pass'],
  ['앞 세그먼트 대입 KUBECONFIG 통과', ...bash(`KUBECONFIG=${KC_DEV}\nkubectl get pods`), 'pass'],
  ['같은 명령 KUBECONFIG= 대입 범위 밖 차단', ...bash(`KUBECONFIG=${KC_SHARED} kubectl get pods -n other`), 'deny'],
  ['--kubeconfig 가 KUBECONFIG 를 이김', ...bash(`KUBECONFIG=${KC_DEV} kubectl --kubeconfig ${KC_UNLISTED} get pods`), 'deny'],
  ['KUBECONFIG 여러 파일: current-context 가진 첫 파일', ...bash(`KUBECONFIG=${KC_NOCUR}:${KC_DEV} kubectl get pods -A`), 'pass'],
  ['훅 환경 KUBECONFIG 통과', ...bash('kubectl get pods'), 'pass', { env: { KUBECONFIG: KC_DEV } }],
  ['sudo 앞 kubectl 미등록 차단', ...bash(`sudo kubectl --kubeconfig ${KC_UNLISTED} get pods`), 'deny'],
  ['kubectl config 는 클러스터에 닿지 않아 통과', ...bash('kubectl config get-contexts'), 'pass'],
  ['범위 안 쓰기는 한시 권한을 그대로 거침', ...bash(`kubectl --kubeconfig ${KC_SHARED} delete pod x -n app`), 'gate'],
  ['범위 안 exec 는 한시 권한을 그대로 거침', ...bash(`kubectl --kubeconfig ${KC_DEV} exec -it x -- sh`), 'gate'],
  // ssh · scp · sftp
  ['ssh 미등록 차단', ...bash('ssh user@unknown.example.com uptime'), 'deny'],
  ['ssh 등록 통과', ...bash('ssh -i ~/.ssh/k -p 22 user@app.example.com uptime'), 'pass'],
  ['ssh -J 점프 미등록 차단', ...bash('ssh -J jump.example.com app.example.com'), 'deny'],
  ['ssh -J 점프 · 목적지 등록 통과', ...bash('ssh -J ops@bastion.example.com:22 user@app.example.com'), 'pass'],
  ['ssh 등록 점프 · 미등록 목적지 차단', ...bash('ssh -J bastion.example.com other.example.com'), 'deny'],
  ['ssh -o ProxyJump 미등록 차단', ...bash('ssh -o ProxyJump=evil.example.com app.example.com'), 'deny'],
  ['ssh -o ProxyCommand 안 ssh 미등록 차단', ...bash('ssh -o "ProxyCommand=ssh -W %h:%p evil.example.com" app.example.com'), 'deny'],
  ['ssh -o ProxyCommand 안 ssh 등록 통과', ...bash('ssh -o "ProxyCommand ssh -W %h:%p bastion.example.com" app.example.com'), 'pass'],
  ['ssh URL 형식 미등록 차단', ...bash('ssh ssh://u@unknown.example.com:2222'), 'deny'],
  ['scp 등록 대상으로 올림 통과', ...bash('scp ./a.txt bastion.example.com:/tmp/'), 'pass'],
  ['scp 미등록에서 내려받음 차단', ...bash('scp u@unknown.example.com:/etc/hosts ./x'), 'deny'],
  ['sftp 미등록 차단', ...bash('sftp u@unknown.example.com'), 'deny'],
  ['ssh 호스트 대소문자 무시', ...bash('ssh APP.example.com'), 'pass'],
  // DB
  ['db 미등록 차단', ...bash('mysql -h unknown.example.com -u u app'), 'deny'],
  ['db scoped 스키마 밖 차단', ...bash('mysql -h db.example.com -u u other'), 'deny'],
  ['db scoped -D 등록 통과', ...bash('mysql -h db.example.com -u u -D app -e "select 1"'), 'pass'],
  ['db scoped 붙여 쓴 -hhost -papp 비밀번호 자리 무시', ...bash('mysql -hdb.example.com -u u -pXX app'), 'pass'],
  ['db scoped 데이터베이스 미지정 차단', ...bash('mysql --host=db.example.com -u u'), 'deny'],
  ['mariadb 미등록 차단', ...bash('mariadb --host unknown.example.com app'), 'deny'],
  ['psql 등록 통과', ...bash('psql -h db.example.com -d app -c "select 1"'), 'pass'],
  // 중지된 대상 (#1338). 범위 · 긴급 갈래와 무관하게 실행 전에 거절한다
  ['중지된 kube 대상 차단', ...bash(`kubectl --kubeconfig ${KC_STOPPED} get pods -n app`), 'deny'],
  ['중지된 ssh 대상 차단', ...bash('ssh down.example.com uptime'), 'deny'],
  ['중지된 db 대상 차단', ...bash('mysql -h db-stopped.example.com -u u app'), 'deny'],
  ['중지된 db 대상은 긴급 갈래로도 차단', ...bash('mysql -h db-stopped.example.com -u u app'), 'deny', { marker: ['access-emergency'] }],
  ['사유 없는 중지 표시는 중지로 보지 않음', ...bash('mysql -h db-noreason.example.com -u u app'), 'pass'],
  ['psql 연결 문자열 스키마 밖 차단', ...bash('psql "host=db.example.com dbname=other"'), 'deny'],
  ['psql URI 미등록 차단', ...bash('psql postgresql://u@unknown.example.com:5432/app'), 'deny'],
  ['psql all 대상 통과', ...bash('psql -h db-dev.example.com'), 'pass'],
  ['호스트 미지정(로컬 소켓)은 판정 안 함', ...bash('mysql -u root app'), 'pass'],
  // 목록 파일 · 긴급 갈래
  ['목록 파일 없음 통과', ...bash(`kubectl --kubeconfig ${KC_UNLISTED} get pods`), 'pass', { list: MISSING }],
  ['access-emergency 개방 뒤 미등록 kube 통과', ...bash(`kubectl --kubeconfig ${KC_UNLISTED} get pods -A`), 'pass', { marker: ['access-emergency'] }],
  ['access-emergency 개방 뒤 범위 밖 통과', ...bash(`kubectl --kubeconfig ${KC_SHARED} get pods -n kube-system`), 'pass', { marker: ['access-emergency'] }],
  ['access-emergency 개방 뒤 미등록 ssh 통과', ...bash('ssh unknown.example.com'), 'pass', { marker: ['access-emergency'] }],
  ['access-emergency 개방 뒤 쓰기는 한시 권한 차단', ...bash(`kubectl --kubeconfig ${KC_UNLISTED} delete pod x -n app`), 'gate', { marker: ['access-emergency'] }],
  ['all 개방으로는 통과하지 않음', ...bash(`kubectl --kubeconfig ${KC_UNLISTED} get pods`), 'deny', { marker: ['all'] }],
  ['환경 변수 전체 개방으로도 통과하지 않음', ...bash('ssh unknown.example.com'), 'deny', { env: { OPS_AGENT_ACTION_GATE_ALLOW: '1' } }],
  // 등록은 사람이 한다
  ['목록 파일 Edit 차단', 'Edit', { file_path: '/x/access-targets.local.json', old_string: 'a', new_string: 'b' }, 'deny'],
  ['목록 원천 Write 차단', 'Write', { file_path: '/x/config/access-targets.json', content: '{}' }, 'deny'],
  ['목록 파일 리다이렉트 차단', ...bash('echo {} > ~/.claude/ops-agent/access-targets.local.json'), 'deny'],
  ['목록 파일 sed -i 차단', ...bash("sed -i '' s/a/b/ ~/.claude/ops-agent/access-targets.local.json"), 'deny'],
  ['목록 파일 조회 통과', ...bash('cat ~/.claude/ops-agent/access-targets.local.json'), 'pass'],
  ['예시 스키마 Edit 통과', 'Edit', { file_path: '/x/templates/access-targets.example.json', old_string: 'a', new_string: 'b' }, 'pass'],
  ['등록 스크립트 실행 차단', ...bash('bash ~/x/scripts/access-targets.sh add ssh host.example.com'), 'deny'],
  ['등록 스크립트 목록 파일 없어도 차단', ...bash('~/x/access-targets.sh add ssh host.example.com'), 'deny', { list: MISSING }],
  ['등록 스크립트 조회 통과', ...bash('bash ~/x/scripts/access-targets.sh list'), 'pass'],
];

function runHook(tool, input, { list = LIST, env = {}, kits = EMPTY_KITS } = {}) {
  const baseEnv = { ...process.env };
  delete baseEnv.KUBECONFIG;
  delete baseEnv.OPS_AGENT_ACTION_GATE_ALLOW;
  delete baseEnv.OPS_AGENT_CLUSTER_WRITE_ALLOW;
  const r = spawnSync('node', [hook], {
    input: JSON.stringify({ tool_name: tool, tool_input: input, cwd: base, session_id: 'selftest-access-targets' }),
    encoding: 'utf8',
    env: {
      ...baseEnv, HOME, OPS_AGENT_ACCESS_TARGETS: list, OPS_AGENT_REPO_ALLOWLIST: MISSING, OPS_AGENT_TOOLKIT_ROOTS: kits,
      OPS_AGENT_FINAL_CHECK_DISABLE: '1', ...env,
    },
  });
  let reason = '';
  try { reason = JSON.parse(r.stdout).hookSpecificOutput?.permissionDecisionReason || ''; } catch { reason = ''; }
  return reason;
}
const classify = reason => (reason.includes(MARK) ? 'deny' : reason.includes(GATE_MARK) ? 'gate' : 'pass');

let fail = 0;
let total = 0;
const report = (ok, line, detail) => { total++; if (!ok) fail++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${line}${ok || !detail ? '' : `\n     ${detail}`}`); };

for (const [name, tool, input, want, opts = {}] of CASES) {
  if (opts.marker) writeMarker(opts.marker); else clearMarker();
  const reason = runHook(tool, input, opts);
  const got = classify(reason);
  report(got === want, `${name} (기대 ${want}, 결과 ${got})`, reason.split('\n')[0]);
}
clearMarker();

// 차단 안내: 두 길(등록 · 긴급 갈래)을 한 번에, 이유와 식별값을 담는다. 설치된 등록 스크립트가 있으면 그 명령
const KITS = join(base, 'toolkits');
mkdirSync(join(KITS, 'corp-kit', 'scripts'), { recursive: true });
writeFileSync(join(KITS, 'corp-kit', 'scripts', 'access-targets.sh'), '#!/bin/bash\n');
const HINT_CASES = [
  ['안내: 미등록 이유 · 식별값 · 두 길', `kubectl --kubeconfig ${KC_UNLISTED} get pods`, EMPTY_KITS,
    ['등록되지 않은 대상', 'other-ctx', 'access-targets.local.json', 'action-gate-allow.sh on access-emergency']],
  ['안내: 범위 밖 이유', `kubectl --kubeconfig ${KC_SHARED} get pods -n kube-system`, EMPTY_KITS, ['허용 범위 밖', 'kube-system']],
  ['안내: 범위 미지정 이유', 'mysql -h db.example.com', EMPTY_KITS, ['범위 미지정', 'db.example.com']],
  ['안내: 등록 스크립트 설치 → 그 명령', 'ssh unknown.example.com', KITS,
    [join(KITS, 'corp-kit', 'scripts', 'access-targets.sh'), 'action-gate-allow.sh on access-emergency']],
];
for (const [name, command, kits, needles] of HINT_CASES) {
  const reason = runHook('Bash', { command }, { kits });
  const missing = needles.filter(n => !reason.includes(n));
  report(reason.includes(MARK) && !missing.length, name, `빠진 문구: ${missing.join(' · ')} / ${reason.slice(0, 200)}`);
}

// 개방 명령은 이 명령에 필요한 갈래와 지금 열린 갈래를 한 줄에 담는다 (#1418). `on` 은 열린 갈래를 대체하므로
// 한쪽만 제시하면 앞 갈래가 닫혀 같은 명령이 다른 가드에 다시 막힌다.
// [이름, 명령, 마커, 기대 판정, 들어 있어야 할 문구, 없어야 할 문구]
const CARRY_CASES = [
  ['범위 밖 쓰기 · 닫힘 → 긴급 갈래와 쓰기 갈래를 함께', `kubectl --kubeconfig ${KC_UNLISTED} patch cm x -n app -p '{}'`, null, 'deny',
    ['on access-emergency,cluster-write'], []],
  ['범위 밖 조회 · 쓰기 갈래 열림 → 열린 쓰기 갈래를 함께', `kubectl --kubeconfig ${KC_UNLISTED} get pods`, ['cluster-write'], 'deny',
    ['on access-emergency,cluster-write'], []],
  ['범위 밖 조회 · 닫힘 → 긴급 갈래만, 기본 15분 안내', `kubectl --kubeconfig ${KC_UNLISTED} get pods`, null, 'deny',
    ['on access-emergency`', '기본 15분'], ['on access-emergency,']],
  ['범위 밖 조회 · all 열림 → all 을 함께(all 은 긴급 갈래를 포함하지 않음)', `kubectl --kubeconfig ${KC_UNLISTED} get pods`, ['all'], 'deny',
    ['on access-emergency,all`'], []],
  ['범위 밖 조회 · unscoped 표시는 싣지 않음', `kubectl --kubeconfig ${KC_UNLISTED} get pods`, ['unscoped', 'cluster-write'], 'deny',
    ['on access-emergency,cluster-write`'], ['unscoped']],
  ['중지된 대상 · 쓰기 갈래 열림 → 개방 명령을 싣지 않음', 'mysql -h db-stopped.example.com -u u app', ['cluster-write'], 'deny',
    ['중지된 대상'], ['action-gate-allow.sh']],
  ['긴급 갈래 열림 · 범위 밖 쓰기 → 쓰기 갈래와 긴급 갈래를 함께', `kubectl --kubeconfig ${KC_UNLISTED} patch cm x -n app -p '{}'`, ['access-emergency'], 'gate',
    ['on cluster-write,access-emergency'], []],
  ['긴급 갈래 열림 · 범위 안 쓰기 → 긴급 갈래는 싣지 않음(#1327)', `kubectl --kubeconfig ${KC_SHARED} delete pod x -n app`, ['access-emergency'], 'gate',
    ['on cluster-write\n'], ['access-emergency']],
];
for (const [name, command, marker, want, needles, absent] of CARRY_CASES) {
  if (marker) writeMarker(marker); else clearMarker();
  const reason = runHook('Bash', { command });
  const got = classify(reason);
  const cmdLine = reason.split('\n').find(l => l.includes('action-gate-allow.sh')) || '';
  const missing = needles.filter(n => !(reason.includes(n)));
  const extra = absent.filter(n => cmdLine.includes(n));
  report(got === want && !missing.length && !extra.length, `갈래 함께 담기: ${name} (기대 ${want}, 결과 ${got})`,
    `빠진 문구: ${missing.join(' · ')} / 남은 문구: ${extra.join(' · ')} / ${cmdLine}`);
}
clearMarker();

// 긴급 갈래 개방 시간: 이 갈래만 열면 기본 15분, 다른 갈래와 함께면 30분. 개방 스크립트를 임시 HOME 에서 실행한다
const TTL_CASES = [
  ['긴급 갈래만 → 15분', 'access-emergency', 15],
  ['긴급 갈래와 다른 갈래 → 30분', 'access-emergency,repo-merge', 30],
  ['다른 갈래 → 30분', 'repo-merge', 30],
];
for (const [name, scopes, minutes] of TTL_CASES) {
  clearMarker();
  const before = Date.now();
  const res = spawnSync('bash', [allowScript, 'on', scopes], { encoding: 'utf8', env: { ...process.env, HOME } });
  let got = null;
  try { got = Math.round((JSON.parse(readFileSync(MARKER, 'utf8')).expiresAt - before) / 60000); } catch { got = null; }
  report(res.status === 0 && got === minutes, `개방 시간: ${name} (기대 ${minutes}분, 결과 ${got}분)`, (res.stderr || '').trim());
}
// all 로 다시 열면 긴급 갈래가 닫힌다는 것을 알린다
{
  clearMarker();
  spawnSync('bash', [allowScript, 'on', 'access-emergency'], { encoding: 'utf8', env: { ...process.env, HOME } });
  const res = spawnSync('bash', [allowScript, 'on', 'all'], { encoding: 'utf8', env: { ...process.env, HOME } });
  report((res.stderr || '').includes('access-emergency 는 all 에 포함되지 않아'), '개방 안내: all 로 다시 열면 긴급 갈래가 닫힘을 알림', res.stderr);
  clearMarker();
}

rmSync(base, { recursive: true, force: true });
console.log(fail ? `\n실패 ${fail}/${total}` : `\n전부 통과 ${total}/${total}`);
process.exit(fail ? 1 : 0);
