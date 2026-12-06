/**
 * push-scope.mjs — 셸 명령 글자에서 「이 명령의 git push 가 무엇을 미는가」를 읽는다.
 *
 * 전문가 경유 가드(push-md)가 쓴다 (pre-tool-use.mjs). 레포 문서의 판정 확인 시점은 push 다 (ADR-0043 결정 2).
 * 낱말로만 나누면 리다이렉션(`2>&1` · `> f`) · 히어닥 · 파이프 · 명령 대체(`$(…)`) · `$'…'` 를
 * 원격 · refspec 으로 잘못 읽는다. 그래서 셸 인용 · 명령 대체 · 히어닥 · 리다이렉션을 따라 단순 명령 단위 낱말로 읽은 뒤
 * push 인자를 해석한다. 미는 커밋의 범위(원격 추적 브랜치 이후)는 git 을 읽는 호출자가 정한다.
 */

// git 과 서브커맨드 사이 전역 옵션 중 값을 다음 낱말로 받는 것
const GIT_GLOBAL_VALUE = new Set(['-C', '-c', '--git-dir', '--work-tree', '--namespace', '--exec-path', '--config-env', '--super-prefix']);
// git push 인자 중 값을 다음 낱말로 받는 것 (git-push(1)). `--opt=값` 은 한 낱말이다
const PUSH_VALUE_LONG = new Set(['repo', 'receive-pack', 'exec', 'push-option']);
const PUSH_VALUE_SHORT = new Set(['o']);
// 여러 ref 를 한꺼번에 미는 것. 미는 범위를 refspec 하나로 정하지 못한다
const PUSH_MANY_LONG = new Set(['all', 'branches', 'mirror', 'tags']);
// 다른 셸에 글자로 명령을 넘기는 것. `bash -c '…'` · `eval '…'` 안의 명령도 이 명령의 일이다
const SHELL_NAMES = new Set(['bash', 'sh', 'zsh', 'dash', 'ksh']);
// 명령 앞에 붙어 다음 낱말이 실제 명령인 것
const COMMAND_PREFIX = new Set(['sudo', 'env', 'command', 'exec', 'time', 'nohup']);

/**
 * 셸 명령을 단순 명령 목록으로 읽는다. 각 명령은 { start, words: [{ text, dynamic }] } 다.
 * dynamic 은 낱말에 명령 대체 · 변수가 있어 글자로 값을 알 수 없다는 뜻이다.
 * 리다이렉션 대상 · 히어닥 본문은 낱말에 넣지 않는다. 명령 대체 안의 명령은 바깥 명령보다 앞에 넣는다(먼저 실행된다).
 * 인용이 닫히지 않는 등 읽지 못하면 null.
 */
export function shellSimpleCommands(src) {
  const r = lex(src, 0, false);
  return r ? r.cmds : null;
}

