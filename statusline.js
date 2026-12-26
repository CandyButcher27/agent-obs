// Claude Code status line: what is left of the Claude, Codex and Gemini limits, how full Claude's context is, and today's use at API prices.
// Reading the logs takes seconds the first time, so a background run (--refresh) does it and this only prints the result.
const fs = require('fs'), os = require('os'), path = require('path');
const { spawn, execFile } = require('child_process');
const saveLimits = require('./save-limits.js');

const home = os.homedir();
const cache = path.join(process.env.LOCALAPPDATA || path.join(home, '.cache'), 'obs');
const costFile = path.join(cache, 'today.json'), stamp = path.join(cache, 'refresh.stamp'), geminiFile = path.join(cache, 'gemini-usage.txt');
const readJson = file => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return {}; } };
const age = file => { try { return (Date.now() - fs.statSync(file).mtimeMs) / 1000; } catch { return Infinity; } };
const replace = (file, text) => { fs.writeFileSync(`${file}.${process.pid}`, text); fs.renameSync(`${file}.${process.pid}`, file); };

// ---------- today's cost, in the background ----------
const prices = readJson(path.join(__dirname, 'prices.json'));
const priceOf = model => prices[String(model).replace(/-\d{8}$/, '').replace(/^(gemini-.+)-(low|medium|high|xhigh)$/, '$1')];

function claudeCost(model, u) {
  const p = priceOf(model);
  if (!p) return 0;
  const n = k => u[k] || 0, hour = u.cache_creation?.ephemeral_1h_input_tokens || 0, write = n('cache_creation_input_tokens') - hour;
  const all = n('input_tokens') + n('cache_read_input_tokens') + write + hour;
  const k = u.speed === 'fast' ? 2 : model.startsWith('claude-haiku-5-5') && all > 100000 ? 5 : 1;
  return k * (n('input_tokens') * p[0] + n('output_tokens') * p[1] + n('cache_read_input_tokens') * p[2] + write * p[0] * 1.25 + hour * p[0] * 2) / 1e6;
}

const readers = {
  claude(line, s, since) {
    if (!line.includes('"type":"assistant"')) return;
    const row = JSON.parse(line), m = row.message;
    if (row.type !== 'assistant' || !m?.usage || m.id === s.last || Date.parse(row.timestamp) < since) return;
    s.last = m.id; s.cost += claudeCost(m.model, m.usage);
  },
  // Codex logs a running total, with cached tokens inside the input.
  codex(line, s, since) {
    if (line.includes('"type":"turn_context"')) { s.model = JSON.parse(line).payload.model; return; }
    if (!line.includes('"type":"token_count"')) return;
    const row = JSON.parse(line), t = row.payload?.info?.total_token_usage;
    if (!t) return;
    const total = [t.input_tokens, t.cached_input_tokens, t.output_tokens];
    if (Date.parse(row.timestamp) < since) { s.base = total; return; }
    const p = priceOf(s.model), [i, c, o] = total.map((v, k) => v - (s.base?.[k] || 0));
    if (p) s.cost = ((i - c) * p[0] + c * p[2] + o * p[1]) / 1e6;
  },
  gemini(line, s, since) {
    if (!line.includes('"output_tokens"')) return;
    const r = JSON.parse(line), p = priceOf(r.model);
    if (p && Date.parse(r.created_at) >= since) s.cost += (r.input_tokens * p[0] + (r.cache_read_tokens || 0) * p[2] + r.output_tokens * p[1]) / 1e6;
  },
};

function logs(dir, name) {
  try { return fs.readdirSync(dir, { recursive: true }).filter(f => name.test(f)).map(f => path.join(dir, f)); } catch { return []; }
}

function readNew(file, s, reader, since) {
  const fd = fs.openSync(file, 'r');
  try {
    const block = Buffer.alloc(8 << 20);
    let rest = Buffer.alloc(0), n;
    while ((n = fs.readSync(fd, block, 0, block.length, s.pos + rest.length)) > 0) {
      const data = Buffer.concat([rest, block.subarray(0, n)]), end = data.lastIndexOf(10) + 1;
      for (const line of data.toString('utf8', 0, end).split('\n')) { try { reader(line, s, since); } catch {} }
      s.pos += end; rest = Buffer.from(data.subarray(end));
    }
  } finally { fs.closeSync(fd); }
}

function codexLimits(files) {
  for (const file of files.sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs).slice(0, 5)) {
    const fd = fs.openSync(file, 'r');
    try {
      const size = fs.fstatSync(fd).size, buf = Buffer.alloc(Math.min(size, 1 << 20));
      fs.readSync(fd, buf, 0, buf.length, size - buf.length);
      for (const line of buf.toString('utf8').split('\n').reverse()) {
        if (!line.includes('"rate_limits":{')) continue;
        try { const l = JSON.parse(line).payload.rate_limits; if (l.primary) return [l.primary, l.secondary].filter(Boolean); } catch {}
      }
    } finally { fs.closeSync(fd); }
  }
}

