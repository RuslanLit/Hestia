'use strict';
// One-time invite codes (valid 3 days) in the server database. The running
// server sees changes at once.
//   node scripts/invite.js new | list | del CODE
const path = require('path');

const root = path.resolve(__dirname, '..');
process.chdir(root);
require('dotenv').config({ quiet: true });
const { createSQLiteStore } = require('../storage/sqlite_store');

const store = createSQLiteStore(process.env.DB_FILE || path.join(root, 'hestia.sqlite'));
const show = ({ code, expiresAt }) =>
  `${code.slice(0, 4)}-${code.slice(4)}  valid until ${new Date(expiresAt).toLocaleString('sv')}`;
const [command, code] = process.argv.slice(2);

if (command === 'new') {
  console.log(show(store.createInvite()));
} else if (command === 'list') {
  store.listInvites().forEach((invite) => console.log(show(invite)));
} else if (command === 'del' && code) {
  const deleted = store.deleteInvite(code);
  console.log(deleted ? 'deleted' : 'no such unused code');
  process.exitCode = deleted ? 0 : 1;
} else {
  console.log('usage: node scripts/invite.js new | list | del CODE');
  process.exitCode = 1;
}
