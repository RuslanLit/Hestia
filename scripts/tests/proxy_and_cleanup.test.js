'use strict';
// Starts the real server.js on a throw-away database and blob folders and checks
// the HOST bind address, the trusted X-Forwarded-For handling, attachment
// cleanup and that bad input or a failed upload does not stop the process.
//
//   node scripts/tests/proxy_and_cleanup.test.js
const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');
const { spawn, execFileSync } = require('child_process');
const Database = require('better-sqlite3');
const WebSocket = require('ws');

const ROOT = path.resolve(__dirname, '..', '..');
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const lanAddress = Object.values(os.networkInterfaces()).flat()
  .find((item) => item && item.family === 'IPv4' && !item.internal)?.address;

async function startServer(extraEnv) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'hestia-proxy-test-'));
  const port = 39500 + Math.floor(Math.random() * 400);
  const env = {
    PATH: process.env.PATH,
    PORT: String(port),
    HOST: '',
    DB_FILE: path.join(tmp, 'test.sqlite'),
    QUEUE_BLOB_DIR: path.join(tmp, 'queue_blobs'),
    ATTACHMENT_BLOB_DIR: path.join(tmp, 'attachment_blobs'),
    REGISTRATION_ENABLED: 'true',
    INVITE_ONLY: 'false',
    FIREBASE_SERVICE_ACCOUNT_JSON: '',
    GOOGLE_APPLICATION_CREDENTIALS: '',
    ...extraEnv,
  };
  const child = spawn(process.execPath, ['server.js'], { cwd: ROOT, env, stdio: ['ignore', 'pipe', 'pipe'] });
  const state = { port, tmp, log: '', child, exited: false };
  child.stdout.on('data', (chunk) => { state.log += chunk; });
  child.stderr.on('data', (chunk) => { state.log += chunk; });
  child.on('exit', () => { state.exited = true; });
  for (let i = 0; i < 100 && !state.log.includes('listening'); i += 1) await sleep(100);
  assert.ok(state.log.includes('listening'), `server did not start:\n${state.log}`);
  return state;
}

function open(server, forwardedFor, host = '127.0.0.1') {
  const headers = forwardedFor ? { 'X-Forwarded-For': forwardedFor } : {};
  const ws = new WebSocket(`ws://${host}:${server.port}/ws`, { headers });
  const client = { ws, received: [] };
  ws.on('message', (raw) => client.received.push(JSON.parse(raw)));
  return new Promise((resolve, reject) => {
    ws.once('open', () => resolve(client));
    ws.once('error', reject);
  });
}

async function waitFor(client, predicate, label) {
  for (let i = 0; i < 120; i += 1) {
    const found = client.received.find(predicate);
    if (found) return found;
    await sleep(25);
  }
  throw new Error(`timed out waiting for ${label}`);
}

let userCounter = 0;
async function register(server, forwardedFor, host) {
  userCounter += 1;
  const client = await open(server, forwardedFor, host);
  client.ws.send(JSON.stringify({
    type: 'register',
    nickname: `user${userCounter}x${Date.now() % 100000}`,
    password: 'secret-password',
    publicKey: crypto.createECDH('prime256v1').generateKeys('base64'),
    deviceId: crypto.randomUUID(),
    deviceName: 'test',
    platform: 'android',
  }));
  const reply = await waitFor(client, (m) => m.type === 'auth_ok' || m.type === 'error', 'register reply');
  return { client, ok: reply.type === 'auth_ok', userId: reply.userId, authToken: reply.authToken };
}

async function contacts(a, b) {
  a.client.ws.send(JSON.stringify({ type: 'send_contact_request', toUserId: b.userId }));
  const request = await waitFor(b.client, (m) => m.type === 'contact_request', 'contact_request');
  b.client.ws.send(JSON.stringify({ type: 'accept_contact_request', id: request.request.id }));
  await waitFor(a.client, (m) => m.type === 'contacts' && m.contacts?.length, 'contacts');
}

