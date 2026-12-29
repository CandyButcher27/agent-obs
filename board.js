// obs board: a local web page that sorts agent work into columns. Reads the logs, changes none of them.
// node board.js [--port 4777] [--no-open]   starts it in the background, or finds the one that runs, and opens the project of this folder
// node board.js --serve [--port 4777]       runs it here
'use strict';
const fs = require('fs'), os = require('os'), path = require('path'), http = require('http');
const { execFile, spawn } = require('child_process');
const { priceOf, claudeCost, codexCost } = require('./costs.js');

const DAY = 864e5, COLUMNS = ['planned', 'working', 'needs', 'review', 'done'];
const clean = (s, max = 160) => { s = String(s || '').replace(/\s+/g, ' ').trim(); return s.length > max ? s.slice(0, max - 1).trimEnd() + '…' : s; };
const readJson = file => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; } };
const list = dir => { try { return fs.readdirSync(dir, { withFileTypes: true }); } catch { return []; } };
const mtime = file => { try { return fs.statSync(file).mtimeMs; } catch { return 0; } };
const inside = (folder, parent) => { const r = path.relative(parent, folder); return r === '' || (!r.startsWith('..') && !path.isAbsolute(r)); };

// Calls onLine for each complete line after log.pos. A half-written last line stays for the next read.
function readNew(log, onLine) {
  let fd;
  try { fd = fs.openSync(log.file, 'r'); } catch { return; }
  try {
    const size = fs.fstatSync(fd).size;
    if (size < log.pos) log.pos = 0;
    let rest = Buffer.alloc(0);
    while (log.pos + rest.length < size) {
      const chunk = Buffer.allocUnsafe(Math.min(8 << 20, size - log.pos - rest.length));
      const n = fs.readSync(fd, chunk, 0, chunk.length, log.pos + rest.length);
      if (!n) break;
      const data = rest.length ? Buffer.concat([rest, chunk.subarray(0, n)]) : chunk.subarray(0, n);
      let from = 0, end;
      while ((end = data.indexOf(10, from)) >= 0) { onLine(data.subarray(from, end)); from = end + 1; }
      log.pos += from;
      rest = data.subarray(from);
    }
  } finally { fs.closeSync(fd); }
}

const STATE = path.join('mimi', 'STATE.md'), TASKS = path.join('docs', 'tasks.md');

// The project of a folder: the repository around it, also for a worktree, else the folder that holds its plan, else the folder itself.
function projectOf(folder, home = os.homedir()) {
  try { folder = fs.realpathSync.native(folder); } catch { }  // Windows accepts any case, the name needs one
  let plan = '';
  for (let dir = folder; dir && dir !== home && dir !== path.dirname(dir); dir = path.dirname(dir)) {
    const git = path.join(dir, '.git');
    if (mtime(git)) {
      let link = null;
      try { link = /^gitdir: (.+?)[\\/]\.git[\\/]worktrees[\\/]/.exec(fs.readFileSync(git, 'utf8')); } catch { }  // a folder, so no worktree
      return link ? path.resolve(dir, link[1]) : dir;
    }
    if (!plan && [STATE, TASKS].some(f => mtime(path.join(dir, f)))) plan = dir;
  }
  return plan || folder;
}

const WANTED = new Set(['ai-title', 'custom-title', 'pr-link']);
const ASKS = { AskUserQuestion: 'Asks you a question', ExitPlanMode: 'Its plan waits for your yes' };
const textOf = content => typeof content === 'string' ? content
  : Array.isArray(content) ? content.filter(b => b.type === 'text').map(b => b.text).join('\n') : '';

// One reply is logged as several lines that repeat the same usage.
function addCost(s, message) {
  if (!message.usage || message.id === s.counted || message.model === '<synthetic>') return;
  s.counted = message.id;
  if (priceOf(message.model)) s.cost += claudeCost(message.model, message.usage); else s.unpriced = true;
}

