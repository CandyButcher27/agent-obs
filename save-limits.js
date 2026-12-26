// Claude Code gives its limits only to the status line. This keeps them in ~/.claude/usage-limits.json for obs.
// As a status line command: node save-limits.js
// From your own status line script: require('/path/to/save-limits.js')(data.rate_limits)
const fs = require('fs'), os = require('os'), path = require('path');

// An idle session repeats old numbers, so the later window wins, and within one window the higher use wins.
function saveLimits(limits, file = path.join(os.homedir(), '.claude', 'usage-limits.json')) {
  try {
    let old = {};
    try { old = JSON.parse(fs.readFileSync(file, 'utf8')); } catch {}
    const next = { ...old };
    for (const k of ['five_hour', 'seven_day']) {
      const a = limits?.[k], b = old[k];
      if (a?.used_percentage == null || a.resets_at == null) continue;
      const later = b ? a.resets_at - b.resets_at : Infinity;
      if (later > 60 || (later >= -60 && a.used_percentage > b.used_percentage)) {
        next[k] = { used_percentage: a.used_percentage, resets_at: a.resets_at };
      }
    }
    if (JSON.stringify(next) === JSON.stringify(old)) return;
    fs.writeFileSync(`${file}.${process.pid}`, JSON.stringify(next));
    fs.renameSync(`${file}.${process.pid}`, file);
  } catch {}   // a status line must never fail because of this
}

module.exports = saveLimits;

if (require.main === module) {
  let raw = '';
  process.stdin.on('data', chunk => raw += chunk);
  process.stdin.on('end', () => {
    let data = {};
    try { data = JSON.parse(raw); } catch {}
    saveLimits(data.rate_limits);
    const left = k => data.rate_limits?.[k]?.used_percentage == null ? '-' : `${Math.round(100 - data.rate_limits[k].used_percentage)}%`;
    console.log(`${data.model?.display_name ?? 'Claude'} | left: 5h ${left('five_hour')}, week ${left('seven_day')}`);
  });
}