function uploadRequest(server, from, to, body) {
  const query = new URLSearchParams({
    toUserId: to.userId, messageId: crypto.randomUUID(), originalName: 'note.txt',
    extension: 'txt', originalKind: 'document', originalSizeBytes: String(body.length),
  });
  let request;
  const done = new Promise((resolve) => {
    request = http.request({
      host: '127.0.0.1', port: server.port, method: 'POST', path: `/api/upload_blob?${query}`,
      headers: { 'x-user-id': from.userId, 'x-auth-token': from.authToken, 'content-length': body.length },
    }, (response) => {
      let text = '';
      response.on('data', (chunk) => { text += chunk; });
      response.on('end', () => resolve({ status: response.statusCode, body: text }));
    });
    request.on('error', (error) => resolve({ status: 0, body: error.message }));
  });
  return { request, done };
}

const blobBody = () => Buffer.from(`HESTIA_FILE_V2:${'A'.repeat(4000)}`);
const blobFiles = (server) => {
  const dir = path.join(server.tmp, 'attachment_blobs');
  return fs.existsSync(dir) ? fs.readdirSync(dir) : [];
};

const tests = [];
const test = (name, fn) => tests.push({ name, fn });

test('HOST=127.0.0.1: reachable on loopback only', async () => {
  const server = await startServer({ HOST: '127.0.0.1' });
  try {
    (await open(server)).ws.close();
    if (lanAddress) await assert.rejects(open(server, null, lanAddress), /ECONNREFUSED/);
  } finally { server.child.kill(); }
});

test('empty HOST: still reachable on the LAN address (old behaviour)', async () => {
  const server = await startServer({});
  try { if (lanAddress) (await open(server, null, lanAddress)).ws.close(); } finally { server.child.kill(); }
});

test('behind the proxy each client address has its own registration limit', async () => {
  const server = await startServer({ HOST: '127.0.0.1' });
  try {
    for (let i = 0; i < 5; i += 1) assert.ok((await register(server, '203.0.113.1')).ok, `registration ${i + 1}`);
    assert.ok(!(await register(server, '203.0.113.1')).ok, '6th from the same address is refused');
    assert.ok((await register(server, '203.0.113.2')).ok, 'another address is not affected');
  } finally { server.child.kill(); }
});

test('a forged first X-Forwarded-For entry does not reset the limit', async () => {
  const server = await startServer({ HOST: '127.0.0.1' });
  try {
    for (let i = 0; i < 5; i += 1) assert.ok((await register(server, `198.51.100.${i}, 203.0.113.9`)).ok);
    assert.ok(!(await register(server, '198.51.100.200, 203.0.113.9')).ok);
  } finally { server.child.kill(); }
});

test('X-Forwarded-For from a peer that is not 127.0.0.1 is ignored', async () => {
  if (!lanAddress) return;
  const server = await startServer({});
  try {
    for (let i = 0; i < 5; i += 1) assert.ok((await register(server, `203.0.113.${i}`, lanAddress)).ok);
    assert.ok(!(await register(server, '203.0.113.200', lanAddress)).ok);
  } finally { server.child.kill(); }
});

test('an unclaimed attachment is deleted after OFFLINE_TTL_MS', async () => {
  const server = await startServer({ OFFLINE_TTL_MS: '1500', QUEUE_CLEANUP_INTERVAL_MS: '400' });
  try {
    const a = await register(server, '203.0.113.11');
    const b = await register(server, '203.0.113.12');
    await contacts(a, b);
    const body = blobBody();
    const upload = uploadRequest(server, a, b, body);
    upload.request.end(body);
    const result = await upload.done;
    assert.strictEqual(result.status, 200, result.body);
    assert.strictEqual(blobFiles(server).length, 1);
    await sleep(2600);
    assert.deepStrictEqual(blobFiles(server), []);
  } finally { server.child.kill(); }
});