// Working time: a gap over 10 minutes is a pause, and the wait for the next prompt is the user's time.
function addTime(s, time, waited) {
  if (s.clock && !waited && time > s.clock && time - s.clock <= 10 * 60e3) s.worked += time - s.clock;
  if (!s.clock || time > s.clock) s.clock = time;
}

function readClaudeLine(s, line) {
  const head = line.subarray(0, 48).toString('latin1'), type = /^\{"type":"([^"]+)"/.exec(head);
  if (type && !WANTED.has(type[1]) && type[1] !== 'user' && type[1] !== 'assistant') return;
  let row;
  try { row = JSON.parse(line.toString('utf8')); } catch { return; }
  if (row.type === 'ai-title') { s.title = row.aiTitle; return; }
  if (row.type === 'custom-title') { s.title = row.customTitle; return; }
  if (row.type === 'pr-link') { if (/^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+$/.test(row.prUrl)) s.prs.add(row.prUrl); return; }
  if ((row.type !== 'user' && row.type !== 'assistant') || row.isSidechain || !row.message) return;
  const time = Date.parse(row.timestamp) || 0;
  s.cwd ||= row.cwd;  // where it started: a later cd does not change its project
  s.branch = row.gitBranch || s.branch;
  s.automated ||= row.entrypoint === 'sdk-cli' || !!row.entrypointInherited;
  const content = row.message.content;

  if (row.type === 'user') {
    const results = Array.isArray(content) ? content.filter(b => b.type === 'tool_result') : [];
    if (results.length) { for (const b of results) s.asks.delete(b.tool_use_id); addTime(s, time); s.at = time; s.open = true; return; }
    const text = textOf(content).trim();
    if (text.startsWith('[Request interrupted')) { addTime(s, time); s.at = time; s.open = false; s.asks.clear(); s.end = 'You stopped it'; return; }
    // Skill texts and the output of slash commands are not prompts.
    if ((row.isMeta && !row.promptSource) || /^<(command-|local-command|bash-)/.test(text)) return;
    addTime(s, time, !s.open);
    s.at = time; s.open = true; s.end = ''; s.said = ''; s.asks.clear();
    if (!s.prompt && !text.startsWith('<task-notification>')) {
      // A thread of a Claude project wraps the person's words in a message tag.
      const wrapped = /<message trigger="true"[^>]*>([\s\S]*?)<\/message>/.exec(text);
      s.prompt = clean(wrapped ? wrapped[1] : text, 400);
    }
    return;
  }

  addTime(s, time); addCost(s, row.message);
  s.at = time;
  if (row.isApiErrorMessage) { s.open = false; s.end = 'Failed: ' + clean(textOf(content), 120); return; }
  s.end = '';
  s.open = row.message.stop_reason !== 'end_turn' && row.message.stop_reason !== 'stop_sequence';
  const text = textOf(content).trim();
  if (text) { s.last = text; if (!s.posted) s.said = text; }
  for (const b of Array.isArray(content) ? content : []) {
    if (b.type !== 'tool_use') continue;
    const input = b.input || {};
    if (ASKS[b.name]) s.asks.set(b.id, ASKS[b.name]);
    else if (/__update_progress_checklist$/.test(b.name)) s.checklist = readChecklist(input.text);
    // In a thread of a Claude project the person sees only posted messages.
    else if (/__post_message$/.test(b.name)) { s.posted = true; s.said = s.last = String(input.text || ''); }
    else if (/^(Bash|PowerShell)$/.test(b.name) && /\bcodex\b|agents\.sh/.test(input.command)) s.codexCalls.push(time);
  }
}

function readChecklist(text) {
  const lines = String(text || '').split('\n').map(l => l.trim()).filter(Boolean);
  const steps = lines.filter(l => /^[✓✱○]/.test(l)).map(l => ({ state: { '✓': 'done', '✱': 'working', '○': 'todo' }[l[0]], text: clean(l.slice(1), 200) }));
  return { title: /^[✓✱○]/.test(lines[0] || '✓') ? '' : clean(lines[0]), steps };
}

