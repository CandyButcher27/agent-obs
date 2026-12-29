// Run: node test_board.js
const fs = require('fs'), os = require('os'), path = require('path'), http = require('http'), assert = require('assert');
const { Board, serve, endQuestion, projectOf } = require('./board.js');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'obs-board-')), home = path.join(root, 'home'), project = path.join(home, 'shop');
const stamp = ms => new Date(Date.now() - ms).toISOString(), MIN = 60e3;
const save = (file, text, age = 0) => { file = path.join(home, file); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.appendFileSync(file, text); const t = new Date(Date.now() - age); fs.utimesSync(file, t, t); };
const rows = list => list.map(r => JSON.stringify(r) + '\n').join('');
const usage = (id, output_tokens) => ({ id, model: 'claude-opus-5-6', usage: { input_tokens: 0, output_tokens } });
const base = { cwd: project, gitBranch: 'main', entrypoint: 'cli' };
const user = (content, extra = {}) => ({ parentUuid: null, type: 'user', message: { role: 'user', content }, timestamp: stamp(9 * MIN), ...base, ...extra });
const reply = (content, stop_reason = 'end_turn', extra = {}) => ({ parentUuid: 'a', type: 'assistant', message: { role: 'assistant', stop_reason, content: typeof content === 'string' ? [{ type: 'text', text: content }] : content }, timestamp: stamp(8 * MIN), ...base, ...extra });
const use = (name, input, id = 't1') => [{ type: 'tool_use', id, name, input }];
const session = (id, list, age = 8 * MIN) => save(`.claude/projects/p/${id}.jsonl`, rows(list), age);
const PR = 'https://github.com/a/shop/pull/7', link = { type: 'pr-link', prNumber: 7, prUrl: PR };

const request = (port, options, body) => new Promise((resolve, reject) => {
  const r = http.request({ host: '127.0.0.1', port, ...options }, res => { let text = ''; res.on('data', d => { text += d; }).on('end', () => resolve({ code: res.statusCode, text })); });
  r.on('error', reject); r.end(body);
});

