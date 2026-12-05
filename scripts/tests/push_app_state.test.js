'use strict';
// Starts the real server.js with a mocked Firebase (mock_fcm_preload.js) and
// checks when a push is sent for a message / contact request, depending on the
// app state that the recipient's sockets report.
//
//   node scripts/tests/push_app_state.test.js
//
// Everything runs on a random local port with a throw-away database in the
// OS temp directory; nothing is sent to Google. The temp directory is left
// behind on purpose (its path is printed) so the test never deletes anything.
const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const WebSocket = require('ws');

const ROOT = path.resolve(__dirname, '..', '..');
const PORT = 39000 + Math.floor(Math.random() * 500);
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'hestia-push-test-'));
const fcmLog = path.join(tmp, 'fcm.log');
fs.writeFileSync(fcmLog, '');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const fakeKey = () => crypto.createECDH('prime256v1').generateKeys('base64');

function pushes() {
  return fs.readFileSync(fcmLog, 'utf8').split('\n').filter(Boolean).map((line) => JSON.parse(line));
}

class Client {
  constructor(ws) {
    this.ws = ws;
    this.received = [];
    ws.on('message', (raw) => this.received.push(JSON.parse(raw)));
  }

  send(payload) {
    this.ws.send(JSON.stringify(payload));
  }

  async waitFor(predicate, label, timeoutMs = 3000) {
    const started = Date.now();
    while (Date.now() - started < timeoutMs) {
      const found = this.received.find(predicate);
      if (found) return found;
      await sleep(25);
    }
    throw new Error(`timed out waiting for ${label}`);
  }
}

let socketCounter = 0;
async function open() {
  // Registration is limited per client address; the server trusts
  // X-Forwarded-For from 127.0.0.1, so give every socket its own address.
  socketCounter += 1;
  const ws = new WebSocket(`ws://127.0.0.1:${PORT}/ws`, {
    headers: { 'X-Forwarded-For': `10.0.${socketCounter >> 8}.${socketCounter & 255}` },
  });
  await new Promise((resolve, reject) => {
    ws.once('open', resolve);
    ws.once('error', reject);
  });
  return new Client(ws);
}

async function registerUser(nickname) {
  const client = await open();
  const deviceId = crypto.randomUUID();
  client.send({
    type: 'register',
    nickname,
    password: 'secret-password',
    publicKey: fakeKey(),
    deviceId,
    deviceName: 'test',
    platform: 'android',
  });
  const ok = await client.waitFor((m) => m.type === 'auth_ok', 'auth_ok');
  client.send({
    type: 'register_push_token',
    deviceId,
    pushProvider: 'fcm',
    pushToken: `token-${nickname}-${crypto.randomBytes(8).toString('hex')}`,
    appVersion: 'test',
  });
  await client.waitFor((m) => m.type === 'push_token_updated', 'push_token_updated');
  return { client, userId: ok.userId, authToken: ok.authToken, deviceId, nickname };
}

async function reconnect(user) {
  const client = await open();
  client.send({ type: 'auth', userId: user.userId, authToken: user.authToken, deviceId: user.deviceId });
  await client.waitFor((m) => m.type === 'auth_ok', 'auth_ok (second socket)');
  return client;
}

async function makeContacts(a, b) {
  a.client.send({ type: 'send_contact_request', toUserId: b.userId });
  const request = await b.client.waitFor((m) => m.type === 'contact_request', 'contact_request');
  b.client.send({ type: 'accept_contact_request', id: request.request.id });
  await a.client.waitFor((m) => m.type === 'contacts' && m.contacts?.length, 'contacts');
}

let messageCounter = 0;
async function sendMessage(from, to) {
  const id = `m-${Date.now()}-${messageCounter += 1}`;
  const before = pushes().length;
  from.client.send({ type: 'message', id, toUserId: to.userId, text: 'HESTIA_TEXT_V2:payload' });
  await from.client.waitFor((m) => m.type === 'message_sent' && m.message?.id === id, 'message_sent');
  await sleep(250); // the push is sent asynchronously
  return { id, newPushes: pushes().slice(before) };
}

const tests = [];
const test = (name, fn) => tests.push({ name, fn });

test('recipient socket in background: message goes to the socket AND a push is sent', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.send({ type: 'client_app_state', state: 'background' });
  await sleep(100);
  const { id, newPushes } = await sendMessage(alice, bob);
  await bob.client.waitFor((m) => m.type === 'new_message' && m.message?.id === id, 'new_message on socket');
  assert.strictEqual(newPushes.length, 1, 'one push');
  assert.strictEqual(newPushes[0].data.type, 'message');
  assert.strictEqual(newPushes[0].data.messageId, id);
  assert.strictEqual(newPushes[0].android.priority, 'HIGH');
});

