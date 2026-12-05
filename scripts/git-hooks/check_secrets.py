"""pre-push check: refuses commits that add secrets to what is being pushed.

Reads the ref lines git gives a pre-push hook on stdin. Exit code 0 only when
every commit to be pushed was inspected and nothing was found. Secret values
are never printed, only the commit, the file and the rule.
"""
import glob
import json
import os
import re
import subprocess
import sys

ZERO = re.compile(r'^0+$')

# Matched against every path a commit adds or changes.
FILE_RULES = [
    ('env file', r'(^|/)\.env($|\.(?!(example|sample|template)$))'),
    ('Firebase config or key', r'(^|/)(google-services\.json|GoogleService-Info\.plist|firebase_options\.dart|fcm[^/]*\.json)$'),
    ('service account', r'(^|/)[^/]*(firebase-adminsdk|service[-_]?account)[^/]*\.json$'),
    ('keystore', r'\.(jks|keystore|p12|pfx)$'),
    ('key.properties', r'(^|/)key\.properties$'),
    ('key file', r'\.(pem|key)$|(^|/)id_(rsa|ecdsa|ed25519)$'),
    ('database', r'\.(sqlite3?|db)(-wal|-shm)?$'),
]

# Matched against every added line (binary files included).
PLACEHOLDER = r'(?!<|&lt;|replace|\$|%|\.\.\.|x{3,}|X{3,}|change|CHANGE|your|YOUR|example|ВАШ|ваш|""|\'\')'
LINE_RULES = [
    ('private key', r'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----'),
    ('service account JSON', r'"private_key"\s*:\s*"-----'),
    ('Google API key', r'AIza[0-9A-Za-z_\-]{35}'),
    ('Google access token', r'ya29\.[0-9A-Za-z_\-]{20,}'),
    ('GitHub token', r'gh[pousr]_[0-9A-Za-z]{36}'),
    ('keystore password', r'^\s*(?:storePassword|keyPassword)=' + PLACEHOLDER + r'\S+'),
    ('password or token in env form', r'^\s*(?:export\s+)?[A-Z0-9_]*(?:PASSWORD|SECRET|TOKEN|PRIVATE_KEY)=["\']?' + PLACEHOLDER + r'[^\s"\']{8,}'),
    ('TURN credential', r'"credential"\s*:\s*"' + PLACEHOLDER + r'[^"]{8,}"'),
]

# Local secret files: their actual values must not appear anywhere in a commit,
# whatever the file or the form.
LOCAL_SECRET_FILES = [
    '.env', '.env.local', '.env.production', 'android/key.properties',
    'android/app/google-services.json', 'secrets/*.json',
]
LOCAL_VALUE = re.compile(
    r'(?:TOKEN|SECRET|PASS\w*|PRIVATE_KEY|private_key_id|private_key|current_key|credential)'
    r'["\']?\s*[:=]\s*["\']?([^\s"\',<>$]{8,})', re.IGNORECASE)


def git(*args):
    return subprocess.run(['git', *args], check=True, capture_output=True).stdout


def local_values(root):
    values = set()
    for pattern in LOCAL_SECRET_FILES:
        for path in glob.glob(os.path.join(root, pattern)):
            with open(path, encoding='utf-8', errors='replace') as handle:
                text = handle.read()
            values.update(LOCAL_VALUE.findall(text))
            if path.endswith('.json'):
                key = json.loads(text).get('private_key', '')
                values.update(line for line in key.split('\n')[1:3] if len(line) > 40)
    return values


def commits_to_push(remote, lines):
    commits = []
    for line in lines:
        if not line.strip():
            continue
        _local_ref, local_sha, _remote_ref, remote_sha = line.split()
        if ZERO.match(local_sha):
            continue  # deleting a remote branch publishes nothing
        # Everything reachable from what is pushed that the remote does not
        # have. An unknown remote_sha only means more commits get checked.
        args = ['rev-list', local_sha, '--not', f'--remotes={remote}']
        if not ZERO.match(remote_sha):
            known = subprocess.run(['git', 'cat-file', '-e', remote_sha + '^{commit}'],
                                   capture_output=True).returncode == 0
            if known:
                args.append(remote_sha)
        commits += git(*args).decode().split()
    return list(dict.fromkeys(commits))


def check_commit(commit, values):
    findings = []
    # -m: merge commits are compared with each parent, so nothing hides there.
    paths = git('diff-tree', '--root', '-r', '-m', '--no-commit-id', '--name-only',
                '--no-renames', '--diff-filter=AMT', '-z', commit)
    for path in sorted(set(filter(None, paths.decode('utf-8', 'replace').split('\0')))):
        for rule, pattern in FILE_RULES:
            if re.search(pattern, path):
                findings.append((path, rule))
        diff = git('-c', 'core.quotePath=false', 'diff-tree', '--root', '-r', '-m', '-p',
                   '-U0', '--text', '--no-textconv', '--no-ext-diff', '--no-renames',
                   '--no-commit-id', commit, '--', f':(literal,top){path}')
        added = [line[1:] for line in diff.decode('utf-8', 'replace').split('\n')
                 if line.startswith('+') and not line.startswith('+++ ')]
        for rule, pattern in LINE_RULES:
            if any(re.search(pattern, line) for line in added):
                findings.append((path, rule))
        if values and any(value in line for line in added for value in values):
            findings.append((path, 'value from a local secret file'))
    message = git('log', '-1', '--format=%B', commit).decode('utf-8', 'replace')
    if any(value in message for value in values) or any(
            re.search(pattern, message, re.MULTILINE) for _, pattern in LINE_RULES):
        findings.append(('(commit message)', 'secret'))
    return sorted(set(findings))


def main():
    remote = sys.argv[1] if len(sys.argv) > 1 else 'origin'
    root = git('rev-parse', '--show-toplevel').decode().strip()
    os.chdir(root)
    commits = commits_to_push(remote, sys.stdin.read().splitlines())
    values = local_values(root)
    bad = 0
    for commit in commits:
        for path, rule in check_commit(commit, values):
            bad += 1
            print(f'pre-push: {commit[:9]} {path}: {rule}', file=sys.stderr)
    if bad:
        print('pre-push: PUSH BLOCKED. Remove the secret from these commits '
              '(deleting it in a new commit is not enough).', file=sys.stderr)
        return 1
    print(f'pre-push: {len(commits)} commit(s) checked, no secrets found', file=sys.stderr)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as error:  # fail closed
        print(f'pre-push: PUSH BLOCKED, the secret check itself failed: '
              f'{type(error).__name__}', file=sys.stderr)
        sys.exit(2)