function readCodexLine(c, line) {
  const text = line.toString('utf8');
  if (!/"type":"(session_meta|turn_context|token_count|task_started|task_complete|turn_aborted|message)"/.test(text.slice(0, 400))) return;
  let row;
  try { row = JSON.parse(text); } catch { return; }
  const p = row.payload || {}, time = Date.parse(row.timestamp) || 0;
  if (row.type === 'session_meta') { c.id = p.id; c.cwd = p.cwd; c.start = Date.parse(p.timestamp) || time; c.exec = p.originator === 'codex_exec'; c.branch = p.git && p.git.branch; }
  else if (row.type === 'turn_context') c.model = p.model;
  else if (p.type === 'token_count') {
    const t = p.info && p.info.total_token_usage;
    if (t) { c.cost = codexCost(c.model, t.input_tokens, t.cached_input_tokens, t.output_tokens); c.unpriced = !priceOf(c.model); }
  } else if (p.type === 'task_started') { addTime(c, time, true); c.state = 'working'; }
  else if (p.type === 'task_complete') { c.state = 'done'; c.last = p.last_agent_message || c.last; }
  else if (p.type === 'turn_aborted') c.state = 'stopped';
  else if (p.type === 'message' && p.role === 'user') {
    const said = (p.content || []).map(x => x.text || '').join('\n').trim();
    if (!c.prompt && said && !/^(<|# AGENTS\.md)/.test(said)) c.prompt = clean(said, 400);
  } else if (p.type === 'message' && p.role === 'assistant') c.last = (p.content || []).map(x => x.text || '').join('\n') || c.last;
  if (time) { addTime(c, time); c.at = time; }
}

// The task list that kickoff writes and orchestrate ticks off: "## T1 Title", with "Status: done" below it.
function readTasks(file) {
  const tasks = [];
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const task = /^##\s+(T\d+\b.*)/.exec(line), status = /^\W*Status\W+(.+)/i.exec(line);
    if (task) tasks.push({ text: clean(task[1].replace(/[`*]/g, ''), 400), done: false });
    else if (status && tasks.length) tasks[tasks.length - 1].done = /^done\b/i.test(status[1]);
  }
  return tasks;
}

// Where each task of an /orchestrate run stands. candy-skills notes one line per step in ~/.candy-skills/tasks/<session>.jsonl.
function readMark(tasks, line) {
  let row;
  try { row = JSON.parse(line.toString('utf8')); } catch { return; }
  if (typeof row.task !== 'string' || !row.task) return;
  let task = tasks.get(row.task);
  if (!task) tasks.set(row.task, task = { text: clean(row.task, 200), stage: 'build', rounds: [] });
  if (row.stage === 'build' || !task.rounds.length) task.rounds.push({ checks: '', review: '' });
  if (row.stage === 'checks' || row.stage === 'review') task.rounds[task.rounds.length - 1][row.stage] = row.result === 'pass' ? 'pass' : 'fail';
  if (['build', 'checks', 'review', 'done', 'stopped'].includes(row.stage)) task.stage = row.stage;
}

// The planned work of a project: "Next" and "Open threads" in the mimi/STATE.md that its agents keep.
function readPlan(file) {
  const next = [], threads = [];
  let into = null;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    if (/^#/.test(line)) { into = /^## Next/i.test(line) ? next : /^## Open threads/i.test(line) ? threads : null; continue; }
    const item = into && /^(?:\d+\.|[-*])\s+(.+)/.exec(line);
    if (item) into.push(item[1]);
    else if (into && into.length && /^\s+\S/.test(line)) into[into.length - 1] += ' ' + line.trim();
  }
  const tidy = items => items.map(t => clean(t.replace(/[`*]/g, ''), 400)).filter(t => !/^(none|nothing)\b.{0,20}$/i.test(t));
  return { next: tidy(next), threads: tidy(threads) };
}

// The question an answer ends with, or ''. Only the last paragraph counts: a question further up was answered on the way.
function endQuestion(text) {
  const end = String(text || '').trim().split(/\n\s*\n/).pop().replace(/\]\([^)]*\)/g, ']').replace(/https?:\S+/g, '').replace(/[*`[\]]/g, '');
  const questions = end.split(/(?<=[.!?])\s+|\n/).filter(q => /\?\W*$/.test(q));
  return clean((questions.pop() || '').replace(/^\s*(\d+\.|[-•])\s*/, ''), 180);
}

class Board {
  constructor({ home = os.homedir(), stateFile, temp = os.tmpdir(), github = askGitHub, now = Date.now } = {}) {
    Object.assign(this, { home, temp, github, now, stateFile });
    this.claude = path.join(home, '.claude'); this.codex = path.join(home, '.codex', 'sessions');
    this.logs = new Map(); this.codexLogs = new Map(); this.cwds = new Map(); this.used = new Map(); this.names = new Map(); this.prs = new Map(); this.prsAt = 0;
    this.saved = { moves: {}, ...readJson(stateFile) };
  }

  save(change) {
    change(this.saved);
    fs.mkdirSync(path.dirname(this.stateFile), { recursive: true });
    fs.writeFileSync(this.stateFile + '.tmp', JSON.stringify(this.saved));
    fs.renameSync(this.stateFile + '.tmp', this.stateFile);
  }

  move(id, column) {
    if (typeof id !== 'string' || !id || id.length > 1000 || (column !== null && !COLUMNS.includes(column))) throw new Error('bad move');
    this.save(s => { if (column) s.moves[id] = { column, at: this.now() }; else delete s.moves[id]; });
  }

  // A name and not a path, so that a project keeps its board when its folder moves.
  nameOf(folder) {
    if (!this.names.has(folder)) this.names.set(folder, folder ? path.basename(projectOf(folder, this.home)) : '');
    return this.names.get(folder);
  }

  async scan(days) {
    const since = this.now() - days * DAY, projects = path.join(this.claude, 'projects');
    for (const d of list(projects)) {
      if (!d.isDirectory()) continue;
      for (const f of list(path.join(projects, d.name))) {
        if (!f.name.endsWith('.jsonl')) continue;
        const file = path.join(projects, d.name, f.name), changed = mtime(file);
        this.used.set(d.name, Math.max(changed, this.used.get(d.name) || 0));
        if (changed < since) continue;
        let s = this.logs.get(file);
        if (!s) this.logs.set(file, s = { file, id: f.name.slice(0, -6), pos: 0, at: 0, prs: new Set(), asks: new Map(), codexCalls: [], cost: 0, worked: 0, subs: new Map(), checklist: null, said: '', last: '' });
        if (s.changed === changed) continue;
        s.changed = changed;
        readNew(s, line => readClaudeLine(s, line));
        await new Promise(setImmediate);  // keep answering the page during the first read
      }
    }
    const walk = (dir, depth) => list(dir).flatMap(e => e.isDirectory() && depth ? walk(path.join(dir, e.name), depth - 1) : e.name.endsWith('.jsonl') ? [path.join(dir, e.name)] : []);
    // A recent session may have started its Codex runs long ago, and they count in its cost.
    for (const file of walk(this.codex, 3)) {
      const changed = mtime(file);
      if (changed < this.now() - 30 * DAY) continue;
      let c = this.codexLogs.get(file);
      if (!c) this.codexLogs.set(file, c = { file, pos: 0, at: 0, cost: 0, worked: 0, state: 'working' });
      if (c.changed === changed) continue;
      c.changed = changed;
      readNew(c, line => readCodexLine(c, line));
      await new Promise(setImmediate);
    }
  }

  // Running Claude processes by session id.
  running() {
    const found = new Map(), dir = path.join(this.claude, 'sessions');
    for (const f of list(dir)) {
      const p = f.name.endsWith('.json') && readJson(path.join(dir, f.name));
      if (!p || !p.sessionId) continue;
      try { process.kill(p.pid, 0); } catch (e) { if (e.code !== 'EPERM') continue; }
      found.set(p.sessionId, p);
    }
    return found;
  }

  agentsOf(s, live) {
    const dir = path.join(s.file.slice(0, -6), 'subagents');
    return list(dir).filter(f => f.name.endsWith('.meta.json')).flatMap(f => {
      const file = path.join(dir, f.name), meta = readJson(file);
      if (!meta) return [];
      const at = mtime(file.replace('.meta.json', '.jsonl')) || mtime(file);
      let sub = s.subs.get(f.name);
      if (!sub) s.subs.set(f.name, sub = { file: file.replace('.meta.json', '.jsonl'), pos: 0, cost: 0 });
      if (sub.changed !== at) {
        sub.changed = at;
        readNew(sub, line => { if (line.includes('"type":"assistant"')) try { const row = JSON.parse(line.toString('utf8')); if (row.type === 'assistant') addCost(sub, row.message); } catch { } });
      }
      return [{ kind: 'claude', title: clean(meta.description || meta.agentType), model: meta.model || '', at, cost: sub.cost, unpriced: !!sub.unpriced,
        state: meta.finished ? 'done' : live && this.now() - at < 10 * 60e3 ? 'working' : 'stopped' }];
    });
  }

  tasksOf(s) {
    s.marks ||= { file: path.join(this.home, '.candy-skills', 'tasks', s.id + '.jsonl'), pos: 0, tasks: new Map() };
    const changed = mtime(s.marks.file);
    if (changed && changed !== s.marks.changed) { s.marks.changed = changed; readNew(s.marks, line => readMark(s.marks.tasks, line)); }
    return [...s.marks.tasks.values()];
  }

  stateOf(s, proc, prs, tasks) {
    const ask = [...s.asks.values()].pop();
    if (ask) return ['needs', ask];
    const status = proc && proc.status;
    if (status === 'busy' || status === 'shell') return ['working', ''];
    if (status && status !== 'idle') return ['needs', 'Waits for you'];
    if (s.end) return ['needs', s.end];
    if (s.open && !proc) return this.now() - s.changed < 2 * 60e3 ? ['working', ''] : ['needs', 'Broke off in the middle'];
    const question = endQuestion(s.said), left = s.checklist ? s.checklist.steps.filter(x => x.state !== 'done').length : 0;
    if (question) return ['needs', question];
    const open = tasks.filter(t => t.stage !== 'done').length;
    if (open) return ['needs', `Stopped with ${open} of ${tasks.length} tasks open`];
    if (left) return ['needs', `Stopped with ${left} of ${s.checklist.steps.length} steps open`];
    if (prs.some(p => p.state === 'OPEN')) return ['review', 'Pull request is open'];
    return ['done', ''];
  }

  plans() {
    const projects = path.join(this.claude, 'projects'), folders = new Set();
    for (const s of this.logs.values()) if (s.cwd) this.cwds.set(path.basename(path.dirname(s.file)), s.cwd);
    for (const d of list(projects)) {
      if (!d.isDirectory()) continue;
      if (!this.cwds.has(d.name)) {
        let cwd = null;
        for (const f of list(path.join(projects, d.name)).filter(f => f.name.endsWith('.jsonl')).slice(0, 3)) {
          const fd = fs.openSync(path.join(projects, d.name, f.name), 'r'), head = Buffer.alloc(256 << 10);
          try { fs.readSync(fd, head, 0, head.length, 0); } finally { fs.closeSync(fd); }
          const m = /"cwd":("(?:[^"\\]|\\.)*")/.exec(head.toString('utf8'));
          if (m) { cwd = JSON.parse(m[1]); break; }
        }
        this.cwds.set(d.name, cwd);
      }
      // A session may start in a subfolder, so look upwards too, but never at or above the user folder.
      for (let dir = this.cwds.get(d.name); dir && inside(dir, this.home) && dir !== this.home; dir = path.dirname(dir)) {
        if (!inside(dir, this.temp) && [STATE, TASKS].some(f => fs.existsSync(path.join(dir, f)))) folders.add(fs.realpathSync.native(dir));
      }
    }
    return [...folders].flatMap(folder => {
      const state = path.join(folder, STATE), tasks = path.join(folder, TASKS), at = Math.max(mtime(state), mtime(tasks));
      const { next, threads } = mtime(state) ? readPlan(state) : { next: [], threads: [] };
      const seen = new Set(), items = [...(mtime(tasks) ? readTasks(tasks) : []).map(t => ({ ...t, group: 'Task' })), ...next.map(text => ({ text, group: 'Next' })), ...threads.map(text => ({ text, group: 'Open thread' }))];
      return items.filter(i => !seen.has(i.text) && seen.add(i.text)).map(i => ({ id: 'plan:' + folder + '|' + i.text, kind: 'plan', title: i.text, group: i.group, project: this.nameOf(folder), folder, at, column: i.done ? 'done' : 'planned', why: '' }));
    });
  }

  async read(days = 7) {
    await this.scan(days);
    const since = this.now() - days * DAY, running = this.running(), cards = [];
    const sessions = [...this.logs.values()].filter(s => s.changed >= since && (s.prompt || s.title));
    const wanted = new Set(sessions.filter(s => !s.automated).flatMap(s => [...s.prs]));
    this.refreshPrs(wanted);
    for (const s of sessions) {
      const proc = running.get(s.id), folder = s.cwd || '';
      const prs = [...s.prs].map(url => ({ url, name: url.split('/').slice(4, 5) + '#' + url.split('/').pop(), ...this.prs.get(url) }));
      const tasks = this.tasksOf(s), [column, why] = this.stateOf(s, proc, prs, tasks), hidden = s.automated || (folder && inside(folder, this.temp));
      const named = proc && proc.name && proc.nameSource !== 'derived' ? proc.name : '';
      cards.push({ id: s.id, kind: 'claude', title: clean(named || s.title || (s.checklist && s.checklist.title) || s.prompt, 120), project: this.nameOf(folder), folder,
        branch: s.branch === 'HEAD' ? '' : s.branch || '', at: s.at || s.changed, column, why, live: !!proc, automated: !!hidden, prompt: s.prompt || '', last: String(s.last).trim().slice(0, 4000),
        steps: s.checklist ? s.checklist.steps : [], tasks, prs, agents: this.agentsOf(s, !!proc), calls: s.codexCalls, cost: s.cost, worked: s.worked, unpriced: !!s.unpriced });
    }
    for (const c of this.codexLogs.values()) {
      if (!c.id) continue;
      const state = c.state === 'working' && this.now() - c.changed > 10 * 60e3 ? 'stopped' : c.state;
      // Codex does not name the Claude session that started it: take the latest shell call that names codex, at most 2 minutes earlier.
      let owner = null, best = c.start - 120e3;
      if (c.exec) for (const card of cards) for (const t of card.calls || []) if (t <= c.start + 1000 && t >= best) { best = t; owner = card; }
      if (owner) { owner.agents.push({ kind: 'codex', title: clean(c.prompt || 'Codex run'), model: c.model || '', at: c.at, state, cost: c.cost, unpriced: !!c.unpriced }); continue; }
      const ask = state === 'done' && !c.exec ? endQuestion(c.last) : '';
      cards.push({ id: c.id, kind: 'codex', title: clean(c.prompt || 'Codex run', 120), project: this.nameOf(c.cwd || ''), folder: c.cwd || '', branch: c.branch || '', at: c.at,
        column: state === 'working' ? 'working' : state === 'stopped' || ask ? 'needs' : 'done', why: state === 'stopped' ? 'Broke off in the middle' : ask,
        live: state === 'working', automated: !!c.exec, prompt: c.prompt || '', last: String(c.last || '').slice(0, 4000), steps: [], tasks: [], prs: [], agents: [], cost: c.cost, worked: c.worked, unpriced: !!c.unpriced });
    }
    cards.push(...this.plans());
    for (const card of cards) {
      delete card.calls;
      if (card.agents) {
        card.agents.sort((a, b) => b.at - a.at);
        for (const a of card.agents) { card.cost += a.cost; card.unpriced ||= a.unpriced; }
      }
      // A card stays where the user put it until its session goes on. A planned item has no such moment.
      const move = this.saved.moves[card.id];
      if (move && (card.kind === 'plan' || move.at >= card.at)) { card.column = move.column; card.moved = true; }
    }
    // Sessions that nobody touched in this period leave the board, open plans stay.
    const recent = cards.filter(c => c.at >= since || c.column === 'working' || (c.kind === 'plan' && c.column !== 'done')).sort((a, b) => b.at - a.at);
    const projects = {}, used = (name, at) => { if (name) projects[name] = Math.max(at, projects[name] || 0); };
    for (const [dir, cwd] of this.cwds) if (cwd && !inside(cwd, this.temp)) used(this.nameOf(cwd), this.used.get(dir) || 0);
    for (const c of cards) if (!c.automated) used(c.project, c.at);
    return { days, github: this.githubState || '', projects: Object.entries(projects).map(([name, at]) => ({ name, at })).sort((a, b) => b.at - a.at), cards: recent };
  }

  refreshPrs(urls) {
    const due = [...urls].filter(u => { const p = this.prs.get(u); return !p || p.state === 'OPEN' || !p.state; });
    const isNew = due.some(u => !this.prs.has(u));
    if (this.asking || !due.length || (!isNew && this.now() - this.prsAt < 5 * 60e3)) return;
    this.asking = true; this.prsAt = this.now();
    for (const u of due) if (!this.prs.has(u)) this.prs.set(u, {});
    this.github(due).then(found => { this.githubState = ''; for (const [u, p] of found) this.prs.set(u, p); },
      () => { this.githubState = 'GitHub did not answer, so In review may be incomplete. Check `gh auth status`.'; })
      .finally(() => { this.asking = false; });
  }
}

// State of many pull requests in one call, through the gh command the user is already signed in to.
function askGitHub(urls) {
  const parts = urls.slice(0, 100).map((u, i) => { const [, , , owner, name, , n] = u.split('/'); return `p${i}: repository(owner: "${owner}", name: "${name}") { pullRequest(number: ${n}) { state isDraft title } }`; });
  return new Promise((resolve, reject) => execFile('gh', ['api', 'graphql', '-f', `query={ ${parts.join(' ')} }`], { timeout: 20e3, windowsHide: true }, (error, out) => {
    // One deleted repository makes gh exit with 1, while the rest of the answer is fine.
    let data = null;
    try { data = JSON.parse(out).data; } catch { }
    if (!data) return reject(error || new Error('no data'));
    resolve(urls.slice(0, 100).flatMap((u, i) => { const p = data[`p${i}`] && data[`p${i}`].pullRequest; return p ? [[u, { state: p.state, draft: p.isDraft, title: p.title }]] : [[u, { state: 'UNKNOWN' }]]; }));
  }));
}

function serve(board, port) {
  let last = Date.now(), reading = null;
  const version = mtime(__filename);
  const names = new Set([`127.0.0.1:${port}`, `localhost:${port}`]);
  const server = http.createServer(async (req, res) => {
    const send = (code, body, type = 'application/json') => {
      res.writeHead(code, { 'Content-Type': type + '; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
        'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; img-src data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'" });
      res.end(typeof body === 'string' ? body : JSON.stringify(body));
    };
    try {
      // The page shows prompts, so other websites must not reach it through a name that points to this computer.
      if (!names.has(req.headers.host)) return send(403, { error: 'wrong host' });
      last = Date.now();
      const url = new URL(req.url, `http://${req.headers.host}`);
      if (req.method === 'GET' && url.pathname === '/') return send(200, fs.readFileSync(path.join(__dirname, 'board.html'), 'utf8'), 'text/html');
      if (req.method === 'GET' && url.pathname === '/api/ping') {
        // After an update the old process makes room for the new one.
        const old = mtime(__filename) !== version;
        if (old) res.once('finish', () => process.exit(0));
        return send(200, { app: 'obs-board', old });
      }
      if (req.method === 'GET' && url.pathname === '/api/board') {
        const days = Math.min(30, Math.max(1, Number(url.searchParams.get('days')) || 7));
        while (reading) await reading.catch(() => { });
        reading = board.read(days);
        try { return send(200, await reading); } finally { reading = null; }
      }
      if (req.method === 'POST' && url.pathname === '/api/move') {
        if (!names.has(String(req.headers.origin).replace('http://', '')) || !/^application\/json/.test(req.headers['content-type'])) return send(403, { error: 'wrong origin' });
        let body = '';
        for await (const part of req) { body += part; if (body.length > 1e4) return send(413, { error: 'too large' }); }
        try { const b = JSON.parse(body); board.move(b.id, b.column); } catch (e) { return send(400, { error: e.message }); }
        return send(200, { ok: true });
      }
      send(404, { error: 'not found' });
    } catch (e) { if (!res.headersSent) send(500, { error: e.message }); }
  });
  // Ends by itself when no page has asked for 10 minutes. A page in the background still asks once a minute.
  setInterval(() => { if (Date.now() - last > 10 * 60e3) process.exit(0); }, 60e3).unref();
  return new Promise((resolve, reject) => { server.once('error', reject); server.listen(port, '127.0.0.1', () => resolve(server)); });
}

