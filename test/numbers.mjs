/* Cashfra number test — what was typed is what gets saved.
 *
 *   node test/numbers.mjs        (no browser, no server, no dependencies)
 *
 * A phone keyboard set to Indonesian types "0,25". num() used to strip every
 * comma, so a quarter of a BNB went into the book as 25 — a hundred times too
 * much, with nothing on screen saying so. This file holds num() to both
 * conventions, and reads the source so no field can go around it.
 *
 * num() is lifted out of index.html rather than copied, so a change to it is
 * tested here rather than drifting away from it.
 */
import { readFileSync } from 'fs';

const SRC = readFileSync(new URL('../index.html', import.meta.url), 'utf8');

const at = SRC.indexOf('function num(');
if (at < 0) throw new Error('index.html no longer defines num()');
let end = -1;
for (let j = SRC.indexOf('{', at), depth = 0; j < SRC.length; j++) {
  if (SRC[j] === '{') depth++;
  else if (SRC[j] === '}' && --depth === 0) { end = j + 1; break; }
}
if (end < 0) throw new Error('unterminated num()');
const num = new Function(SRC.slice(at, end) + '\nreturn num;')();

const ok = [], bad = [];
const check = (c, m) => (c ? ok : bad).push(m);
const reads = (typed, want, why) => {
  const got = num(typed);
  check(got === want, `${JSON.stringify(typed)} is ${want} — ${why}` + (got === want ? '' : ` (got ${got})`));
};

/* the bug itself, and its neighbours */
reads('0,25', 0.25, 'the comma an Indonesian keyboard types is a decimal point');
reads('0,5', 0.5, 'one digit after the comma');
reads('12,5', 12.5, 'a comma decimal with a whole part');
reads(',5', 0.5, 'a comma decimal with no leading zero');
reads('0,250', 0.25, 'three digits after a leading zero is still a fraction, not thousands');
reads('0,001', 0.001, 'a very small amount is not a thousand');
reads('-3,5', -3.5, 'a negative comma decimal');
reads(' 0,25 ', 0.25, 'stray spaces around it do not matter');

/* the dot convention keeps working exactly as before */
reads('0.25', 0.25, 'a dot decimal');
reads('462.94', 462.94, 'a rate typed with a dot');
reads('1,000', 1000, 'a comma followed by exactly three digits is a thousands mark');
reads('1,234,567', 1234567, 'several commas are thousands marks');
reads('11,573.50', 11573.5, 'comma thousands with a dot decimal');

/* the Indonesian way of writing a large number */
reads('1.234,56', 1234.56, 'dot thousands with a comma decimal');
reads('1.234.567', 1234567, 'several dots are thousands marks');
reads('1.234.567,89', 1234567.89, 'both marks, the last one is the decimal point');

/* things that are not typed text at all */
reads(25, 25, 'a number passes straight through');
reads('', 0, 'an empty field is zero');
reads('abc', 0, 'nonsense is zero, never NaN');
reads(undefined, 0, 'a missing value is zero');

/* Nothing may read a field's text with parseFloat/Number directly: those stop
   at the comma ("0,25" -> 0) or choke on it (NaN), which is this bug again in
   a field nobody thought to test. */
{
  const hits = [];
  const re = /(?:parseFloat|Number)\(\s*(?:\$\([^)]*\)|[\w.]+)\.value\b/g;
  for (let m; (m = re.exec(SRC));) hits.push('index.html:' + SRC.slice(0, m.index).split('\n').length);
  check(hits.length === 0,
        hits.length ? `a field is read without num(), so a comma decimal breaks there: ${hits.join(', ')}`
                    : 'no field is read with parseFloat/Number directly — typed numbers all go through num()');
}

/* The amount and rate boxes must stay text fields: type="number" on iOS hands
   back an empty string for input it does not like, and the amount box also
   accepts "0,25 bnb". */
for (const id of ['fAmt', 'fRate']) {
  const tag = (new RegExp('<input[^>]*id="' + id + '"[^>]*>').exec(SRC) || [''])[0];
  check(/type="text"/.test(tag) && /inputmode="decimal"/.test(tag),
        `#${id} is a text field with the decimal keypad`);
}

console.log(ok.map(s => '  PASS  ' + s).join('\n'));
if (bad.length) {
  console.log('\n' + bad.map(s => '  FAIL  ' + s).join('\n'));
  process.exit(1);
}
console.log(`\n  ${ok.length} checks, all passing.`);
