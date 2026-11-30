#!/usr/bin/env python3
"""selftest-cluster-scope-check.py — 전역 영향 필드 검출(cluster-scope-check.py) 자체 점검 (#1316).

`scripts/cluster-scope-check.py` 를 고쳤으면 이것을 돌린다. 검출이 무너지면 「네임스페이스 밖 자원 없음」이
신호 없이 나가고, 운영 클러스터 설치에서야 충돌이 드러난다.

검출기를 CLI 로 실제 실행해 종료 코드와 출력을 본다.

사용: python3 scripts/selftest-cluster-scope-check.py
종료 코드: 실패 1, 전부 통과 0
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHECKER = os.path.join(HERE, 'cluster-scope-check.py')

SERVICE = """---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: rehearsal
spec:
  type: {type}
  ports:
    - port: 80
      targetPort: 8080
{extra}"""

DEPLOY = """---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  template:
    spec:
{pod}      containers:
        - name: web
          image: web:1
          ports:
            - containerPort: 8080
{port}"""

RBAC_NS = """---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: web
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: view
subjects:
  - kind: ServiceAccount
    name: web
"""

failed = 0


def case(name, text, want_exit, want_has=None, args=()):
    global failed
    r = subprocess.run([sys.executable, CHECKER, *args], input=text, capture_output=True, text=True)
    ok = r.returncode == want_exit and (want_has is None or want_has in r.stdout)
    print(('ok   ' if ok else 'FAIL ') + name + ('' if ok else f' · exit {r.returncode} (기대 {want_exit}) · {r.stdout.strip()}{r.stderr.strip()}'))
    if not ok:
        failed += 1


case('고정 nodePort 가 있는 매니페스트는 검출한다',
     SERVICE.format(type='NodePort', extra='      nodePort: 30080\n'), 1, '고정 nodePort 30080')
case('nodePort 없는 NodePort 서비스는 통과한다 (자동 할당)',
     SERVICE.format(type='NodePort', extra=''), 0)
case('ClusterIP 서비스 · 일반 Deployment 는 통과한다',
     SERVICE.format(type='ClusterIP', extra='') + DEPLOY.format(pod='', port=''), 0)
case('따옴표 친 nodePort 도 검출한다',
     SERVICE.format(type='NodePort', extra='      nodePort: "30081"\n'), 1, '고정 nodePort 30081')
case('hostPort 를 검출한다',
     DEPLOY.format(pod='', port='              hostPort: 8080\n'), 1, 'hostPort 8080')
case('hostNetwork: true 를 검출한다',
     DEPLOY.format(pod='      hostNetwork: true\n', port=''), 1, 'hostNetwork')
case('hostNetwork: false 는 통과한다',
     DEPLOY.format(pod='      hostNetwork: false\n', port=''), 0)
case('ClusterRole 을 검출한다',
     '---\napiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRole\nmetadata:\n  name: x\n', 1, 'ClusterRole')
case('CRD 를 검출한다',
     '---\napiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata:\n  name: x\n', 1, 'CustomResourceDefinition')
case('RoleBinding 안 roleRef 의 ClusterRole 참조는 자원 생성이 아니라 통과한다', RBAC_NS, 0)
case('주석 줄은 보지 않는다',
     SERVICE.format(type='NodePort', extra='      # nodePort: 30080\n'), 0)
case('--extra-kinds 로 넘긴 클러스터 범위 kind 를 검출한다',
     '---\napiVersion: x/v1\nkind: ClusterIssuer\nmetadata:\n  name: x\n', 1, 'ClusterIssuer', ('--extra-kinds', 'ClusterIssuer'))

if failed:
    print(f'\n{failed}건 실패')
    sys.exit(1)
print('\n전부 통과')
