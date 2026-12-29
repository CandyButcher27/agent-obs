// What a Claude or Codex log would cost at API prices. Used by the status line and the board.
const fs = require('fs'), path = require('path');
let prices = {};
try { prices = JSON.parse(fs.readFileSync(path.join(__dirname, 'prices.json'), 'utf8')); } catch {}
const priceOf = model => prices[String(model).replace(/-\d{8}$/, '').replace(/^(gemini-.+)-(low|medium|high|xhigh)$/, '$1')];

function claudeCost(model, u) {
  const p = priceOf(model);
  if (!p) return 0;
  const n = k => u[k] || 0, hour = u.cache_creation?.ephemeral_1h_input_tokens || 0, write = n('cache_creation_input_tokens') - hour;
  const all = n('input_tokens') + n('cache_read_input_tokens') + write + hour;
  const k = u.speed === 'fast' ? 2 : model.startsWith('claude-haiku-5-5') && all > 100000 ? 5 : 1;
  return k * (n('input_tokens') * p[0] + n('output_tokens') * p[1] + n('cache_read_input_tokens') * p[2] + write * p[0] * 1.25 + hour * p[0] * 2) / 1e6;
}

// Codex counts cached tokens inside the input.
function codexCost(model, input, cached, output) {
  const p = priceOf(model);
  return p ? ((input - cached) * p[0] + cached * p[2] + output * p[1]) / 1e6 : 0;
}

module.exports = { priceOf, claudeCost, codexCost };