test('recipient socket in foreground: no push', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.send({ type: 'client_app_state', state: 'foreground' });
  await sleep(100);
  const { newPushes } = await sendMessage(alice, bob);
  assert.strictEqual(newPushes.length, 0);
});

test('old client that never reports a state counts as foreground: no push', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  const { newPushes } = await sendMessage(alice, bob);
  assert.strictEqual(newPushes.length, 0);
});

test('background then foreground again: no push for the next message', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.send({ type: 'client_app_state', state: 'background' });
  await sleep(100);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 1);
  bob.client.send({ type: 'client_app_state', state: 'foreground' });
  await sleep(100);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 0);
});

test('two sockets: one foreground is enough to skip the push', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  const second = await reconnect(bob);
  bob.client.send({ type: 'client_app_state', state: 'background' });
  second.send({ type: 'client_app_state', state: 'foreground' });
  await sleep(100);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 0);
  second.send({ type: 'client_app_state', state: 'background' });
  await sleep(100);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 1);
  second.ws.close();
});

test('no socket at all: push (unchanged behaviour)', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.ws.close();
  await sleep(200);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 1);
});

test('platform lifecycle names are understood', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  for (const state of ['paused', 'hidden', 'inactive', 'detached']) {
    bob.client.send({ type: 'client_app_state', state: 'resumed' });
    await sleep(60);
    assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 0, 'resumed -> no push');
    bob.client.send({ type: 'client_app_state', state });
    await sleep(60);
    assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 1, `${state} -> push`);
  }
});

test('invalid or unknown states are ignored', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.send({ type: 'client_app_state', state: 'background' });
  await sleep(60);
  bob.client.send({ type: 'client_app_state', state: 'banana' });
  bob.client.send({ type: 'client_app_state' });
  await sleep(60);
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 1, 'still background');
});

test('an unknown message type is ignored without breaking the connection', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  alice.client.send({ type: 'totally_unknown_type', whatever: 1 });
  await sleep(100);
  assert.strictEqual(alice.client.ws.readyState, WebSocket.OPEN);
  assert.ok(!alice.client.received.some((m) => m.type === 'error' && /unknown/i.test(m.message || '')));
  assert.strictEqual((await sendMessage(alice, bob)).newPushes.length, 0);
});

test('contact request: push only when the recipient app is not on screen', async () => {
  const mk = async (name) => registerUser(`${name}${Date.now() % 100000}${Math.floor(Math.random() * 1000)}`);
  const sender1 = await mk('s1');
  const background = await mk('rb');
  background.client.send({ type: 'client_app_state', state: 'background' });
  await sleep(100);
  const before = pushes().length;
  sender1.client.send({ type: 'send_contact_request', toUserId: background.userId });
  await sleep(300);
  const sent = pushes().slice(before);
  assert.strictEqual(sent.length, 1);
  assert.strictEqual(sent[0].data.type, 'contact_request');

  const sender2 = await mk('s2');
  const foreground = await mk('rf');
  foreground.client.send({ type: 'client_app_state', state: 'foreground' });
  await sleep(100);
  const before2 = pushes().length;
  sender2.client.send({ type: 'send_contact_request', toUserId: foreground.userId });
  await sleep(300);
  assert.strictEqual(pushes().length - before2, 0);
});

test('a call answered on one device stops the other devices of the account', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  const bobSecond = await reconnect(bob);
  alice.client.send({ type: 'call_offer_init', callId: 'call-x1', toUserId: bob.userId, video: false });
  await bob.client.waitFor((m) => m.type === 'call_offer_init', 'offer on device 1');
  await bobSecond.waitFor((m) => m.type === 'call_offer_init', 'offer on device 2');
  const before = pushes().length;
  bob.client.send({ type: 'call_accepted', callId: 'call-x1', toUserId: alice.userId });
  await alice.client.waitFor((m) => m.type === 'call_accepted', 'accepted reaches the caller');
  const note = await bobSecond.waitFor((m) => m.type === 'call_handled_elsewhere', 'handled elsewhere');
  assert.strictEqual(note.callId, 'call-x1');
  assert.ok(!bob.client.received.some((m) => m.type === 'call_handled_elsewhere'),
    'the device that answered is not told');
  await sleep(200);
  assert.ok(pushes().slice(before).some((p) => p.data?.type === 'call_answered_elsewhere'));
  bobSecond.ws.close();
});

