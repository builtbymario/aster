// QR codes in byte mode with error correction level M, versions 1 to 10: enough for a sign-in key.

/** Per version: error correction bytes per block, then [blocks, data bytes] pairs. */
const BLOCKS = [[10, [1, 16]], [16, [1, 28]], [26, [1, 44]], [18, [2, 32]], [24, [2, 43]], [16, [4, 27]], [18, [4, 31]], [22, [2, 38], [2, 39]], [22, [3, 36], [2, 37]], [26, [4, 43], [1, 44]]];
const ALIGN = [[], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50]];
const EXP = new Uint8Array(512), LOG = new Uint8Array(256);
for (let index = 0, value = 1; index < 255; index++) { EXP[index] = EXP[index + 255] = value; LOG[value] = index; value = value << 1 ^ (value & 128 ? 0x11d : 0); }
const times = (a, b) => a && b ? EXP[LOG[a] + LOG[b]] : 0;

function correction(data, count) {
  let generator = [1];
  for (let index = 0; index < count; index++) { const next = [...generator, 0]; generator.forEach((value, at) => { next[at + 1] ^= times(value, EXP[index]); }); generator = next; }
  const rest = [...data, ...new Array(count).fill(0)];
  for (let index = 0; index < data.length; index++) { const lead = rest[index]; if (lead) generator.forEach((value, at) => { rest[index + at] ^= times(value, lead); }); }
  return rest.slice(data.length);
}
const MASKS = [(x, y) => (x + y) % 2 === 0, (x, y) => y % 2 === 0, x => x % 3 === 0, (x, y) => (x + y) % 3 === 0, (x, y) => (Math.floor(y / 2) + Math.floor(x / 3)) % 2 === 0, (x, y) => x * y % 2 + x * y % 3 === 0, (x, y) => (x * y % 2 + x * y % 3) % 2 === 0, (x, y) => ((x + y) % 2 + x * y % 3) % 2 === 0];
const check = (value, bits, polynomial) => { let rest = value << bits; for (let at = 31 - Math.clz32(rest); rest >= 1 << bits; at = 31 - Math.clz32(rest)) rest ^= polynomial << at - bits; return value << bits | rest; };

/** How hard a pattern is to read: long runs, blocks, false corners and uneven darkness. */
function penalty(cells) {
  const size = cells.length;
  let score = 0, dark = 0;
  for (const line of [...cells, ...cells.map((_, x) => cells.map(row => row[x]))]) {
    const text = line.map(Number).join('');
    for (const run of text.match(/0{5,}|1{5,}/g) ?? []) score += run.length - 2;
    for (let at = 0; at + 11 <= size; at++) if (['10111010000', '00001011101'].includes(text.slice(at, at + 11))) score += 40;
  }
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) { if (cells[y][x]) dark++; if (x && y && cells[y][x] === cells[y - 1][x] && cells[y][x] === cells[y][x - 1] && cells[y][x] === cells[y - 1][x - 1]) score += 3; }
  return score + Math.floor(Math.abs(dark * 20 / (size * size) - 10)) * 10;
}

/** @returns {boolean[][]} Rows of dark cells, without the margin. */
export function qr(text) {
  const bytes = new TextEncoder().encode(text);
  const version = BLOCKS.findIndex(([, ...groups], index) => groups.reduce((sum, [blocks, size]) => sum + blocks * size, 0) >= bytes.length + (index < 9 ? 2 : 3)) + 1;
  if (!version) throw new RangeError('The text is too long for a QR code');
  const [extra, ...groups] = BLOCKS[version - 1], capacity = groups.reduce((sum, [blocks, size]) => sum + blocks * size, 0);
  const bits = [], push = (value, length) => { for (let at = length - 1; at >= 0; at--) bits.push(value >> at & 1); };
  push(4, 4); push(bytes.length, version < 10 ? 8 : 16); bytes.forEach(byte => push(byte, 8)); push(0, Math.min(4, capacity * 8 - bits.length));
  while (bits.length % 8) bits.push(0);
  const data = [];
  for (let at = 0; at < bits.length; at += 8) data.push(parseInt(bits.slice(at, at + 8).join(''), 2));
  for (let pad = 0xec; data.length < capacity; pad ^= 0xec ^ 0x11) data.push(pad);
  const parts = [];
  let from = 0;
  for (const [blocks, size] of groups) for (let block = 0; block < blocks; block++) { parts.push(data.slice(from, from + size)); from += size; }
  const repairs = parts.map(part => correction(part, extra)), stream = [];
  const longest = Math.max(...parts.map(part => part.length));
  for (let at = 0; at < longest; at++) for (const part of parts) if (at < part.length) stream.push(part[at]);
  for (let at = 0; at < extra; at++) for (const repair of repairs) stream.push(repair[at]);

  const size = version * 4 + 17, cells = Array.from({ length: size }, () => new Array(size).fill(false)), fixed = Array.from({ length: size }, () => new Array(size).fill(false));
  const set = (x, y, dark) => { if (x >= 0 && y >= 0 && x < size && y < size) { cells[y][x] = Boolean(dark); fixed[y][x] = true; } };
  for (let at = 0; at < size; at++) { set(at, 6, at % 2 === 0); set(6, at, at % 2 === 0); }
  for (const [cx, cy] of [[3, 3], [size - 4, 3], [3, size - 4]]) for (let dy = -4; dy <= 4; dy++) for (let dx = -4; dx <= 4; dx++) { const ring = Math.max(Math.abs(dx), Math.abs(dy)); set(cx + dx, cy + dy, ring !== 2 && ring !== 4); }
  const centers = ALIGN[version - 1], last = centers.length - 1;
  centers.forEach((cx, i) => centers.forEach((cy, j) => { if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) return; for (let dy = -2; dy <= 2; dy++) for (let dx = -2; dx <= 2; dx++) set(cx + dx, cy + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1); }));
  if (version >= 7) { const info = check(version, 12, 0x1f25); for (let at = 0; at < 18; at++) { const a = size - 11 + at % 3, b = Math.floor(at / 3); set(a, b, info >> at & 1); set(b, a, info >> at & 1); } }
  const format = mask => {
    const info = check(mask, 10, 0x537) ^ 0x5412, bit = at => info >> at & 1; // Level M is 00.
    for (let at = 0; at <= 5; at++) set(8, at, bit(at));
    set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8));
    for (let at = 9; at < 15; at++) set(14 - at, 8, bit(at));
    for (let at = 0; at < 8; at++) set(size - 1 - at, 8, bit(at));
    for (let at = 8; at < 15; at++) set(8, size - 15 + at, bit(at));
    set(8, size - 8, true);
  };
  format(0);
  let index = 0;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let step = 0; step < size; step++) for (let side = 0; side < 2; side++) {
      const x = right - side, y = (right + 1 & 2) === 0 ? size - 1 - step : step;
      if (!fixed[y][x] && index < stream.length * 8) { cells[y][x] = Boolean(stream[index >> 3] >> 7 - (index & 7) & 1); index++; }
    }
  }
  const flip = mask => { for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) if (!fixed[y][x] && MASKS[mask](x, y)) cells[y][x] = !cells[y][x]; };
  let best = 0, lowest = Infinity;
  for (let mask = 0; mask < 8; mask++) { flip(mask); format(mask); const score = penalty(cells); if (score < lowest) { lowest = score; best = mask; } flip(mask); }
  flip(best); format(best);
  return cells;
}
/** One path with every dark cell. */
export const qrPath = cells => cells.map((row, y) => row.map((dark, x) => dark ? `M${x} ${y}h1v1h-1z` : '').join('')).join('');
