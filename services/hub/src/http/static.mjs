import { createHash } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { extname } from 'node:path';

const TYPES = { html: 'text/html; charset=utf-8', css: 'text/css; charset=utf-8', js: 'text/javascript; charset=utf-8', svg: 'image/svg+xml' };
const POLICY = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/** The dashboard's files, read once at start: a fixed list, so no path from a request reaches the disk. */
export function createStatic(directory) {
  const files = new Map();
  for (const name of readdirSync(directory, { recursive: true })) {
    const type = TYPES[extname(String(name)).slice(1)];
    if (!type) continue;
    const body = readFileSync(new URL(String(name).replaceAll('\\', '/'), directory));
    files.set(`/${String(name).replaceAll('\\', '/')}`, { body, type, tag: `"${createHash('sha256').update(body).digest('base64url').slice(0, 22)}"` });
  }
  files.set('/', files.get('/index.html'));
  return (request, response, path) => {
    const file = files.get(path);
    if (!file || !['GET', 'HEAD'].includes(request.method)) return false;
    response.setHeader('Content-Security-Policy', POLICY);
    response.setHeader('Cache-Control', 'no-cache');
    response.setHeader('ETag', file.tag);
    if (request.headers['if-none-match'] === file.tag) { response.writeHead(304).end(); return true; }
    response.writeHead(200, { 'Content-Type': file.type, 'Content-Length': file.body.length });
    response.end(request.method === 'HEAD' ? undefined : file.body);
    return true;
  };
}
