import { readFileSync, readdirSync } from 'node:fs';

const root = new URL('../web/js/', import.meta.url);
const files = readdirSync(root, { recursive: true }).map(String).filter(name => name.endsWith('.js') && name !== 'english.js');
/** Every Spanish text the dashboard can show: the ones inside t('…') and the lists each module calls `spoken`. */
export async function spokenTexts() {
  const texts = new Set();
  for (const name of files) {
    const source = readFileSync(new URL(name, root), 'utf8');
    for (const [, text] of source.matchAll(/\bt\('((?:[^'\\]|\\.)*)'/g)) texts.add(text.replaceAll("\\'", "'"));
    // Conditional and listed texts: anything between quotes that reads like a sentence and reaches t().
    for (const [, body] of source.matchAll(/const (?:SECTIONS|steps|GROUPS|OUTCOMES|ACTORS|METHODS|FLAGS|LISTS|AUTONOMY|ACTIONS|FEATURES|ROLES) = ([\s\S]*?);\n/g)) for (const [, text] of body.matchAll(/'((?:[^'\\]|\\.)*)'/g)) if (/^\p{Lu}/u.test(text)) texts.add(text);
  }
  return texts;
}
