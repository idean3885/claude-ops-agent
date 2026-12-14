#!/usr/bin/env python3
"""changelog.py requeue 자체 점검 (#1492).

올리지 않은 로컬 커밋을 머지 결과 위로 다시 쌓으면 Unreleased 항목이 방금 끊긴 릴리즈 절
아래로 들어간다. 되돌리기가 무너지면 그 항목은 다음 릴리즈 노트에서 조용히 빠진다.
"""
import os
import pathlib
import subprocess
import sys
import tempfile

SCRIPT = pathlib.Path(__file__).resolve().parent / 'changelog.py'
HEAD = '# C\n<!-- bump-version.sh 삽입 지점 -->\n\n'
E = '* 로컬 변경 (#9)'
CASES = [
    ('릴리즈 절 아래로 간 항목을 Unreleased 로 되돌린다',
     HEAD + '## [Unreleased]\n\n## [1.2.4] - 2026-01-02\n\n### Changed\n* 머지된 변경 (#1)\n\n### Fixed\n' + E + '\n\n## [1.2.3] - 2026-01-01\n',
     E, '1',
     HEAD + '## [Unreleased]\n\n### Fixed\n' + E + '\n\n## [1.2.4] - 2026-01-02\n\n### Changed\n* 머지된 변경 (#1)\n\n## [1.2.3] - 2026-01-01\n'),
    ('이미 Unreleased 에 있으면 그대로 둔다',
     HEAD + '## [Unreleased]\n\n### Fixed\n' + E + '\n\n## [1.2.4] - 2026-01-02\n',
     E, '0', None),
    ('머지된 항목은 옮기지 않는다',
     HEAD + '## [Unreleased]\n\n## [1.2.4] - 2026-01-02\n\n### Changed\n* 머지된 변경 (#1)\n',
     E, '0', None),
]

fail = 0
with tempfile.TemporaryDirectory() as d:
    for name, before, entries, want_out, want_text in CASES:
        f = pathlib.Path(d, 'CHANGELOG.md')
        f.write_text(before, encoding='utf-8')
        env = dict(os.environ, ROOT_DIR=d, ENTRIES=entries)
        out = subprocess.run([sys.executable, str(SCRIPT), 'requeue'], env=env,
                             capture_output=True, text=True).stdout.strip()
        text = f.read_text(encoding='utf-8')
        ok = out == want_out and text == (want_text if want_text is not None else before)
        fail += not ok
        print('%s %s' % ('✔' if ok else '✘', name))
        if not ok:
            print('  출력 %r (기대 %r)\n%s' % (out, want_out, text))

sys.exit(1 if fail else 0)
