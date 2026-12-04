'use strict';
// Preloaded into server.js (node -r) by push_app_state.test.js: replaces fetch
// so that "sending to Firebase" is recorded in a file instead of leaving the
// machine.
const fs = require('fs');

const logFile = process.env.FCM_MOCK_LOG;
const realFetch = globalThis.fetch;

globalThis.fetch = async (url, options = {}) => {
  const target = String(url);
  if (target.startsWith('https://oauth2.googleapis.com/token')) {
    return new Response(JSON.stringify({ access_token: 'test-token', expires_in: 3600 }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }
  if (target.startsWith('https://fcm.googleapis.com/')) {
    const body = JSON.parse(options.body || '{}');
    fs.appendFileSync(logFile, `${JSON.stringify({
      token: body.message?.token,
      data: body.message?.data,
      android: body.message?.android,
    })}\n`);
    return new Response(JSON.stringify({ name: 'projects/test/messages/1' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }
  return realFetch(url, options);
};
