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