function lex(src, start, inSubst) {
  const cmds = [];
  let words = [];
  let cmdStart = start;
  let word = null;
  let redirect = null; // 'target' | 'heredoc' | null
  const heredocs = [];
  // 명령 대체 안의 명령. 바깥 명령보다 먼저 실행되므로 바깥 명령을 넣기 전에 목록에 넣는다
  const inner = [];
  let depth = 0;
  let i = start;
  const n = src.length;
  const begin = () => {
    if (!word) {
      word = { text: '', dynamic: false, quoted: false, at: i };
    }
  };
  const endWord = () => {
    if (!word) return;
    if (redirect === 'heredoc') {
      heredocs.push({ delim: word.text, strip: word.strip });
      redirect = null;
    } else if (redirect === 'target') {
      redirect = null;
    } else {
      if (!words.length) cmdStart = word.at;
      words.push({ text: word.text, dynamic: word.dynamic });
    }
    word = null;
  };
  const endCommand = () => {
    endWord();
    cmds.push(...inner);
    inner.length = 0;
    if (words.length) cmds.push({ start: cmdStart, words });
    words = [];
  };
  while (i < n) {
    const c = src[i];
    if (c === ' ' || c === '\t') { endWord(); i++; continue; }
    if (c === '\n') {
      endCommand();
      i++;
      // 히어닥 본문: 구분자 줄까지 건너뛴다
      while (heredocs.length) {
        const h = heredocs.shift();
        for (;;) {
          if (i >= n) return null;
          let e = src.indexOf('\n', i);
          if (e < 0) e = n;
          let lineText = src.slice(i, e);
          if (h.strip) lineText = lineText.replace(/^\t+/, '');
          i = e + 1;
          if (lineText === h.delim) break;
        }
      }
      continue;
    }
    if (c === '#' && !word) {
      const e = src.indexOf('\n', i);
      i = e < 0 ? n : e;
      continue;
    }
    if (c === ';' || c === '|' || c === '&' || c === '(' || c === ')') {
      if (c === '&' && src[i + 1] === '>') { // &> 대상
        endWord();
        i += src[i + 2] === '>' ? 3 : 2;
        redirect = 'target';
        continue;
      }
      endCommand();
      if (c === '(') { depth++; i++; continue; }
      if (c === ')') {
        if (depth > 0) { depth--; i++; continue; }
        if (inSubst) return { cmds, end: i + 1 };
        i++;
        continue;
      }
      i += (c === '|' || c === '&') && src[i + 1] === c ? 2 : 1;
      if (c === ';' && src[i] === ';') i++;
      continue;
    }
    if (c === '<' || c === '>') {
      // `2>` 의 2 는 낱말이 아니라 파일 서술자다
      if (word && !word.quoted && !word.dynamic && /^\d+$/.test(word.text)) word = null;
      else endWord();
      let op = c;
      i++;
      while (i < n && /[<>&|-]/.test(src[i]) && op.length < 3) {
        if (src[i] === '-' && op !== '<<') break;
        op += src[i];
        i++;
      }
      if (/[>&]&$/.test(op) || op.endsWith('&')) {
        // >&1 · <&- 같은 서술자 복제: 대상 낱말이 서술자다
        if (/[\d-]/.test(src[i] || '')) { while (i < n && /[\d-]/.test(src[i])) i++; continue; }
      }
      if (op === '<<' || op === '<<-') {
        redirect = 'heredoc';
        begin();
        word.strip = op === '<<-';
        continue;
      }
      redirect = 'target';
      continue;
    }
    if (c === '\\') {
      if (src[i + 1] === '\n') { i += 2; continue; }
      begin();
      word.text += src[i + 1] ?? '';
      i += 2;
      continue;
    }
    if (c === "'") {
      begin();
      const e = src.indexOf("'", i + 1);
      if (e < 0) return null;
      word.text += src.slice(i + 1, e);
      word.quoted = true;
      i = e + 1;
      continue;
    }
    if (c === '$' && src[i + 1] === "'") {
      begin();
      let j = i + 2;
      let text = '';
      while (j < n && src[j] !== "'") {
        if (src[j] === '\\' && j + 1 < n) { text += src[j + 1] === 'n' ? '\n' : src[j + 1]; j += 2; continue; }
        text += src[j];
        j++;
      }
      if (j >= n) return null;
      word.text += text;
      word.quoted = true;
      i = j + 1;
      continue;
    }
    if (c === '$' && src[i + 1] === '(') {
      begin();
      word.dynamic = true;
      const sub = lex(src, i + 2, true);
      if (!sub) return null;
      inner.push(...sub.cmds);
      i = sub.end;
      continue;
    }
    if (c === '$' && /[{A-Za-z0-9_@*#?$!-]/.test(src[i + 1] || '')) {
      begin();
      word.dynamic = true;
      if (src[i + 1] === '{') {
        const e = src.indexOf('}', i + 2);
        if (e < 0) return null;
        i = e + 1;
      } else if (/[A-Za-z_]/.test(src[i + 1])) {
        i++;
        while (i < n && /[A-Za-z0-9_]/.test(src[i])) i++;
      } else {
        i += 2;
      }
      continue;
    }
    if (c === '`') {
      begin();
      word.dynamic = true;
      let j = i + 1;
      while (j < n && src[j] !== '`') j += src[j] === '\\' ? 2 : 1;
      if (j >= n) return null;
      i = j + 1;
      continue;
    }
    if (c === '"') {
      begin();
      word.quoted = true;
      let j = i + 1;
      for (;;) {
        if (j >= n) return null;
        const d = src[j];
        if (d === '"') { j++; break; }
        if (d === '\\' && j + 1 < n) { word.text += src[j + 1]; j += 2; continue; }
        if (d === '$' && src[j + 1] === '(') {
          word.dynamic = true;
          const sub = lex(src, j + 2, true);
          if (!sub) return null;
          inner.push(...sub.cmds);
          j = sub.end;
          continue;
        }
        if (d === '`') {
          word.dynamic = true;
          let k = j + 1;
          while (k < n && src[k] !== '`') k += src[k] === '\\' ? 2 : 1;
          if (k >= n) return null;
          j = k + 1;
          continue;
        }
        if (d === '$' && /[{A-Za-z0-9_@*#?$!-]/.test(src[j + 1] || '')) { word.dynamic = true; j++; continue; }
        word.text += d;
        j++;
      }
      i = j;
      continue;
    }
    begin();
    word.text += c;
    i++;
  }
  if (inSubst) return null;
  endCommand();
  return { cmds, end: n };
}

function stripPrefix(words) {
  let k = 0;
  for (;;) {
    while (k < words.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[k].text)) k++;
    if (k < words.length && COMMAND_PREFIX.has(words[k].text)) {
      k++;
      while (k < words.length && words[k].text.startsWith('-')) k++;
      continue;
    }
    break;
  }
  return words.slice(k);
}

/**
 * push 인자(push 뒤 낱말)를 읽는다.
 * { remote, refspecs: [{ src, dst }], many, noop, uncertain }
 *   remote     첫 위치 인자(원격 이름 · 주소). 없으면 null
 *   refspecs   그 뒤 위치 인자. `+` 는 걷는다. src 가 빈 것(`:dst`)은 지우기라 넣지 않는다
 *   many       --all · --branches · --mirror · --tags 처럼 여러 ref 를 민다
 *   noop       미는 커밋이 없다(--dry-run · --help · --delete)
 *   uncertain  값을 글자로 모르는 원격 · refspec 이 있다
 */
export function pushArgs(args) {
  let remote = null;
  const refspecs = [];
  let many = false;
  let noop = false;
  let uncertain = false;
  let rest = false;
  let deletes = 0;
  for (let i = 0; i < args.length; i++) {
    const w = args[i];
    const t = w.text;
    if (!rest && t === '--') { rest = true; continue; }
    if (!rest && t.startsWith('--')) {
      const eq = t.indexOf('=');
      const name = t.slice(2, eq < 0 ? undefined : eq);
      if (name === 'dry-run' || name === 'help' || name === 'delete') noop = true;
      else if (PUSH_MANY_LONG.has(name)) many = true;
      else if (name === 'repo') {
        const v = eq < 0 ? args[++i] : { text: t.slice(eq + 1), dynamic: w.dynamic };
        if (!v || v.dynamic) uncertain = true; else remote = v.text;
      } else if (PUSH_VALUE_LONG.has(name) && eq < 0) i++;
      continue;
    }
    if (!rest && t.startsWith('-') && t.length > 1) {
      for (let k = 1; k < t.length; k++) {
        const ch = t[k];
        if (ch === 'n' || ch === 'h' || ch === 'd') noop = true;
        else if (PUSH_VALUE_SHORT.has(ch)) { if (k === t.length - 1) i++; break; }
      }
      continue;
    }
    // 값을 모르는 낱말도 자리는 차지한다. 원격 자리면 그 뒤 낱말을 원격으로 읽지 않는다
    if (w.dynamic) { uncertain = true; if (remote === null) remote = ''; continue; }
    if (remote === null) { remote = t; continue; }
    const spec = t.replace(/^\+/, '');
    const colon = spec.indexOf(':');
    const src = colon < 0 ? spec : spec.slice(0, colon);
    const dst = colon < 0 ? spec : spec.slice(colon + 1);
    if (!src) { deletes++; continue; }
    refspecs.push({ src, dst: dst || src });
  }
  // refspec 이 모두 지우기면 미는 커밋이 없다. refspec 이 없는 push(현재 브랜치)와 가른다
  if (deletes && !refspecs.length) noop = true;
  return { remote, refspecs, many, noop, uncertain };
}

// `bash -c '<글>'` · `eval <글>` 이 실행하는 글. 없거나 글자로 모르면 null
function shellScript(w) {
  const name = w[0] && w[0].text.replace(/^.*\//, '');
  if (name === 'eval') return w.length > 1 && w.slice(1).every(x => !x.dynamic) ? w.slice(1).map(x => x.text).join(' ') : null;
  if (!SHELL_NAMES.has(name)) return null;
  for (let k = 1; k < w.length; k++) {
    const t = w[k].text;
    if (!t.startsWith('-') || t.startsWith('--')) return null;
    if (t.slice(1).includes('c')) return w[k + 1] && !w[k + 1].dynamic ? w[k + 1].text : null;
  }
  return null;
}

// 셸 안쪽(bash -c · eval) 명령을 펼친다. 안쪽 명령의 위치는 감싼 명령의 위치다
function flatten(cmds, depth = 0) {
  const out = [];
  for (const cmd of cmds) {
    const script = depth < 3 ? shellScript(stripPrefix(cmd.words)) : null;
    const inner = script === null ? null : shellSimpleCommands(script);
    if (inner) out.push(...flatten(inner, depth + 1).map(c => ({ ...c, start: cmd.start })));
    else out.push(cmd);
  }
  return out;
}

/**
 * 명령에 든 push 들. [{ start, dirs, remote, refspecs, many, noop, uncertain }] (명령 순서).
 * dirs 는 git 전역 옵션 `-C` 의 값들(앞에서부터 차례로 푼다). 값을 글자로 모르면 uncertain 이다.
 * 셸로 읽지 못하면 null 이다. 호출자가 범위를 모르는 push 로 다룬다.
 */
export function analyzePushes(command) {
  const cmds = shellSimpleCommands(command);
  if (!cmds) return null;
  const pushes = [];
  for (const cmd of flatten(cmds)) {
    const w = stripPrefix(cmd.words);
    if (!w.length || w[0].text.replace(/^.*\//, '') !== 'git') continue;
    const dirs = [];
    let dynamicDir = false;
    let k = 1;
    while (k < w.length && w[k].text.startsWith('-')) {
      const t = w[k].text;
      if (t === '-C' && w[k + 1]) { if (w[k + 1].dynamic) dynamicDir = true; else dirs.push(w[k + 1].text); }
      k += GIT_GLOBAL_VALUE.has(t) ? 2 : 1;
    }
    if (!w[k] || w[k].text !== 'push') continue;
    const parsed = pushArgs(w.slice(k + 1));
    pushes.push({ start: cmd.start, dirs, ...parsed, uncertain: parsed.uncertain || dynamicDir });
  }
  return pushes;
}
