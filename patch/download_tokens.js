const crypto = require('crypto');
const fs = require('fs');

const database = '/app/config/file_server.tokens.json';
const maxHours = 24 * 30;

function loadTokens() {
  if (!fs.existsSync(database)) return [];
  const entries = JSON.parse(fs.readFileSync(database, 'utf8'));
  if (!Array.isArray(entries) || !entries.every(entry =>
    entry && /^[0-9a-f]{16}$/.test(entry.id) &&
    /^[0-9a-f]{64}$/.test(entry.hash) &&
    Number.isSafeInteger(entry.expiresAt) &&
    typeof entry.label === 'string')) {
    throw new Error('Invalid download token database');
  }
  return entries;
}

function saveTokens(entries) {
  const temporary = `${database}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(temporary, JSON.stringify(entries), { mode: 0o600, flag: 'wx' });
    fs.chmodSync(temporary, 0o600);
    fs.renameSync(temporary, database);
  } finally {
    if (fs.existsSync(temporary)) fs.unlinkSync(temporary);
  }
}

function tokenHash(token) {
  return crypto.createHash('sha256').update(token).digest('hex');
}

function authorized(header) {
  const match = typeof header === 'string' &&
    /^Bearer ([0-9a-f]{16})\.([0-9a-f]{64})$/i.exec(header);
  if (!match) return false;
  const id = match[1].toLowerCase();
  const suppliedHash = Buffer.from(tokenHash(`${id}.${match[2].toLowerCase()}`), 'hex');
  const now = Date.now();
  const entry = loadTokens().find(item => item.id === id && item.expiresAt > now);
  return Boolean(entry) && crypto.timingSafeEqual(suppliedHash, Buffer.from(entry.hash, 'hex'));
}

function parseHours(value) {
  const hours = Number(value === undefined ? 24 : value);
  if (!Number.isSafeInteger(hours) || hours < 1 || hours > maxHours) {
    throw new Error(`Validity must be 1-${maxHours} whole hours`);
  }
  return hours;
}

function issue(entries, label, hours) {
  if (!/^[A-Za-z0-9_.-]{1,64}$/.test(label)) {
    throw new Error('Label must be 1-64 letters, digits, dots, underscores or hyphens');
  }
  let id;
  do { id = crypto.randomBytes(8).toString('hex'); }
  while (entries.some(entry => entry.id === id));
  const token = `${id}.${crypto.randomBytes(32).toString('hex')}`;
  const expiresAt = Date.now() + hours * 60 * 60 * 1000;
  entries.push({ id, label, hash: tokenHash(token), createdAt: Date.now(), expiresAt });
  saveTokens(entries);
  console.log(`ID: ${id}`);
  console.log(`Expires: ${new Date(expiresAt).toISOString()}`);
  console.log(`Token: ${token}`);
}

function main() {
  const [command, argument, duration] = process.argv.slice(2);
  const entries = loadTokens();
  if (command === 'list') {
    for (const entry of entries) {
      console.log(`${entry.id}\t${entry.label}\t${new Date(entry.expiresAt).toISOString()}\t${entry.expiresAt > Date.now() ? 'active' : 'expired'}`);
    }
  } else if (command === 'create') {
    issue(entries.filter(entry => entry.expiresAt > Date.now()), argument || 'personal', parseHours(duration));
  } else if (command === 'revoke') {
    if (!/^[0-9a-f]{16}$/i.test(argument || '')) throw new Error('Specify a token ID');
    const remaining = entries.filter(entry => entry.id !== argument.toLowerCase());
    if (remaining.length === entries.length) throw new Error('Token ID not found');
    saveTokens(remaining);
    console.log(`Revoked: ${argument.toLowerCase()}`);
  } else if (command === 'rotate') {
    if (!/^[0-9a-f]{16}$/i.test(argument || '')) throw new Error('Specify a token ID');
    const old = entries.find(entry => entry.id === argument.toLowerCase());
    if (!old) throw new Error('Token ID not found');
    const remaining = entries.filter(entry => entry.id !== old.id && entry.expiresAt > Date.now());
    issue(remaining, old.label, parseHours(duration));
    console.log(`Replaced: ${old.id}`);
  } else {
    throw new Error('Usage: download_tokens.js create [label] [hours] | list | revoke <id> | rotate <id> [hours]');
  }
}

if (require.main === module) {
  try { main(); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}

module.exports = { authorized, loadTokens };