test('cleanup that runs during a slow upload does not break it', async () => {
  const server = await startServer({ QUEUE_CLEANUP_INTERVAL_MS: '400' });
  try {
    const a = await register(server, '203.0.113.21');
    const b = await register(server, '203.0.113.22');
    await contacts(a, b);
    const body = blobBody();
    const upload = uploadRequest(server, a, b, body);
    upload.request.write(body.subarray(0, 1000));
    await sleep(1200); // the cleanup runs at least twice meanwhile
    const filesDuringUpload = blobFiles(server);
    upload.request.end(body.subarray(1000));
    const result = await upload.done;
    await sleep(300);
    const crash = server.log.split('\n').find((line) => /ENOENT|Error:/.test(line));
    assert.ok(!server.exited && result.status === 200,
      `temp file during upload: [${filesDuringUpload}] status=${result.status} server exited=${server.exited}\n       ${crash || ''}`);
  } finally { server.child.kill(); }
});

test('a temp file older than 1 hour is removed, a fresh one is kept', async () => {
  const server = await startServer({ QUEUE_CLEANUP_INTERVAL_MS: '300' });
  try {
    const dir = path.join(server.tmp, 'attachment_blobs');
    const oldTime = new Date(Date.now() - 2 * 60 * 60 * 1000);
    fs.writeFileSync(path.join(dir, 'old.blob.tmp'), 'x');
    fs.utimesSync(path.join(dir, 'old.blob.tmp'), oldTime, oldTime);
    fs.writeFileSync(path.join(dir, 'fresh.blob.tmp'), 'x');
    await sleep(900);
    assert.deepStrictEqual(blobFiles(server), ['fresh.blob.tmp']);
  } finally { server.child.kill(); }
});

async function uploadPair(server, net) {
  const a = await register(server, `203.0.${net}.1`);
  const b = await register(server, `203.0.${net}.2`);
  await contacts(a, b);
  return [a, b];
}

test('a failed rename fails that upload only', async () => {
  const server = await startServer({});
  try {
    const [a, b] = await uploadPair(server, 31);
    const body = blobBody();
    const upload = uploadRequest(server, a, b, body);
    upload.request.write(body.subarray(0, 1000));
    await sleep(300);
    for (const name of blobFiles(server)) fs.unlinkSync(path.join(server.tmp, 'attachment_blobs', name));
    upload.request.end(body.subarray(1000));
    assert.strictEqual((await upload.done).status, 500);
    await sleep(200);
    assert.ok(!server.exited, server.log);
  } finally { server.child.kill(); }
});

test('a write error (unwritable folder) fails that upload only', async () => {
  const server = await startServer({});
  const dir = path.join(server.tmp, 'attachment_blobs');
  try {
    const [a, b] = await uploadPair(server, 32);
    fs.chmodSync(dir, 0o500);
    const body = blobBody();
    const upload = uploadRequest(server, a, b, body);
    upload.request.end(body);
    assert.strictEqual((await upload.done).status, 500);
    await sleep(200);
    assert.ok(!server.exited, server.log);
  } finally { fs.chmodSync(dir, 0o700); server.child.kill(); }
});

test('an upload aborted by the client leaves no temp file', async () => {
  const server = await startServer({});
  try {
    const [a, b] = await uploadPair(server, 33);
    const body = blobBody();
    const upload = uploadRequest(server, a, b, body);
    upload.request.write(body.subarray(0, 1000));
    await sleep(300);
    upload.request.destroy();
    await sleep(300);
    assert.deepStrictEqual(blobFiles(server), []);
    assert.ok(!server.exited, server.log);
  } finally { server.child.kill(); }
});

