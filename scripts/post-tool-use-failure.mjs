#!/usr/bin/env node
// PostToolUseFailure 훅 (#1447). 실패로 끝난 호출이 PreToolUse 에서 소비한 전문가 판정 흔적을 소비 전 위치로 돌린다.
// 쓰기가 나가지 않았으면 판정도 쓰이지 않았다. 같은 본문으로 다시 쓰면 그 판정으로 경유한다.
// 기록은 pre-tool-use.mjs 의 rememberConsumption 이 호출 ID 로 남긴다. 흔적 캐시의 lastWrite 가 이 호출이 옮긴 위치일 때만
// 돌린다. 그사이 다른 쓰기가 소비를 옮겼으면 그 소비를 덮지 않는다. 어떤 경우에도 0 으로 끝나 도구 흐름을 막지 않는다.
import { readFileSync, writeFileSync, unlinkSync } from 'fs';
import { join } from 'path';
import { homedir } from 'os';

try {
  const input = JSON.parse(readFileSync(0, 'utf8') || '{}');
  const id = input.tool_use_id;
  if (id && /^[\w-]+$/.test(id)) {
    const base = process.env.OPS_AGENT_EXPERT_ROUTE_DIR || join(homedir(), '.claude', 'ops-agent');
    const file = join(base, '.cache', 'expert-route', 'pending', `${id}.json`);
    let entries = null;
    try { entries = JSON.parse(readFileSync(file, 'utf8')); } catch { /* 이 호출은 소비하지 않았다 */ }
    if (Array.isArray(entries)) {
      for (const [cacheFile, before, after] of entries) {
        try {
          const st = JSON.parse(readFileSync(cacheFile, 'utf8'));
          if (st.lastWrite === after) {
            st.lastWrite = before;
            writeFileSync(cacheFile, JSON.stringify(st));
          }
        } catch { /* 캐시가 없으면 돌릴 소비도 없다 */ }
      }
      try { unlinkSync(file); } catch { /* 이미 지워졌다 */ }
    }
  }
} catch { /* 입력을 읽지 못해도 도구 흐름을 막지 않는다 */ }
process.exit(0);
