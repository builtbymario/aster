import { createHmac, createPrivateKey, createPublicKey, generateKeyPairSync, randomBytes, sign } from 'node:crypto';

/** Keys the Hub creates on first start and keeps for its whole life, sealed with the master key. */
export function createSecrets(db, vault) {
  function load(name, create) {
    const context = `secret:${name}`;
    const row = db.get('SELECT sealed FROM secrets WHERE name = ?', name);
    if (row) return vault.openBytes(row.sealed, context);
    const value = create();
    db.run('INSERT INTO secrets(name, sealed) VALUES(?, ?)', name, vault.seal(value, context));
    return value;
  }
  const auditKey = load('audit', () => randomBytes(32));
  const codeKey = load('codes', () => randomBytes(32));
  const signingKey = createPrivateKey({ key: load('policy', () => generateKeyPairSync('ed25519').privateKey.export({ format: 'der', type: 'pkcs8' })), format: 'der', type: 'pkcs8' });
  return {
    auditMAC: (previous, text) => createHmac('sha256', auditKey).update(previous).update('\n').update(text).digest('base64url'),
    /** Short codes people type are guessable offline without this key. */
    hashCode: code => createHmac('sha256', codeKey).update(code).digest('base64url'),
    signPolicy: text => sign(null, Buffer.from(text, 'utf8'), signingKey).toString('base64'),
    /** The raw 32 bytes, as CryptoKit expects them. */
    policyKey: Buffer.from(createPublicKey(signingKey).export({ format: 'jwk' }).x, 'base64url').toString('base64'),
  };
}

/** Every column sealed with the master key: `[table, column, key column, context prefix]`. */
const SEALED = [
  ['secrets', 'sealed', 'name', 'secret:'], ['connections', 'key', 'id', 'connection:'], ['users', 'totp', 'id', 'totp:'],
  ['links', 'totp', 'hash', 'link:'], ['webhooks', 'secret', 'id', 'webhook:'],
];
/** Seals everything again with the current key. Returns how many secrets changed. */
export function rotateSecrets(db, vault) {
  let changed = 0;
  db.tx(() => {
    for (const [table, column, id, prefix] of SEALED) {
      for (const row of db.all(`SELECT ${id} AS id, ${column} AS sealed FROM ${table} WHERE ${column} IS NOT NULL`)) {
        if (vault.isCurrent(row.sealed)) continue;
        const context = prefix + row.id;
        db.run(`UPDATE ${table} SET ${column} = ? WHERE ${id} = ?`, vault.seal(vault.openBytes(row.sealed, context), context), row.id);
        changed++;
      }
    }
    const sso = db.get("SELECT value FROM settings WHERE key = 'sso'");
    const value = sso && JSON.parse(sso.value);
    if (value?.secret && !vault.isCurrent(value.secret)) {
      value.secret = vault.seal(vault.openBytes(value.secret, 'sso'), 'sso');
      db.run("UPDATE settings SET value = ? WHERE key = 'sso'", JSON.stringify(value));
      changed++;
    }
  });
  return changed;
}
