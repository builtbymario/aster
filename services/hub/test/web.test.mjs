import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';
import { spokenTexts } from '../testing/spoken.mjs';
import { english } from '../web/js/english.js';
import { qr } from '../web/js/qr.js';

const web = new URL('../web/', import.meta.url);
const sources = readdirSync(web, { recursive: true }).map(String).filter(name => name.endsWith('.js')).map(name => [name, readFileSync(new URL(name, web), 'utf8')]);

test('every text has its English, with the same places for values, and none is left over', async () => {
  const texts = await spokenTexts();
  assert.deepEqual([...texts].filter(text => !Object.hasOwn(english, text)), []);
  assert.deepEqual(Object.keys(english).filter(text => !texts.has(text)), []);
  for (const [text, translation] of Object.entries(english)) assert.equal(text.split('%@').length, translation.split('%@').length, text);
});
test('nothing in the dashboard turns text into markup or code', () => {
  for (const [name, source] of sources) assert.doesNotMatch(source, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|srcdoc|javascript:/, name);
});
test('QR codes keep their fixed parts and their size', () => {
  const text = 'otpauth://totp/Aster%20Hub:ana@empresa.com?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Aster%20Hub', cells = qr(text), size = cells.length;
  assert.equal((size - 17) % 4, 0);
  for (const [x, y] of [[0, 0], [size - 7, 0], [0, size - 7]]) assert.deepEqual([cells[y][x], cells[y + 1][x + 1], cells[y + 3][x + 3]], [true, false, true]);
  // Both copies of the format carry the same 15 bits.
  const first = [...[0, 1, 2, 3, 4, 5, 7, 8].map(y => cells[y][8]), cells[8][7], ...[5, 4, 3, 2, 1, 0].map(x => cells[8][x])], second = [...Array.from({ length: 8 }, (_, at) => cells[8][size - 1 - at]), ...Array.from({ length: 7 }, (_, at) => cells[size - 7 + at][8])];
  assert.deepEqual(first, second);
  assert.throws(() => qr('x'.repeat(400)), RangeError);
});
