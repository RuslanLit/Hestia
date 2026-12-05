# Server TODO

- [ ] **Binary file upload.** The client base64-encodes an attachment three
      times (`lib/services/attachment_crypto.dart`), so a 50 MiB file is sent
      as 124,276,275 bytes (x2.37, measured). The server accepts up to x3.5 of
      the limit and nginx needs `client_max_body_size 180m`. Switch to a binary
      format, keeping old clients able to read and send during the transition.
- [ ] **Failing test** in `scripts/tests/push_app_state.test.js`:
      "a call answered on one device stops the other devices of the account"
      (times out waiting for "handled elsewhere"). It also fails with
      `server.js` from commit 1609a19; the cause has not been investigated.
- [ ] **TURN for calls.** `TURN_SERVERS` in the local `.env` is still a
      placeholder; calls between mobile networks may not connect without TURN.

## Security, later

- **Forward secrecy (ratchet).** One long-lived key per account: whoever gets it can read all traffic recorded before.
- **Web version against a malicious server.** The server delivers the web client's code, so end-to-end encryption in the browser does not protect against the server itself. Tell users when the web version is offered.
- **No password change.** A user who gets "signed in on another device" cannot lock the other person out; add password change that ends other sessions.

