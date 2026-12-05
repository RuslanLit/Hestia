'use strict';
// The pre-push hook against a throw-away repository and a local bare remote.
const assert = require('assert');
const { execFileSync, spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const HOOKS = path.join(__dirname, '..', 'git-hooks');
// Assembled at run time, so that this file does not trip the hook.
const privateKey = `-----BEGIN ${'PRIVATE'} KEY-----`;

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'hestia-hook-'));
const work = path.join(tmp, 'work');
const git = (...args) => execFileSync('git', args, { cwd: work, encoding: 'utf8', stdio: 'pipe' });
const write = (name, text) => {
  fs.mkdirSync(path.dirname(path.join(work, name)), { recursive: true });
  fs.writeFileSync(path.join(work, name), text);
};
const commit = (name, text) => {
  write(name, text);
  git('add', '-f', name);
  git('commit', '-qm', `add ${name}`);
};
const push = (env = {}) => spawnSync('git', ['push', 'origin', 'HEAD:main'], {
  cwd: work, encoding: 'utf8', env: { ...process.env, ...env },
});

execFileSync('git', ['init', '-q', '--bare', path.join(tmp, 'remote.git')]);
execFileSync('git', ['init', '-q', work]);
git('config', 'user.email', 'test@example.com');
git('config', 'user.name', 'test');
// Installed the way the README says, into a clone, from another directory.
fs.cpSync(HOOKS, path.join(work, 'scripts', 'git-hooks'), { recursive: true });
execFileSync('sh', [path.join(work, 'scripts', 'git-hooks', 'install.sh')], { cwd: tmp, stdio: 'pipe' });
git('remote', 'add', 'origin', path.join(tmp, 'remote.git'));

let failed = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`ok   - ${name}`);
  } catch (error) {
    failed += 1;
    console.log(`FAIL - ${name}\n       ${error.message}`);
  }
}

commit('.env.example', 'ADMIN_TOKEN=<GENERATE_A_LONG_RANDOM_TOKEN>\n');
check('a clean commit with placeholders is pushed', () => {
  const result = push();
  assert.strictEqual(result.status, 0, result.stderr);
  assert.match(result.stderr, /no secrets found/);
});

const clean = git('rev-parse', 'HEAD').trim();
const remoteHead = () => execFileSync('git', ['rev-parse', 'main'], {
  cwd: path.join(tmp, 'remote.git'), encoding: 'utf8',
}).trim();
const blocked = (name, prepare, expected, env) => check(name, () => {
  git('reset', '-q', '--hard', clean);
  prepare();
  const result = push(env);
  assert.notStrictEqual(result.status, 0, 'push went through');
  assert.match(result.stderr, expected);
  assert.strictEqual(remoteHead(), clean, 'the remote changed');
});

blocked('.env', () => commit('.env', 'PORT=1\n'), /env file/);
blocked('Firebase key file', () => commit('secrets/fcm.json', '{}\n'), /Firebase/);
blocked('keystore', () => commit('release.jks', '\u0000\u0001binary'), /keystore/);
blocked('key.properties', () => commit('android/key.properties', 'a=b\n'), /key\.properties/);
blocked('private key in any file', () => commit('notes.txt', `${privateKey}\nabc\n`), /private key/);
blocked('keystore password', () => commit('build.txt', `${'storePassword'}=hunter2hunter2\n`), /keystore password/);
blocked('a secret removed by a later commit', () => {
  commit('.env', 'PORT=1\n');
  git('rm', '-q', '.env');
  git('commit', '-qm', 'remove');
}, /env file/);
blocked('a value from the local .env copied elsewhere', () => {
  write('.env', `${'ADMIN_TOKEN'}=q8Zr3nVb7Lk2Xw9e\n`);
  commit('doc.md', 'the token is q8Zr3nVb7Lk2Xw9e\n');
}, /local secret file/);
fs.rmSync(path.join(work, '.env'), { force: true });
blocked('a broken check blocks the push', () => {
  write('secrets/broken.json', 'not json');
  commit('fine.txt', 'nothing here\n');
}, /check itself failed/);
fs.rmSync(path.join(work, 'secrets'), { recursive: true, force: true });

fs.rmSync(tmp, { recursive: true, force: true });
console.log(failed === 0 ? '\nall passed' : `\n${failed} failed`);
process.exit(failed === 0 ? 0 : 1);
