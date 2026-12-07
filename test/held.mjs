/* Cashfra "if held" test — today's price is shown, never booked.
 *
 *   node test/held.mjs           (no browser, no server, no dependencies)
 *
 * Every coin deal carries a line saying what that coin would be worth at the
 * price right now. It is a view: rule 1 says an entry keeps the rate and USD
 * it was saved with, and this file holds the new line to that — the sums are
 * right, and nothing it touches is ever written back to the entry.
 *
 * The functions are lifted out of index.html rather than copied.
 */
import { readFileSync } from 'fs';

const SRC = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
function lift(name) {
  const at = SRC.indexOf('function ' + name + '(');
  if (at < 0) throw new Error('index.html no longer defines ' + name + '()');
  for (let j = SRC.indexOf('{', at), depth = 0; j < SRC.length; j++) {
    if (SRC[j] === '{') depth++;
    else if (SRC[j] === '}' && --depth === 0) return SRC.slice(at, j + 1);
  }
  throw new Error('unterminated ' + name + '()');
}
const NAMES = ['num', 'pctf', 'recv', 'liveRate', 'heldNow', 'heldPct'];
const S = { rates: [['SOL', 90], ['BNB', 500], ['USDT', 1], ['USDC', 1], ['IDR', 0]], idr: 16000 };
const app = new Function('S', NAMES.map(lift).join('\n') + '\nreturn {' + NAMES.join(',') + '};')(S);

const ok = [], bad = [];
const check = (c, m) => (c ? ok : bad).push(m);
const near = (a, b) => Math.abs(a - b) < 1e-9;
const E = o => Object.assign({ type: 'in', tok: 'SOL', amt: 5, rate: 100, usd: 500, status: 'paid' }, o);

{
  const t = E({}), was = JSON.stringify(t), h = app.heldNow(t);
  check(h && near(h.v, 450) && near(h.d, -50) && near(h.pct, -10),
        '5 SOL booked at $100, now $90: worth $450 if held, $50 and 10% down');
  check(app.heldPct(h) === '−10%', `and it reads as a loss: ${app.heldPct(h)}`);
  check(JSON.stringify(t) === was, 'asking leaves the entry exactly as it was saved — rate and USD still locked');
}
{
  const h = app.heldNow(E({ tok: 'BNB', amt: 0.25, rate: 400, usd: 100 }));
  check(h && near(h.v, 125) && app.heldPct(h) === '+25%', '0.25 BNB booked at $400, now $500: $125 if held, up 25%');
}
{
  const h = app.heldNow(E({ status: 'dp', paid: 250 }));
  check(h && near(h.v, 225) && near(h.d, -25), 'a half-paid deal holds only the half that arrived: $250 received is $225 now');
}
check(app.heldNow(E({ status: 'unpaid' })) === null, 'an unpaid deal holds nothing, so it says nothing');
check(app.heldNow(E({ type: 'out' })) === null, 'money out is not something held');
check(app.heldNow(E({ tok: 'USDT', amt: 350, rate: 1, usd: 350 })) === null, 'a stablecoin gets no line — a dollar held is a dollar');
check(app.heldNow(E({ tok: 'IDR', amt: 1600000, rate: 1 / 16000, usd: 100 })) === null, 'rupiah gets no line either');
check(app.heldNow(E({ tok: 'DOGE' })) === null, 'a coin with no price in the rate list gets no line rather than a made-up one');
check(app.heldNow(E({ amt: 0, usd: 0 })) === null, 'an entry with no amount is skipped, never divided by');

/* the view may read an entry; it may never write one */
for (const n of ['liveRate', 'heldNow', 'heldPct']) {
  const body = lift(n);
  check(!/\bt\.(rate|usd|amt|paid)\s*=[^=]/.test(body) && !/\bsave\(/.test(body),
        `${n}() writes nothing to an entry and never saves`);
}

console.log(ok.map(s => '  PASS  ' + s).join('\n'));
if (bad.length) {
  console.log('\n' + bad.map(s => '  FAIL  ' + s).join('\n'));
  process.exit(1);
}
console.log(`\n  ${ok.length} checks, all passing.`);
