#!/usr/bin/env python3
"""cluster-scope-check.py — 렌더링된 매니페스트에서 클러스터 전역에 영향을 주는 필드를 검출한다 (#1316).

네임스페이스 하나에 설치하는 리허설도 아래 항목은 네임스페이스 밖과 부딪힌다. kind 목록만 보면
Service 의 고정 nodePort 처럼 네임스페이스 자원 안에 든 전역 필드를 놓친다.

  - 고정 nodePort (값을 적은 nodePort. 노드 포트 범위는 클러스터 전체가 나눠 쓴다)
  - hostPort · hostNetwork: true (노드의 포트 · 네트워크를 차지한다)
  - 클러스터 범위 kind (ClusterRole · ClusterRoleBinding · CustomResourceDefinition 등 아래 목록)

검출은 YAML 렌더 결과(예: helm template 출력) 글자만 본다. kind 는 문서 최상위(들여쓰기 없는) 줄만 본다. 클러스터 상태와의 충돌(이미 쓰는 nodePort)은 보지 않는다.
클러스터에만 있는 사용자 정의 클러스터 범위 kind 는 --extra-kinds 로 넘긴다.

사용:
  python3 scripts/cluster-scope-check.py rendered.yaml        # 파일
  helm template ... | python3 scripts/cluster-scope-check.py  # 표준 입력
  python3 scripts/cluster-scope-check.py --extra-kinds ClusterIssuer,ClusterPolicy rendered.yaml
종료 코드: 0 검출 없음, 1 검출 있음(줄마다 한 건), 2 입력 오류
"""
import re
import sys

CLUSTER_KINDS = {
    'Namespace', 'Node', 'PersistentVolume', 'StorageClass', 'ClusterRole', 'ClusterRoleBinding',
    'CustomResourceDefinition', 'PriorityClass', 'MutatingWebhookConfiguration',
    'ValidatingWebhookConfiguration', 'ValidatingAdmissionPolicy', 'ValidatingAdmissionPolicyBinding',
    'APIService', 'IngressClass', 'RuntimeClass', 'CSIDriver', 'CSINode', 'VolumeAttachment',
    'CertificateSigningRequest', 'FlowSchema', 'PriorityLevelConfiguration',
}

def field(name):
    return re.compile(r'^\s*(?:-\s+)?' + name + r'\s*:\s*["\']?([^\s"\'#]+)')

NODE_PORT = field('nodePort')
HOST_PORT = field('hostPort')
HOST_NETWORK = field('hostNetwork')
TOP_KIND = re.compile(r'^kind\s*:\s*["\']?([A-Za-z]+)')
DOC_SEP = re.compile(r'^---\s*$')


def check(text, extra_kinds=()):
    kinds = CLUSTER_KINDS | set(extra_kinds)
    hits = []
    for no, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith('#') or DOC_SEP.match(line):
            continue
        m = TOP_KIND.match(line)
        if m and m.group(1) in kinds:
            hits.append((no, f'클러스터 범위 kind {m.group(1)}'))
            continue
        m = NODE_PORT.match(line)
        if m and m.group(1).isdigit():
            hits.append((no, f'고정 nodePort {m.group(1)}'))
            continue
        m = HOST_PORT.match(line)
        if m and m.group(1).isdigit():
            hits.append((no, f'hostPort {m.group(1)}'))
            continue
        m = HOST_NETWORK.match(line)
        if m and m.group(1).lower() == 'true':
            hits.append((no, 'hostNetwork: true'))
    return hits


def main(argv):
    extra = []
    paths = []
    i = 0
    while i < len(argv):
        if argv[i] == '--extra-kinds':
            if i + 1 >= len(argv):
                print('--extra-kinds 에 kind 목록(쉼표 구분)이 필요하다', file=sys.stderr)
                return 2
            extra = [k.strip() for k in argv[i + 1].split(',') if k.strip()]
            i += 2
            continue
        paths.append(argv[i])
        i += 1
    if len(paths) > 1:
        print('입력은 파일 하나 또는 표준 입력', file=sys.stderr)
        return 2
    try:
        text = open(paths[0], encoding='utf-8').read() if paths else sys.stdin.read()
    except OSError as e:
        print(f'입력을 읽지 못했다: {e}', file=sys.stderr)
        return 2
    hits = check(text, extra)
    for no, what in hits:
        print(f'{no}행: {what}')
    return 1 if hits else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
