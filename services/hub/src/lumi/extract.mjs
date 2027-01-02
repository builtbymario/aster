import { createHash } from 'node:crypto';

const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', ndash: '–', mdash: '—', hellip: '…', laquo: '«', raquo: '»', ldquo: '“', rdquo: '”', lsquo: '‘', rsquo: '’', euro: '€', copy: '©', aacute: 'á', eacute: 'é', iacute: 'í', oacute: 'ó', uacute: 'ú', ntilde: 'ñ', Aacute: 'Á', Eacute: 'É', Iacute: 'Í', Oacute: 'Ó', Uacute: 'Ú', Ntilde: 'Ñ', uuml: 'ü', iquest: '¿', iexcl: '¡' };
export const decodeEntities = text => text.replace(/&(?:#(\d{1,7})|#x([\da-f]{1,6})|(\w{2,8}));/gi, (whole, decimal, hex, name) => {
  if (name) return NAMED[name] ?? whole;
  const code = decimal ? Number(decimal) : parseInt(hex, 16);
  return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : ' ';
});
const squeeze = text => decodeEntities(text).replace(/[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2060-\u2069]+/g, ' ').replace(/\s+/g, ' ').trim();

const NAME = /[a-z][\w:.-]*/iy;
/** These hold no readable text; without their end, what follows belongs to them, as in a browser. */
const RAW = new Set(['script', 'style', 'noscript', 'template', 'iframe', 'svg', 'textarea']);
const SKIPPED = new Set(['nav', 'footer', 'form', 'select']);
const BLOCKS = new Set(['br', 'hr', 'p', 'div', 'li', 'ul', 'ol', 'tr', 'td', 'th', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'section', 'article', 'main', 'header', 'aside', 'table', 'blockquote', 'pre', 'dl', 'dt', 'dd', 'figure', 'body', 'head', 'title']);

/**
 * Splits markup into text and tags reading it once, from start to end. Anyone can write the pages
 * Lumi reads, and an expression that goes back and forth would let one of them stop the Hub.
 * @returns {Generator<{text: string} | {name: string, closes: boolean, source: string}>}
 */
function* pieces(markup, isPage) {
  const lower = isPage ? markup.replace(/[A-Z]+/g, letters => letters.toLowerCase()) : '', unclosed = new Set();
  const after = (needle, from) => { const at = markup.indexOf(needle, from); return at < 0 ? markup.length : at + needle.length; };
  for (let at = 0; at < markup.length;) {
    const start = markup.indexOf('<', at);
    if (start !== at) yield { text: markup.slice(at, start < 0 ? undefined : start) };
    if (start < 0) return;
    if (markup.startsWith('<!--', start)) { at = after('-->', start + 4); continue; }
    if (markup.startsWith('<![CDATA[', start)) { at = after(']]>', start + 9); yield { text: markup.slice(start + 9, at - 3) }; continue; }
    const closes = markup[start + 1] === '/';
    NAME.lastIndex = start + (closes ? 2 : 1);
    const name = NAME.exec(markup)?.[0].toLowerCase();
    if (!name && !/[!?/]/.test(markup[start + 1] ?? '')) { yield { text: '<' }; at = start + 1; continue; }
    at = after('>', start);
    if (!name) continue;
    if (isPage && !closes && (RAW.has(name) || SKIPPED.has(name)) && !unclosed.has(name)) {
      const end = lower.indexOf(`</${name}`, at);
      if (end >= 0) { at = after('>', end); yield { text: ' ' }; continue; }
      if (RAW.has(name)) return;
      unclosed.add(name);
    }
    yield { name, closes, source: markup.slice(start, Math.min(at, start + 4000)) };
  }
}

/** Visible text of a page, one block per line, without menus, scripts or footers. */
export function readPage(html) {
  const all = [], main = [];
  let title = '', inTitle = false, depth = 0, line = [];
  const flush = () => { const text = squeeze(line.join('')); line = []; if (text.length > 2) { all.push(text); if (depth > 0) main.push(text); } };
  for (const piece of pieces(html, true)) {
    if (piece.text !== undefined) { if (inTitle) title ||= squeeze(piece.text).slice(0, 300); else line.push(piece.text); continue; }
    if (!BLOCKS.has(piece.name)) { line.push(' '); continue; }
    flush();
    if (piece.name === 'title') inTitle = !piece.closes;
    if (piece.name === 'main' || piece.name === 'article') depth = Math.max(0, depth + (piece.closes ? -1 : 1));
  }
  flush();
  return { title, lines: [...new Set(main.length ? main : all)] };
}

/** Which part of an entry each tag fills; the first one that comes wins inside each part. */
const FIELDS = { title: 'title', link: 'link', guid: 'key', id: 'key', description: 'summary', summary: 'summary', content: 'summary', 'content:encoded': 'summary' };
/** RSS 2.0, RSS 1.0 and Atom entries. Tolerant: feeds in the wild are rarely valid XML. */
export function readFeed(xml) {
  const items = [];
  let title = '', entry = null, open = null, text = [];
  const plain = () => { const content = readPage(decodeEntities(text.join(''))).lines.join(' '); text = []; return content; };
  for (const piece of pieces(xml, false)) {
    if (piece.text !== undefined) { if (open) text.push(piece.text); continue; }
    const { name, closes, source } = piece;
    if (open) {
      if (name === open && closes) {
        const field = FIELDS[name], value = field === 'key' || field === 'link' ? squeeze(text.join('')) : plain();
        if (entry) entry[field] ||= value; else title ||= value;
        open = null; text = [];
      } else text.push(' ');
    } else if (name === 'item' || name === 'entry') {
      if (!closes) entry = { key: '', title: '', link: '', summary: '' };
      else if (entry) {
        const key = entry.key || entry.link || entry.title;
        if (key) items.push({ ...entry, key, summary: entry.summary.slice(0, 600) });
        entry = null;
        if (items.length >= 200) break;
      }
    } else if (!closes && name === 'link' && entry && /\bhref\s*=/i.test(source)) {
      if (!/\brel\s*=\s*["'](?!alternate)/i.test(source)) entry.link ||= squeeze(/\bhref\s*=\s*["']([^"']+)/i.exec(source)?.[1] ?? '');
    } else if (!closes && !source.endsWith('/>') && Object.hasOwn(FIELDS, name) && (entry || name === 'title')) open = name;
  }
  return { title, items };
}
export const looksLikeFeed = (type, text) => /[/+]xml/i.test(type) && !/xhtml/i.test(type) || /^\s*(?:<\?xml[^>]*>\s*)?(?:<!--[\s\S]{0,2000}?-->\s*)*<(?:rss|feed|rdf:RDF)[\s>]/i.test(text.slice(0, 4000));
export const mark = text => createHash('sha256').update(text).digest('base64url').slice(0, 12);
