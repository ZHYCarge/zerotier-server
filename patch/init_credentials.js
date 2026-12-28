const fs = require('fs');
const path = require('path');
const argon2 = require('/app/ztncui/src/node_modules/argon2');

const input = '/app/config/admin_credentials';
const output = '/app/ztncui/src/etc/passwd';

async function main() {
  if (!fs.existsSync(input)) {
    if (!fs.existsSync(output)) {
      throw new Error('Missing admin credentials. Run deploy.sh to create an administrator.');
    }
    return;
  }

  const lines = fs.readFileSync(input, 'utf8').split('\n');
  if (lines.length < 2) throw new Error('Invalid admin credentials file.');
  const username = lines[0].replace(/\r$/, '');
  const password = lines[1].replace(/\r$/, '');
  if (!/^[A-Za-z0-9_.-]{1,64}$/.test(username) ||
      ['__proto__', 'constructor', 'prototype'].includes(username)) {
    throw new Error('Username must be 1-64 letters, digits, dots, underscores or hyphens.');
  }
  if (password.length < 10 || password.length > 160 || /[\r\n]/.test(password)) {
    throw new Error('Password must contain 10-160 characters without line breaks.');
  }
  if (lines.slice(2).some(line => line.trim() !== '')) {
    throw new Error('Invalid admin credentials file.');
  }

  const hash = await argon2.hash(password);
  const users = { [username]: { name: username, pass_set: true, hash } };
  const temporary = path.join(path.dirname(output), '.passwd.tmp');
  fs.writeFileSync(temporary, JSON.stringify(users), { mode: 0o600 });
  fs.chmodSync(temporary, 0o600);
  fs.renameSync(temporary, output);
  fs.unlinkSync(input);
  console.log(`Administrator ${username} configured.`);
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
