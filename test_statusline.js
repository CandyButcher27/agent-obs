// Run: node test_statusline.js
const fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const { execFileSync } = require('child_process');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'obs-status-')), cache = path.join(root, 'local', 'obs');
const env = { ...process.env, USERPROFILE: root, HOME: root, LOCALAPPDATA: path.join(root, 'local') };
const run = (args, input) => execFileSync(process.execPath, [path.join(__dirname, 'statusline.js'), ...args], { env, input, encoding: 'utf8' }).replace(/\x1b\[[\d;]*m/g, '').trim();
const save = (file, rows) => { file = path.join(root, file); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.appendFileSync(file, rows.map(r => JSON.stringify(r) + '\n').join('')); };
const midnight = new Date().setHours(0, 0, 0, 0), today = new Date(midnight + 1000).toISOString(), before = new Date(midnight - 1000).toISOString();
const reply = (id, timestamp) => ({ type: 'assistant', timestamp, message: { id, model: 'claude-opus-5-6', usage: { input_tokens: 1e6, output_tokens: 1e5 } } });
const count = (timestamp, i, c, o) => ({ type: 'event_msg', timestamp, payload: { type: 'token_count', info: { total_token_usage: { input_tokens: i, cached_input_tokens: c, output_tokens: o } } } });
try {
  fs.mkdirSync(cache, { recursive: true });
  const reset = new Date(Date.now() + 26.5 * 3600e3);
  fs.writeFileSync(path.join(cache, 'gemini-usage.txt'), `Weekly Limit Remaining\t19%\t${reset.toISOString()}\n`);
  fs.writeFileSync(path.join(cache, 'refresh.stamp'), '');
  save('.claude/projects/p/s.jsonl', [reply('old', before), reply('a', today), reply('a', today)]);
  save('.codex/sessions/r.jsonl', [{ type: 'turn_context', timestamp: before, payload: { model: 'gpt-6-sol' } }, count(before, 1e6, 0, 0), count(today, 3e6, 1e6, 1e5)]);
  save('.gemini/antigravity-cli/brain/g/.system_generated/logs/transcript.jsonl', [{ created_at: today, model: 'gemini-helium-low', input_tokens: 1e6, cache_read_tokens: 1e6, output_tokens: 1e5 }]);
  run(['--refresh']);
  const limits = JSON.stringify({ rate_limits: { five_hour: { used_percentage: 30, resets_at: Math.floor(Date.now() / 1000) + 7230 } } });
  assert.strictEqual(run([], limits), 'claude  5h 70% (2h 00m)  $6.00   |   codex  unknown  $3.20   |   gemini  week 19% (1d 2h)  $2.33');
  const full = (used_percentage, total_input_tokens) => run([], JSON.stringify({ context_window: { used_percentage, total_input_tokens } }));
  assert.match(full(21.4, 212400), /^claude  5h 70% \(2h 00m\)  context 21% used \(212k\)  \$6\.00   \|   codex  unknown  \$3/);
  assert.match(full(90, 1.04e6), /context 90% used \(1\.0M\)/);
  assert.doesNotMatch(full(null, 0), /context/);
  assert.match(run([], 'not json'), /^claude  5h 70%/);
  // The second run reads only what is new.
  save('.claude/projects/p/s.jsonl', [reply('b', today)]);
  run(['--refresh']);
  assert.match(run([], limits), /claude  5h 70% \(2h 00m\)  \$12\.00 /);
  const settings = path.join(root, '.claude', 'settings.json'), mine = { model: 'x', statusLine: { type: 'command', command: 'mine' } };
  fs.writeFileSync(settings, '\uFEFF' + JSON.stringify(mine));
  run(['--install']); run(['--install']);
  assert.match(JSON.parse(fs.readFileSync(settings, 'utf8')).statusLine.command, /^node ".*\/statusline\.js"$/);
  run(['--uninstall']); run(['--uninstall']);
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(settings, 'utf8')), mine);
  console.log('ok');
} finally { fs.rmSync(root, { recursive: true, force: true }); }
