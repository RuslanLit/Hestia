#!/bin/sh
# Copies the secret check into the hooks folder of this clone.
set -e
source_dir=$(cd "$(dirname "$0")" && pwd)
cd "$(git -C "$source_dir" rev-parse --show-toplevel)"
hooks=$(git rev-parse --git-path hooks)
mkdir -p "$hooks"
cp "$source_dir/pre-push" "$source_dir/check_secrets.py" "$hooks/"
chmod +x "$hooks/pre-push"
echo "pre-push secret check installed in $hooks"
