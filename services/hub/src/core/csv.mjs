/** Spreadsheets run cells that start like a formula, so those get a leading quote. */
export function csvLine(values) {
  return `${values.map(value => {
    let text = value === null || value === undefined ? '' : typeof value === 'object' ? JSON.stringify(value) : String(value);
    if (typeof value !== 'number' && /^[=+\-@\t\r]/.test(text)) text = `'${text}`;
    return /[",\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
  }).join(',')}\r\n`;
}

/** Sends a long file in pieces, waiting for the client to read them. `pages` yields strings. */
export async function sendFile(ctx, name, type, pages) {
  const { response } = ctx;
  response.writeHead(200, { 'Content-Type': type, 'Content-Disposition': `attachment; filename="${name}"` });
  for await (const text of pages) {
    if (response.destroyed) return;
    if (!response.write(text)) await new Promise(resolve => { response.once('drain', resolve).once('close', resolve); });
  }
  response.end();
}