function refresh() {
  const since = new Date().setHours(0, 0, 0, 0);
  let state = readJson(costFile);
  if (state.since !== since) state = { since, files: {}, codexLimits: state.codexLimits };
  const found = {
    claude: logs(path.join(home, '.claude', 'projects'), /\.jsonl$/),
    codex: logs(path.join(home, '.codex', 'sessions'), /\.jsonl$/),
    gemini: logs(path.join(home, '.gemini', 'antigravity-cli', 'brain'), /[\\/]transcript\.jsonl$/),
  };
  state.cost = {};
  for (const agent in found) {
    state.cost[agent] = 0;
    for (const file of found[agent]) {
      try {
        if (fs.statSync(file).mtimeMs < since) continue;
        const s = state.files[file] ||= { pos: 0, cost: 0 };
        readNew(file, s, readers[agent], since);
        state.cost[agent] += s.cost;
      } catch {}
    }
  }
  state.codexLimits = codexLimits(found.codex) || state.codexLimits;
  replace(costFile, JSON.stringify(state));
  if (age(geminiFile) > 600) execFile('agy', ['usage'], { windowsHide: true, timeout: 60000 }, (e, out) => { if (/\d+%/.test(out || '')) replace(geminiFile, out); });
}

// ---------- the line ----------
const color = (n, text) => `\x1b[38;5;${n}m${text}\x1b[0m`;
const dim = text => color(247, text);

function until(seconds) {
  const m = Math.floor((seconds * 1000 - Date.now()) / 60000), h = Math.floor(m / 60);
  return h >= 24 ? `${Math.floor(h / 24)}d ${h % 24}h` : h ? `${h}h ${String(m % 60).padStart(2, '0')}m` : `${m}m`;
}

function limit(name, used, resets) {
  const over = resets * 1000 <= Date.now(), left = over ? 100 : Math.max(0, Math.round(100 - used));
  return `${dim(name)} ${color(left > 50 ? 114 : left >= 20 ? 221 : 203, left + '%')}${over ? '' : dim(` (${until(resets)})`)}`;
}

// Says "used", because the limits next to it show what is left. Claude Code sends no percentage before the first answer.
function context(c) {
  if (c?.used_percentage == null) return [];
  const used = Math.round(c.used_percentage), n = c.total_input_tokens;
  const size = n == null ? '' : dim(` (${n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : Math.round(n / 1e3) + 'k'})`);
  return [`${dim('context')} ${color(used > 80 ? 203 : used > 50 ? 221 : 114, used + '%')}${dim(' used')}${size}`];
}

function line(data) {
  const today = readJson(costFile), saved = readJson(path.join(home, '.claude', 'usage-limits.json')), parts = { claude: [], codex: [], gemini: [] };
  for (const [key, name] of [['five_hour', '5h'], ['seven_day', 'week']]) if (saved[key]) parts.claude.push(limit(name, saved[key].used_percentage, saved[key].resets_at));
  for (const w of today.codexLimits || []) parts.codex.push(limit(w.window_minutes >= 10080 ? 'week' : `${Math.round(w.window_minutes / 60)}h`, w.used_percent, w.resets_at));
  let text = '';
  try { text = fs.readFileSync(geminiFile, 'utf8'); } catch {}
  for (const m of text.matchAll(/(\w+) Limit Remaining\t(\d+)%\t(\S+)/g)) parts.gemini.push(limit(m[1] === 'Weekly' ? 'week' : m[1].toLowerCase(), 100 - m[2], Date.parse(m[3]) / 1000));
  const extra = { claude: context(data.context_window) };
  const fresh = today.since === new Date().setHours(0, 0, 0, 0);
  return Object.entries({ claude: 216, codex: 114, gemini: 141 }).map(([agent, c]) =>
    [color(c, agent), ...(parts[agent].length ? parts[agent] : [dim('unknown')]), ...(extra[agent] || []), color(255, `$${(fresh && today.cost?.[agent] || 0).toFixed(2)}`)].join('  ')
  ).join(dim('   |   '));
}

// ---------- setup ----------
function setup(on) {
  // Not __filename: Scoop runs this through a link that stays the same after updates, and __filename resolves it.
  const self = process.argv[1].replace(/\\/g, '/');
  const file = path.join(home, '.claude', 'settings.json'), backup = `${file}.before-obs`;
  const read = f => fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '')) : {};
  const settings = read(file), ours = !!settings.statusLine?.command?.replace(/\\/g, '/').includes(self);
  if (on === ours) return;
  if (on) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    if (fs.existsSync(file)) fs.copyFileSync(file, backup);
    settings.statusLine = { type: 'command', command: `node "${self}"`, refreshInterval: 30 };
  } else {
    settings.statusLine = read(backup).statusLine;
  }
  replace(file, JSON.stringify(settings, null, 2) + '\n');
  console.log(on ? `Status line set. Your old settings are in ${backup}` : 'Your old status line is back.');
}

if (process.argv[2] === '--refresh') refresh();
else if (process.argv[2] === '--install') setup(true);
else if (process.argv[2] === '--uninstall') setup(false);
else {
  let raw = '';
  process.stdin.on('data', chunk => raw += chunk);
  process.stdin.on('end', () => {
    let data = {};
    try { data = JSON.parse(raw) || {}; saveLimits(data.rate_limits); } catch {}
    console.log(line(data));
    if (age(stamp) > 60) {
      fs.mkdirSync(cache, { recursive: true });
      fs.writeFileSync(stamp, '');
      spawn(process.execPath, [__filename, '--refresh'], { detached: true, stdio: 'ignore', windowsHide: true }).unref();
    }
  });
  setTimeout(() => process.exit(0), 2000).unref();   // the input may never close
}