async function main(args) {
  const at = args.indexOf('--port'), port = at >= 0 ? Number(args[at + 1]) : 4777, address = `http://127.0.0.1:${port}`;
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('--port needs a number from 1 to 65535');
  if (args.includes('--serve')) {
    const local = process.env.LOCALAPPDATA || path.join(os.homedir(), '.local', 'share');
    await serve(new Board({ stateFile: path.join(local, 'obs', 'board.json') }), port);
    return console.log(address);
  }
  const ping = () => fetch(address + '/api/ping', { signal: AbortSignal.timeout(2000) }).then(r => r.json()).catch(() => null);
  let running = await ping();
  if (!running || running.old) {
    spawn(process.execPath, [__filename, '--serve', '--port', String(port)], { detached: true, windowsHide: true, stdio: 'ignore' }).unref();
    for (let i = 0; i < 40 && (!running || running.old); i++) { await new Promise(r => setTimeout(r, 150)); running = await ping(); }
  }
  if (!running || running.app !== 'obs-board') throw new Error(`The board could not start. If another program uses port ${port}, try: obs board --port ${port + 1}`);
  // In the user folder there is no project, so the page lists all of them. encodeURIComponent leaves nothing that cmd reads as a command.
  const here = process.cwd(), page = here === os.homedir() ? address : address + '/?project=' + encodeURIComponent(path.basename(projectOf(here))).replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16));
  console.log(page);
  if (!args.includes('--no-open')) spawn('cmd', ['/c', 'start', '', page], { windowsHide: true, detached: true, stdio: 'ignore' }).unref();
}

if (require.main === module) main(process.argv.slice(2)).catch(e => { console.error(e.message); process.exit(1); });
module.exports = { Board, serve, endQuestion, projectOf };