test('malformed messages and requests do not stop the server', async () => {
  const server = await startServer({});
  try {
    const a = await register(server, '203.0.113.41');
    for (const text of ['null', '1', '[]', '{"type":"auth","userId":{"toString":null}}']) {
      const client = await open(server, '203.0.113.42');
      client.ws.send(text);
    }
    for (const type of ['message', 'block_user', 'delivery_ack']) {
      const bad = { toString: null };
      a.client.ws.send(JSON.stringify({ type, id: bad, toUserId: bad, userId: bad }));
    }
    for (const head of ['GET / HTTP/1.1\r\nHost: a b', 'GET //[ HTTP/1.1\r\nHost: x',
      'GET /ws HTTP/1.1\r\nHost: a b\r\nUpgrade: websocket\r\nConnection: Upgrade']) {
      await new Promise((resolve) => {
        const socket = net.connect(server.port, '127.0.0.1', () => socket.write(`${head}\r\n\r\n`));
        socket.on('error', () => {});
        setTimeout(() => { socket.destroy(); resolve(); }, 200);
      });
    }
    await sleep(300);
    assert.ok(!server.exited, server.log);
    (await open(server)).ws.close();
  } finally { server.child.kill(); }
});

const inviteCli = (server, ...args) => execFileSync(
  process.execPath, [path.join(ROOT, 'scripts', 'invite.js'), ...args],
  { env: { PATH: process.env.PATH, DB_FILE: path.join(server.tmp, 'test.sqlite') }, encoding: 'utf8' },
);

async function tryRegister(server, forwardedFor, inviteCode, nickname) {
  const client = await open(server, forwardedFor);
  client.ws.send(JSON.stringify({
    type: 'register', nickname, password: 'secret-password', inviteCode,
    publicKey: crypto.createECDH('prime256v1').generateKeys('base64'),
    deviceId: crypto.randomUUID(), deviceName: 'test', platform: 'android',
  }));
  const reply = await waitFor(client, (m) => m.type === 'auth_ok' || m.type === 'error', 'register reply');
  return reply.type === 'auth_ok' ? 'ok' : reply.message;
}

test('app invites: limit, own codes only, one account each, admin has no limit', async () => {
  const server = await startServer({ INVITE_ONLY: 'true' });
  try {
    const env = { PATH: process.env.PATH, DB_FILE: path.join(server.tmp, 'test.sqlite') };
    const cli = (script, ...args) => execFileSync(
      process.execPath, [path.join(ROOT, 'scripts', script), ...args], { env, encoding: 'utf8' },
    );
    const register = async (address, nickname, inviteCode) => {
      const client = await open(server, address);
      client.ws.send(JSON.stringify({
        type: 'register', nickname, password: 'secret-password', inviteCode,
        publicKey: crypto.createECDH('prime256v1').generateKeys('base64'), deviceId: crypto.randomUUID(), deviceName: 'test', platform: 'android',
      }));
      const reply = await waitFor(
        client, (m) => m.type === 'auth_ok' || m.type === 'error', 'register reply');
      assert.strictEqual(reply.type, 'auth_ok', `${nickname} registered`);
      return client;
    };
    // Sends one request and returns the list that answers it.
    const ask = async (client, request) => {
      const before = client.received.filter((m) => m.type === 'invites').length;
      client.ws.send(JSON.stringify(request));
      await waitFor(
        client, () => client.received.filter((m) => m.type === 'invites').length > before, 'invites');
      return client.received.filter((m) => m.type === 'invites').pop();
    };

    const owner = await register('203.0.113.61', 'Руслан', cli('invite.js', 'new').split(' ')[0]);
    const other = await register('203.0.113.62', 'other', cli('invite.js', 'new').split(' ')[0]);

    let mine = await ask(owner, { type: 'get_invites' });
    assert.deepStrictEqual([mine.invites, mine.limit], [[], 5], 'CLI codes are not listed');
    for (let i = 0; i < 5; i += 1) mine = await ask(owner, { type: 'create_invite' });
    assert.strictEqual(mine.invites.length, 5);
    const days = (mine.invites[0].expiresAt - Date.now()) / 86400000;
    assert.ok(days > 2.99 && days <= 3, `valid 3 days, got ${days}`);
    mine = await ask(owner, { type: 'create_invite' });
    assert.strictEqual(mine.invites.length, 5, 'sixth refused');
    assert.ok(owner.received.some((m) => m.type === 'invite_error' && m.reason === 'limit'));

    const [first, second] = mine.invites.map((invite) => invite.code);
    assert.deepStrictEqual((await ask(other, { type: 'get_invites' })).invites, []);
    await ask(other, { type: 'revoke_invite', code: first });
    mine = await ask(owner, { type: 'get_invites' });
    assert.strictEqual(mine.invites.length, 5, 'another account cannot revoke it');
    mine = await ask(owner, { type: 'revoke_invite', code: first });
    assert.strictEqual(mine.invites.length, 4);
    assert.strictEqual(
      await tryRegister(server, '203.0.113.63', first, 'revoked'),
      'Invite code is invalid or expired.');

    // A used code leaves the list and frees a place.
    await register('203.0.113.64', 'friend', second);
    assert.strictEqual((await ask(owner, { type: 'get_invites' })).invites.length, 3);

    // The flag is set while the server runs and survives its writes.
    assert.match(cli('admin.js', 'add', 'руслан'), /Руслан: administrator/);
    for (let i = 0; i < 4; i += 1) mine = await ask(owner, { type: 'create_invite' });
    assert.deepStrictEqual([mine.invites.length, mine.limit], [7, null]);
    await register('203.0.113.65', 'later', mine.invites[0].code);
    assert.strictEqual(cli('admin.js', 'list').trim(), 'Руслан');
    assert.strictEqual((await ask(other, { type: 'get_invites' })).limit, 5);
    cli('admin.js', 'remove', 'Руслан');
    assert.strictEqual((await ask(owner, { type: 'get_invites' })).limit, 5);
  } finally {
    server.child.kill();
  }
});

