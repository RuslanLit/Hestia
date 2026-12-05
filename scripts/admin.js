'use strict';
// Which accounts are administrators (no limit on invite codes). Only from the
// server's shell; the running server sees changes at once.
//   node scripts/admin.js add NICKNAME | remove NICKNAME | list
const path = require('path');

const root = path.resolve(__dirname, '..');
process.chdir(root);
require('dotenv').config({ quiet: true });
const { createSQLiteStore } = require('../storage/sqlite_store');

const store = createSQLiteStore(process.env.DB_FILE || path.join(root, 'hestia.sqlite'));
const users = store.db.prepare('SELECT id, nickname FROM users').all();
const [command, nickname] = process.argv.slice(2);

if (command === 'list') {
  users.filter((user) => store.isAdmin(user.id)).forEach((user) => console.log(user.nickname));
} else if ((command === 'add' || command === 'remove') && nickname) {
  // Compared here: SQLite does not ignore case in Cyrillic names.
  const wanted = nickname.trim().toLowerCase();
  const user = users.find((item) => item.nickname.toLowerCase() === wanted);
  if (user) {
    store.setAdmin(user.id, command === 'add');
    console.log(`${user.nickname}: ${command === 'add' ? 'administrator' : 'not an administrator'}`);
  } else {
    console.log('no such account');
    process.exitCode = 1;
  }
} else {
  console.log('usage: node scripts/admin.js add NICKNAME | remove NICKNAME | list');
  process.exitCode = 1;
}
