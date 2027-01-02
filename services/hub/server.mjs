#!/usr/bin/env node
import { randomBytes } from 'node:crypto';
import http from 'node:http';
import { resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { ConfigError, readConfig } from './src/core/config.mjs';
import { rotateSecrets } from './src/core/secrets.mjs';
import { createHub, version } from './src/hub.mjs';

const HELP = `Aster Hub ${version}

node server.mjs                                  Start the Hub
node server.mjs --generate-key                   Print a new master key
node server.mjs --setup --email E --name N       Create the owner, or recover access; prints a one-time link
node server.mjs --backup FILE                    Copy the database while the Hub keeps running
node server.mjs --rotate-key                     Seal every secret again with the current master key
node server.mjs --verify-audit                   Check the whole audit chain
node server.mjs --health                         Exit with 0 when the Hub on this machine is ready

Configuration comes from the environment; see .env.example.`;

const { values } = parseArgs({ options: {
  help: { type: 'boolean' }, version: { type: 'boolean' }, 'generate-key': { type: 'boolean' }, setup: { type: 'boolean' }, email: { type: 'string' }, name: { type: 'string' }, company: { type: 'string' },
  backup: { type: 'string' }, 'rotate-key': { type: 'boolean' }, 'verify-audit': { type: 'boolean' }, health: { type: 'boolean' },
} });
const say = text => process.stdout.write(`${text}\n`);

/** Runs one maintenance task on the database without opening the port. */
async function offline(work) {
  const hub = createHub({ ...readConfig(), logLevel: 'warn' });
  try { return await work(hub); } finally { hub.network.close(); hub.db.close(); }
}

function setup(hub) {
  const email = values.email?.trim().toLowerCase(), owner = email && hub.directory.byEmail(email);
  if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new ConfigError('Say who owns the Hub: --setup --email you@company.com --name "Your name"');
  if (owner && owner.role !== 'owner') throw new ConfigError(`${email} already exists with the role ${owner.role}. Use an owner’s email.`);
  const user = owner ?? hub.directory.create({ name: values.name?.trim() || email.split('@')[0], email, role: 'owner' });
  if (values.company) hub.settings.set({ name: values.company.trim().slice(0, 80) });
  const { url, expires } = hub.identity.newAccountLink(user);
  say(`Open this link to choose your password. It works once and expires on ${expires}:\n\n${url}\n`);
}

function health() {
  const { host, port } = readConfig();
  return new Promise(done => {
    http.get({ host: ['0.0.0.0', '::'].includes(host) ? '127.0.0.1' : host, port, path: '/readyz', timeout: 3000 }, response => { response.resume(); done(response.statusCode === 200 ? 0 : 1); })
      .on('error', () => done(1)).on('timeout', function () { this.destroy(); });
  });
}

async function serve() {
  const hub = createHub(readConfig());
  await hub.start();
  let stopping = false;
  const stop = async signal => {
    if (stopping) process.exit(1);
    stopping = true;
    hub.log.info('Stopping', { signal });
    await hub.stop();
    process.exit(0);
  };
  process.on('SIGTERM', stop).on('SIGINT', stop);
}

try {
  if (values.help) say(HELP);
  else if (values.version) say(version);
  else if (values['generate-key']) say(randomBytes(32).toString('base64'));
  else if (values.setup) await offline(setup);
  else if (values.backup) await offline(async hub => { await hub.db.backup(resolve(values.backup)); say(`Saved in ${resolve(values.backup)}. Its secrets open only with the same master key.`); });
  else if (values['rotate-key']) await offline(hub => say(`${rotateSecrets(hub.db, hub.vault)} secrets now use the key ${hub.vault.keyID}. HUB_MASTER_KEY_PREVIOUS is no longer needed.`));
  else if (values['verify-audit']) await offline(async hub => {
    const result = await hub.audit.verify();
    say(result.valid ? `The chain is intact: ${result.checked} entries.` : `The chain is broken at entry ${result.broken}. ${result.checked} entries before it are intact.`);
    process.exitCode = result.valid ? 0 : 2;
  });
  else if (values.health) process.exitCode = await health();
  else await serve();
} catch (error) {
  process.stderr.write(`${error instanceof ConfigError || error.code === 'EADDRINUSE' ? error.message : error.stack}\n`);
  process.exitCode = 1;
}