test('a database without the createdBy column is upgraded, codes stay', async () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'hestia-invite-upgrade-'));
  const file = path.join(tmp, 'old.sqlite');
  const Database = require('better-sqlite3');
  const old = new Database(file);
  old.exec(`CREATE TABLE invites (code TEXT PRIMARY KEY, createdAt INTEGER NOT NULL,
    expiresAt INTEGER NOT NULL, usedAt INTEGER, usedBy TEXT)`);
  old.prepare('INSERT INTO invites (code, createdAt, expiresAt) VALUES (?, ?, ?)')
    .run('ABCD2345', Date.now(), Date.now() + 60000);
  old.close();
  const { createSQLiteStore } = require(path.join(ROOT, 'storage', 'sqlite_store'));
  const store = createSQLiteStore(file);
  assert.ok(store.isInviteValid('abcd-2345'));
  assert.strictEqual(store.createInvite(Date.now(), { createdBy: 'u1' }).code.length, 8);
  assert.strictEqual(store.listUserInvites('u1').length, 1);
  store.db.close();
});

test('invite codes: one account each, deletable, expiring, no restart', async () => {
  const server = await startServer({ INVITE_ONLY: 'true' });
  try {
    const invalid = 'Invite code is invalid or expired.';
    const newCode = () => inviteCli(server, 'new').split(' ')[0];
    assert.strictEqual(await tryRegister(server, '203.0.113.51', '', 'nocode'), 'Registration is invite-only.');
    assert.strictEqual(await tryRegister(server, '203.0.113.51', 'AAAA-AAAA', 'badcode'), invalid);
    const code = newCode();
    assert.match(await tryRegister(server, '203.0.113.52', code, 'x'), /Nickname/);
    assert.strictEqual(await tryRegister(server, '203.0.113.52', code.toLowerCase().replace('-', ' '), 'first'), 'ok');
    assert.strictEqual(await tryRegister(server, '203.0.113.52', code, 'second'), invalid);
    const deleted = newCode();
    inviteCli(server, 'del', deleted);
    assert.strictEqual(await tryRegister(server, '203.0.113.53', deleted, 'third'), invalid);
    const expired = newCode();
    const db = new Database(path.join(server.tmp, 'test.sqlite'));
    db.prepare('UPDATE invites SET expiresAt = ? WHERE usedAt IS NULL').run(Date.now() - 1);
    db.close();
    assert.strictEqual(await tryRegister(server, '203.0.113.53', expired, 'fourth'), invalid);
    assert.strictEqual(inviteCli(server, 'list'), '');
  } finally { server.child.kill(); }
});

