#!/bin/bash
# 자격 점검 (#1448, ADR-0052 결정 4). 호스트마다 gh 자격의 종류와 만료 여부를 토큰 값을 화면에 내지 않고 본다.
# 값은 접두만 읽어 종류를 가르고 버린다. 금지 자격이 하나라도 있으면 종료 코드 1.
#
# 판정
#   클래식 PAT · fine-grained PAT          금지 (gh 정식 로그인이 대체 경로)
#   만료형(상태에 만료 표시)               통과
#   만료 없는 OAuth 토큰, github.com       금지 (gh auth login --expiring 이 대체 경로)
#   만료 없는 OAuth 토큰, 엔터프라이즈 서버 3.23 미만   조건부 허용 (발급 기록 필요)
#   만료 없는 OAuth 토큰, 엔터프라이즈 서버 3.23 이상   금지
#
# 만료형 여부는 gh auth status 출력의 만료 표시로 본다. 만료형은 gh 2.103.0 부터 미리보기다.

set -uo pipefail

if ! command -v gh >/dev/null 2>&1; then echo "gh 없음"; exit 0; fi

hosts=$(gh auth status 2>&1 | sed -n 's/.*Logged in to \([^ ]*\) .*/\1/p' | sort -u)
if [ -z "$hosts" ]; then echo "gh 로그인 없음"; exit 0; fi

banned=0
for h in $hosts; do
  prefix=$(gh auth token -h "$h" 2>/dev/null | cut -c1-11)
  status=$(gh auth status -h "$h" 2>&1)
  if printf '%s' "$status" | grep -qi 'expir'; then expiring=1; else expiring=0; fi
  case "$prefix" in
    github_pat_*) verdict="금지 · fine-grained PAT";;
    ghp_*)        verdict="금지 · 클래식 PAT";;
    *)
      if [ "$expiring" = 1 ]; then
        verdict="통과 · 만료형"
      elif [ "$h" = "github.com" ]; then
        verdict="금지 · 만료 없는 토큰 (대체: gh auth login --expiring)"
      else
        ver=$(GH_HOST="$h" gh api meta -q '.installed_version' 2>/dev/null)
        major=${ver%%.*}; rest=${ver#*.}; minor=${rest%%.*}
        if [ -n "$ver" ] && { [ "$major" -lt 3 ] || { [ "$major" -eq 3 ] && [ "$minor" -lt 23 ]; }; }; then
          verdict="조건부 허용 · 엔터프라이즈 서버 $ver (만료 경로 없음, 발급 기록 필요)"
        elif [ -n "$ver" ]; then
          verdict="금지 · 만료 없는 토큰, 엔터프라이즈 서버 $ver (대체: gh auth login --expiring)"
        else
          verdict="확인 불가 · 서버 버전을 읽지 못함"
        fi
      fi;;
  esac
  case "$verdict" in 금지*) banned=1;; esac
  printf '%-24s %s\n' "$h" "$verdict"
done
exit $banned
