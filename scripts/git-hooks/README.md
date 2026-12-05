# Git hooks

`pre-push` stops a push when a commit being pushed adds a secret: env files,
Firebase config and keys, keystores, `key.properties`, private keys,
databases, passwords and tokens, or any value found in your local secret files.
It also stops the push when the check itself fails.

## Install (once per clone, and again after the hook changes)

    sh scripts/git-hooks/install.sh

The files are copied into `.git/hooks`, so the check also runs on branches that
do not contain this folder. (Do not use `core.hooksPath` for it: on such a
branch git would silently run no hook at all.)

Needs `python3`. Test it with `node scripts/tests/pre_push_hook.test.js`.

## Limits

- It is a local safety net: `git push --no-verify` skips it, and a clone
  where it is not installed has no check.
- Pattern matching cannot recognise every secret, for example a password
  written into source code in an unusual way.
- A secret that was already pushed stays public; change it.