test('an off-curve public key is refused at registration and at both logins', async () => {
  const server = await startServer();
  try {
    const good = crypto.createECDH('prime256v1').generateKeys();
    const bad = Buffer.from(good);
    bad[64] ^= 1;
    const ask = async (message) => {
      const client = await open(server);
      client.ws.send(JSON.stringify({
        deviceId: 'device-1', deviceName: 'test', platform: 'android', ...message,
      }));
      const reply = await waitFor(client, (m) => m.type === 'auth_ok' || m.type === 'error', 'auth reply');
      client.ws.close();
      return reply;
    };
    const account = { nickname: 'curve', password: 'secret-password' };
    const key = (bytes) => ({ publicKey: bytes.toString('base64') });
    assert.strictEqual((await ask({ type: 'register', ...account, ...key(bad) })).type, 'error');
    const registered = await ask({ type: 'register', ...account, ...key(good) });
    assert.strictEqual(registered.type, 'auth_ok');
    const token = { userId: registered.userId, authToken: registered.authToken };
    assert.strictEqual((await ask({ type: 'auth', ...account, ...key(bad) })).message, 'Invalid encryption key.');
    assert.strictEqual((await ask({ type: 'auth', ...token, ...key(bad) })).message, 'Invalid encryption key.');
    const after = await ask({ type: 'auth', ...account, ...key(good) });
    assert.strictEqual(after.publicKey, good.toString('base64'));
  } finally { server.child.kill(); }
});

test('call SDP and ICE are relayed only sealed', async () => {
  const server = await startServer();
  try {
    const a = await register(server, '203.0.113.61');
    const b = await register(server, '203.0.113.62');
    await contacts(a, b);
    const send = (message) => a.client.ws.send(JSON.stringify({
      callId: 'call-1', toUserId: b.userId, ...message,
    }));
    send({ type: 'call_sdp_offer', sdp: 'v=0 plain' });
    await waitFor(a.client, (m) => m.type === 'call_unavailable', 'plain SDP refused');
    send({ type: 'call_sdp_offer', sealed: 'HESTIA_TEXT_V2:abc', sdp: 'v=0 plain', candidate: 'x' });
    const relayed = await waitFor(b.client, (m) => m.type === 'call_sdp_offer', 'sealed offer');
    assert.strictEqual(relayed.sealed, 'HESTIA_TEXT_V2:abc');
    assert.strictEqual(relayed.sdp, undefined);
    assert.strictEqual(relayed.candidate, undefined);
  } finally { server.child.kill(); }
});