(async () => {
  session('done', [user('Fix the till'), reply('The till works.'), { type: 'ai-title', aiTitle: 'Fix till' }]);
  session('asks', [user('Pick a color'), reply('Two fit.\n\nShould the button be **red**?')]);
  session('old-question', [user('Pick a color'), reply('Should it be red? I checked.\n\nIt is red now.')]);
  session('tool-ask', [user('Pick'), reply(use('AskUserQuestion', {}), 'tool_use')], 0);
  session('answered', [user('Pick'), reply(use('AskUserQuestion', {}), 'tool_use'), user([{ type: 'tool_result', tool_use_id: 't1', content: 'red' }]), reply('Red it is.')]);
  session('broke', [user('Build it'), reply(use('Bash', { command: 'make' }), 'tool_use')]);
  session('fresh', [user('Build it'), reply(use('Bash', { command: 'make' }), 'tool_use')], 0);
  session('busy', [user('Build it'), reply('First part done.')]);
  session('error', [user('Build it'), reply('Usage limit reached', 'stop_sequence', { isApiErrorMessage: true })]);
  session('stopped', [user('Build it'), user([{ type: 'text', text: '[Request interrupted by user]' }])]);
  session('review', [user('Build it'), link, reply('Pull request is open.')]);
  session('bot', [user('hello', { entrypoint: 'sdk-cli' }), reply('hi', 'end_turn', { entrypoint: 'sdk-cli' })]);
  session('steps', [user('<relay>note</relay><message trigger="true" id="1">make a board</message>', { isMeta: true, promptSource: 'system' }),
    reply(use('mcp__x__update_progress_checklist', { text: 'Board\n\n✓ read\n✱ build\n○ test' }), 'tool_use'),
    reply(use('mcp__x__post_message', { text: 'Half is ready.' }), 'tool_use'), reply('Is this only for the log?')]);
  const paid = (id, tokens, ago, stop) => { const r = reply('ok', stop, { timestamp: stamp(ago) }); Object.assign(r.message, usage(id, tokens)); return r; };
  // 2 minutes of work, 5 of waiting for the prompt, 1 of work, a pause of 20, no more work.
  session('paid', [user('Go', { timestamp: stamp(60 * MIN) }), paid('m1', 1e5, 58 * MIN), paid('m1', 1e5, 58 * MIN), user('More', { timestamp: stamp(53 * MIN) }), paid('m2', 1e5, 52 * MIN, 'tool_use'), paid('m3', 0, 32 * MIN)]);
  save('.claude/projects/p/paid/subagents/agent-1.meta.json', JSON.stringify({ description: 'Helper', finished: true }));
  save('.claude/projects/p/paid/subagents/agent-1.jsonl', rows([paid('s1', 5e4, 55 * MIN)]));
  session('crew', [user('Build the shop'), reply('Two tasks are ready.')]);
  save('.candy-skills/tasks/crew.jsonl', rows([['T1', 'build'], ['T1', 'checks', 'fail'], ['T1', 'build'], ['T1', 'checks', 'pass'], ['T1', 'review', 'pass'], ['T2', 'build'], ['T1', 'done'], ['T2', 'checks', 'fail']].map(([task, stage, result = '']) => ({ at: 1, task, stage, result }))));
  save('shop/docs/tasks.md', '# Tasks\n\n## T1 Shared base\nNeeds: nothing\nStatus: done\n\n## T2 Checkout\nNeeds: T1\n');
  session('ancient', [user('Old work'), reply('Done.')], 20 * 864e5);
  save('.claude/sessions/1.json', JSON.stringify({ pid: process.pid, sessionId: 'busy', status: 'busy' }));
  save('.claude/projects/p/done/subagents/agent-1.meta.json', JSON.stringify({ description: 'Read the code', model: 'opus', finished: true }));
  save('.claude/projects/p/done/subagents/agent-2.meta.json', JSON.stringify({ description: 'Hung agent' }), 60 * MIN);
  save('shop/mimi/STATE.md', '# State\n\n## Broken\n- a bug\n\n## Next 3\n1. Sell `tea`\n   and coffee\n2. Open a door\n\n## Open threads\n- none\n');
  const codex = (id, originator, start, end) => save(`.codex/sessions/2026/12/29/rollout-${id}.jsonl`, rows([
    { timestamp: stamp(start), type: 'session_meta', payload: { id, cwd: project, originator, timestamp: stamp(start) } },
    { timestamp: stamp(start), type: 'response_item', payload: { type: 'message', role: 'user', content: [{ text: 'Review ' + id }] } },
    { timestamp: stamp(start), type: 'turn_context', payload: { model: 'gpt-6-sol' } },
    { timestamp: stamp(start), type: 'event_msg', payload: { type: 'token_count', info: { total_token_usage: { input_tokens: 1e6, cached_input_tokens: 0, output_tokens: 0 } } } },
    { timestamp: stamp(start), type: 'event_msg', payload: { type: end } }]), 7 * MIN);
  session('driver', [user('Ask Codex'), reply(use('Bash', { command: 'codex exec "review"' }), 'tool_use'), user([{ type: 'tool_result', tool_use_id: 't1' }]), reply('Reviewed.')]);
  codex('child', 'codex_exec', 7.5 * MIN, 'task_complete');
  codex('lonely', 'codex_exec', 60 * MIN, 'task_complete');
  codex('own', 'codex_cli', 60 * MIN, 'task_complete');

  const stateFile = path.join(root, 'state', 'board.json'), github = async urls => { assert.deepStrictEqual(urls, [PR]); return [[PR, { state: 'OPEN', title: 'Till' }]]; };
  const options = { home, stateFile, temp: path.join(root, 'temp'), github }, board = new Board(options);
  await board.read(7);
  await new Promise(setImmediate);
  let data = await board.read(7);
  const card = id => data.cards.find(c => c.id === id), column = id => card(id) && card(id).column;
  const expected = { done: 'done', asks: 'needs', 'old-question': 'done', 'tool-ask': 'needs', answered: 'done', broke: 'needs', fresh: 'working', busy: 'working', error: 'needs', stopped: 'needs', review: 'review', steps: 'needs', driver: 'done', own: 'done', paid: 'done', crew: 'needs', ancient: undefined };
  assert.deepStrictEqual(Object.fromEntries(Object.keys(expected).map(id => [id, column(id)])), expected);
  assert.strictEqual(card('asks').why, 'Should the button be red?');
  assert.strictEqual(card('steps').why, 'Stopped with 2 of 3 steps open');  // only posted messages count in a thread
  assert.deepStrictEqual([card('steps').title, card('steps').prompt], ['Board', 'make a board']);
  assert.strictEqual(card('done').title, 'Fix till');
  assert.deepStrictEqual(card('done').agents.map(a => a.title + ' ' + a.state).sort(), ['Hung agent stopped', 'Read the code done']);
  assert.deepStrictEqual(card('driver').agents.map(a => a.title), ['Review child']);
  assert.deepStrictEqual([card('bot').automated, card('lonely').automated, card('own').automated], [true, true, false]);
  const plan = text => data.cards.find(c => c.kind === 'plan' && c.title === text), plans = () => data.cards.filter(c => c.kind === 'plan').map(c => [c.group, c.title, c.column]);
  assert.deepStrictEqual(plans(), [['Task', 'T1 Shared base', 'done'], ['Task', 'T2 Checkout', 'planned'], ['Next', 'Sell tea and coffee', 'planned'], ['Next', 'Open a door', 'planned']]);
  assert.deepStrictEqual(data.projects.map(p => p.name), ['shop']);
  // 100k + 100k + 50k output tokens at $20 a million; a repeated line counts once.
  assert.deepStrictEqual([card('paid').cost.toFixed(2), card('paid').agents[0].cost.toFixed(2), Math.round(card('paid').worked / MIN)], ['5.00', '1.00', 3]);
  assert.deepStrictEqual(card('crew').tasks, [
    { text: 'T1', stage: 'done', rounds: [{ checks: 'fail', review: '' }, { checks: 'pass', review: 'pass' }] },
    { text: 'T2', stage: 'checks', rounds: [{ checks: 'fail', review: '' }] }]);
  assert.strictEqual(card('crew').why, 'Stopped with 1 of 2 tasks open');
  assert.strictEqual(card('child'), undefined);
  assert.strictEqual(card('driver').agents[0].cost.toFixed(2), '2.00');

  // A moved card stays until its session does something new, also after a restart.
  board.move('done', 'review'); board.move(plan('Open a door').id, 'done');
  data = await new Board(options).read(7);
  assert.deepStrictEqual([column('done'), plan('Open a door').column], ['review', 'done']);
  session('done', [user('One more thing', { timestamp: new Date(Date.now() + 1000).toISOString() }), reply('Ready.', 'end_turn', { timestamp: new Date(Date.now() + 2000).toISOString() })], 0);
  data = await board.read(7);
  assert.strictEqual(column('done'), 'done');

  // What was done before the period leaves the board. Open plans stay.
  const old = new Date(Date.now() - 3 * 864e5);
  for (const file of ['shop/mimi/STATE.md', 'shop/docs/tasks.md']) fs.utimesSync(path.join(home, file), old, old);
  data = await board.read(2); assert.deepStrictEqual(plans().map(p => p[1]), ['T2 Checkout', 'Sell tea and coffee']);
  data = await board.read(7); assert.strictEqual(plans().length, 4);

  // The project of a subfolder and of a worktree is the repository.
  const repo = path.join(home, 'big'), tree = path.join(home, 'trees', 'try');
  save('big/.git/HEAD', ''); save('big/src/a.js', ''); save('trees/try/.git', `gitdir: ${repo.replace(/\\/g, '/')}/.git/worktrees/try\n`);
  assert.deepStrictEqual([path.join(repo, 'src'), tree, path.join(project, 'gone'), path.join(home, 'loose')].map(d => path.basename(projectOf(d, home))), ['big', 'big', 'shop', 'loose']);

  // A half-written line is read once it is complete.
  const line = rows([reply('Shall I go on?')]);
  session('asks', [user('Yes')], 2 * MIN); save('.claude/projects/p/asks.jsonl', line.slice(0, 50), 3 * MIN);
  data = await board.read(7); assert.strictEqual(card('asks').why, 'Broke off in the middle');
  save('.claude/projects/p/asks.jsonl', line.slice(50), 4 * MIN);
  data = await board.read(7); assert.strictEqual(card('asks').why, 'Shall I go on?');

  assert.strictEqual(endQuestion('See [this](https://x.y/?a=1).'), '');
  assert.strictEqual(endQuestion('1. Red?\n2. Blue?'), 'Blue?');

  const port = 41000 + process.pid % 2000, server = await serve(board, port), host = `127.0.0.1:${port}`, json = { 'Content-Type': 'application/json' };
  const move = headers => request(port, { path: '/api/move', method: 'POST', headers }, JSON.stringify({ id: 'broke', column: 'done' }));
  assert.strictEqual((await request(port, { path: '/', headers: { host } })).code, 200);
  assert.strictEqual((await request(port, { path: '/api/board', headers: { host: 'evil.example' } })).code, 403);
  assert.strictEqual((await move({ host, ...json, origin: 'http://evil.example' })).code, 403);
  assert.strictEqual((await move({ host, ...json })).code, 403);
  assert.strictEqual((await move({ host, ...json, origin: `http://${host}` })).code, 200);
  data = JSON.parse((await request(port, { path: '/api/board?days=7', headers: { host } })).text);
  assert.strictEqual(column('broke'), 'done');
  server.close(); server.closeAllConnections();
  console.log('board tests passed');
})().finally(() => fs.rmSync(root, { recursive: true, force: true })).catch(e => { console.error(e); process.exit(1); });