test('a password login on another device pushes a notice to the old one', async (ctx) => {
  const { bob } = await ctx.pair();
  bob.client.ws.close();
  await sleep(200);
  const before = pushes().length;
  const other = await open();
  other.send({
    type: 'auth', nickname: bob.nickname, password: 'secret-password',
    publicKey: fakeKey(), deviceId: crypto.randomUUID(), deviceName: 'test', platform: 'android',
  });
  await other.waitFor((m) => m.type === 'auth_ok', 'auth_ok on the new device');
  await sleep(300);
  const sent = pushes().slice(before).filter((p) => p.data?.type === 'new_login');
  assert.strictEqual(sent.length, 1);
  assert.deepStrictEqual(Object.keys(sent[0].data), ['type'], 'no names or ids in the push');
  other.ws.close();
});

test('pushes about a call carry no names', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  bob.client.ws.close();
  await sleep(200);
  const before = pushes().length;
  alice.client.send({ type: 'call_offer_init', callId: 'call-n1', toUserId: bob.userId, video: false });
  await sleep(250);
  alice.client.send({ type: 'call_ended', callId: 'call-n1', toUserId: bob.userId });
  await sleep(250);
  const sent = pushes().slice(before);
  assert.deepStrictEqual(sent.map((p) => p.data.type), ['incoming_call', 'call_cancelled']);
  assert.ok(!JSON.stringify(sent.map((p) => p.data)).includes(alice.nickname));
});

test('a repeated call_ended is relayed without errors', async (ctx) => {
  const { alice, bob } = await ctx.pair();
  alice.client.send({ type: 'call_offer_init', callId: 'call-x2', toUserId: bob.userId, video: false });
  await bob.client.waitFor((m) => m.type === 'call_offer_init', 'offer');
  alice.client.send({ type: 'call_ended', callId: 'call-x2', toUserId: bob.userId, reason: 'timeout' });
  alice.client.send({ type: 'call_ended', callId: 'call-x2', toUserId: bob.userId, reason: 'error' });
  await sleep(250);
  const ended = bob.client.received.filter((m) => m.type === 'call_ended');
  assert.ok(ended.length >= 1);
  assert.strictEqual(ended[0].reason, 'timeout', 'the reason is passed on');
  assert.ok(!alice.client.received.some((m) => m.type === 'call_unavailable' || m.type === 'error'),
    'no error for the caller');
  assert.strictEqual(alice.client.ws.readyState, WebSocket.OPEN);
});

async function main() {
  const env = {
    ...process.env,
    PORT: String(PORT),
    DB_FILE: path.join(tmp, 'test.sqlite'),
    // The server deletes blob files its database does not know about, so the
    // test must never point at the project's own folders.
    QUEUE_BLOB_DIR: path.join(tmp, 'queue_blobs'),
    ATTACHMENT_BLOB_DIR: path.join(tmp, 'attachment_blobs'),
    LOG_LEVEL: 'debug',
    REGISTRATION_ENABLED: 'true',
    INVITE_ONLY: 'false',
    FCM_MOCK_LOG: fcmLog,
    FIREBASE_SERVICE_ACCOUNT_JSON: JSON.stringify({
      type: 'service_account',
      project_id: 'test-project',
      client_email: 'test@test-project.iam.gserviceaccount.com',
      private_key: crypto.generateKeyPairSync('rsa', { modulusLength: 2048 })
        .privateKey.export({ type: 'pkcs8', format: 'pem' }),
    }),
    GOOGLE_APPLICATION_CREDENTIALS: '',
  };
  const server = spawn(process.execPath, ['-r', path.join(__dirname, 'mock_fcm_preload.js'), 'server.js'], {
    cwd: ROOT,
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let serverLog = '';
  server.stdout.on('data', (chunk) => { serverLog += chunk; });
  server.stderr.on('data', (chunk) => { serverLog += chunk; });

  let ready = false;
  for (let i = 0; i < 100 && !ready; i += 1) {
    await sleep(100);
    ready = serverLog.includes('listening');
  }
  if (!ready) {
    server.kill();
    console.error(serverLog);
    throw new Error('server did not start');
  }

  let counter = 0;
  const ctx = {
    async pair() {
      counter += 1;
      const tag = `${Date.now() % 1000000}${counter}`;
      const alice = await registerUser(`alice${tag}`);
      const bob = await registerUser(`bob${tag}`);
      await makeContacts(alice, bob);
      return { alice, bob };
    },
  };

  let failed = 0;
  for (const { name, fn } of tests) {
    try {
      await fn(ctx);
      console.log(`ok   - ${name}`);
    } catch (error) {
      failed += 1;
      console.log(`FAIL - ${name}\n       ${error.message}`);
    }
  }
  server.kill();
  console.log(failed === 0 ? `\nall ${tests.length} passed` : `\n${failed} of ${tests.length} failed`);
  console.log(`(temporary files: ${tmp})`);
  process.exit(failed === 0 ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