test('one device per account: a new login ends the old session and its key', async () => {
  const server = await startServer();
  try {
    const keyA = crypto.createECDH('prime256v1').generateKeys('base64');
    const keyB = crypto.createECDH('prime256v1').generateKeys('base64');
    const sockets = [];
    const connect = async (message) => {
      const client = await open(server);
      sockets.push(client);
      client.ws.send(JSON.stringify({ deviceName: 'test', platform: 'android', ...message }));
      const reply = await waitFor(
        client, (m) => ['auth_ok', 'error', 'session_revoked'].includes(m.type), 'auth reply',
      );
      return { client, reply };
    };
    const account = { nickname: 'solo', password: 'secret-password' };
    const first = await connect({ type: 'register', ...account, publicKey: keyA, deviceId: 'phone-1' });
    const oldToken = { type: 'auth', userId: first.reply.userId, authToken: first.reply.authToken, deviceId: 'phone-1' };
    // A token cannot change the account key.
    assert.strictEqual((await connect({ ...oldToken, publicKey: keyB })).reply.type, 'error');

    const second = await connect({ type: 'auth', ...account, publicKey: keyB, deviceId: 'phone-2' });
    assert.strictEqual(second.reply.type, 'auth_ok');
    const notice = await waitFor(first.client, (m) => m.type === 'session_revoked', 'old device told');
    assert.strictEqual(notice.reason, 'new_login');

    // The old token neither works nor brings the old key back.
    const stale = await connect({ ...oldToken, publicKey: keyA });
    assert.strictEqual(stale.reply.type, 'session_revoked');
    assert.strictEqual(stale.reply.reason, 'new_login');

    // A copied token on another device is refused, with or
    // without a device id, and the signed-in phone stays.
    const token = { type: 'auth', userId: second.reply.userId, authToken: second.reply.authToken, publicKey: keyB };
    for (const deviceId of ['phone-3', undefined]) {
      assert.strictEqual((await connect({ ...token, deviceId })).reply.type, 'error');
    }
    assert.ok(!second.client.received.some((m) => m.type === 'session_revoked'));
    const same = await connect({ ...token, deviceId: 'phone-2' });
    assert.strictEqual(same.reply.type, 'auth_ok');
    const list = await waitFor(same.client, (m) => m.type === 'sessions', 'sessions');
    assert.strictEqual(list.sessions.length, 1);
    // Another device signs in with the password.
    const restored = await connect({ type: 'auth', ...account, publicKey: keyB, deviceId: 'phone-3' });
    assert.strictEqual(restored.reply.type, 'auth_ok');
    assert.strictEqual(restored.reply.publicKey, keyB);
    await waitFor(same.client, (m) => m.type === 'session_revoked', 'previous phone told');
    sockets.forEach((client) => client.ws.close());
  } finally { server.child.kill(); }
});

test('by default the log does not say who talks to whom, and no analytics are kept', async () => {
  const server = await startServer();
  try {
    const a = await register(server, '203.0.113.71');
    const b = await register(server, '203.0.113.72');
    await contacts(a, b);
    a.client.ws.send(JSON.stringify({ type: 'message', id: 'quiet-1', toUserId: b.userId, text: 'HESTIA_TEXT_V2:x' }));
    await waitFor(b.client, (m) => m.type === 'new_message', 'message');
    await sleep(400);
    const lines = server.log.split('\n').filter((l) => l.includes(a.userId) && l.includes(b.userId));
    assert.deepStrictEqual(lines, []);
    const db = new Database(path.join(server.tmp, 'test.sqlite'), { readonly: true });
    assert.strictEqual(db.prepare('SELECT COUNT(*) AS n FROM retention_events').get().n, 0);
    db.close();
  } finally { server.child.kill(); }
});

test('no compatibility leftovers: only /api blob routes, no users.token column', async () => {
  const server = await startServer();
  try {
    const base = `http://127.0.0.1:${server.port}`;
    const config = await (await fetch(`${base}/api/config`)).json();
    assert.ok(!JSON.stringify(config).includes('legacy'));
    assert.strictEqual((await fetch(`${base}/upload_blob`, { method: 'POST', body: 'x' })).status, 404);
    assert.strictEqual((await fetch(`${base}/download_blob/abc`)).status, 404);
    assert.strictEqual((await fetch(`${base}/api/download_blob/abc`)).status, 401);
    await register(server, '203.0.113.81');
    const db = new Database(path.join(server.tmp, 'test.sqlite'), { readonly: true });
    const columns = db.prepare('PRAGMA table_info(users)').all().map((c) => c.name);
    assert.ok(!columns.includes('token'), columns.join(','));
    db.close();
  } finally { server.child.kill(); }
});

(async () => {
  let failed = 0;
  for (const { name, fn } of tests) {
    try {
      await fn();
      console.log(`ok   - ${name}`);
    } catch (error) {
      failed += 1;
      console.log(`FAIL - ${name}\n       ${error.message}`);
    }
  }
  console.log(failed === 0 ? `\nall ${tests.length} passed` : `\n${failed} of ${tests.length} failed`);
  process.exit(failed === 0 ? 0 : 1);
})();
