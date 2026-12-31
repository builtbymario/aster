import { createHash } from 'node:crypto';

const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', ndash: '–', mdash: '—', hellip: '…', laquo: '«', raquo: '»', ldquo: '“', rdquo: '”', lsquo: '‘', rsquo: '’', euro: '€', copy: '©', aacute: 'á', eacute: 'é', iacute: 'í', oacute: 'ó', uacute: 'ú', ntilde: 'ñ', Aacute: 'Á', Eacute: 'É', Iacute: 'Í', Oacute: 'Ó', Uacute: 'Ú', Ntilde: 'Ñ', uuml: 'ü', iquest: '¿', iexcl: '¡' };
export const decodeEntities = text => text.replace(/&(?:#(\d{1,7})|#x([\da-f]{1,6})|(\w{2,8}));/gi, (whole, decimal, hex, name) => {
  if (name) return NAMED[name] ?? whole;
  const code = decimal ? Number(decimal) : parseInt(hex, 16);
  return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : ' ';
});
const squeeze = text => decodeEntities(text).replace(/[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2060-\u2069]+/g, ' ').replace(/\s+/g, ' ').trim();

/** Removes `<name …>…</name>` blocks in one pass; an unclosed one hides the rest, as in a browser. */
function dropBlocks(html, names) {
  const open = new RegExp(`<(${names.join('|')})(?=[\\s/>])`, 'gi');
  let out = '', from = 0;
  for (let match; (match = open.exec(html));) {
    out += html.slice(from, match.index);
    const close = new RegExp(`</${match[1]}\\s*>`, 'gi');
    close.lastIndex = open.lastIndex;
    const end = close.exec(html);
    if (!end) return out;
    from = open.lastIndex = close.lastIndex;
  }
  return out + html.slice(from);
}

/** Visible text of a page, one block per line, without menus, scripts or footers. */
export function readPage(html) {
  const title = squeeze(/<title[^>]*>([\s\S]{0,500}?)<\/title/i.exec(html)?.[1] ?? '');
  let body = dropBlocks(html.replace(/<!--[\s\S]*?(?:-->|$)/g, ' '), ['script', 'style', 'noscript', 'template', 'svg', 'iframe', 'head', 'nav', 'footer', 'form', 'select']);
  body = /<(main|article)[\s>][\s\S]*<\/\1\s*>/i.exec(body)?.[0] ?? body;
  const lines = body.replace(/<(?:br|hr|\/?(?:p|div|li|ul|ol|tr|td|th|h[1-6]|section|article|main|header|aside|table|blockquote|pre|dl|dt|dd|figure))(?=[\s/>])[^>]*>/gi, '\n').replace(/<[^>]*>/g, ' ').split('\n').map(squeeze).filter(line => line.length > 2);
  return { title, lines: [...new Set(lines)] };
}

/** RSS 2.0, RSS 1.0 and Atom entries. Tolerant: feeds in the wild are rarely valid XML. */
export function readFeed(xml) {
  const field = (entry, ...names) => {
    for (const name of names) {
      const found = new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}\\s*>`, 'i').exec(entry)?.[1];
      if (found !== undefined) return squeeze(decodeEntities(found.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')).replace(/<[^>]*>/g, ' '));
    }
    return '';
  };
  const entries = xml.match(/<(item|entry)(?=[\s>])[\s\S]*?<\/\1\s*>/gi) ?? [];
  const head = entries.length ? xml.slice(0, xml.indexOf(entries[0])) : xml;
  return {
    title: field(head, 'title'),
    items: entries.slice(0, 200).map(entry => {
      const link = /<link[^>]*\bhref\s*=\s*["']([^"']+)["']/i.exec(entry.replace(/<link[^>]*rel\s*=\s*["'](?!alternate)[^"']*["'][^>]*>/gi, ''))?.[1] ?? field(entry, 'link');
      const title = field(entry, 'title');
      return { key: field(entry, 'guid', 'id') || link || title, title, link: decodeEntities(link).trim(), summary: field(entry, 'description', 'summary', 'content:encoded', 'content').slice(0, 600) };
    }).filter(item => item.key),
  };
}
export const looksLikeFeed = (type, text) => /[/+]xml/i.test(type) && !/xhtml/i.test(type) || /^\s*(?:<\?xml[^>]*>\s*)?(?:<!--[\s\S]{0,2000}?-->\s*)*<(?:rss|feed|rdf:RDF)[\s>]/i.test(text.slice(0, 4000));
export const mark = text => createHash('sha256').update(text).digest('base64url').slice(0, 12);
