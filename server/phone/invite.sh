#!/data/data/com.termux/files/usr/bin/bash
# Invite codes of the Hestia server (INVITE_CODES in ~/hestia/app/.env).
#   invite.sh new        create a code, restart the server, print the code
#   invite.sh list       show valid codes
#   invite.sh del CODE   revoke a code (accounts already created stay)
set -eu
env_file=$HOME/hestia/app/.env
codes() { sed -n 's/^INVITE_CODES=//p' "$env_file" | tr ',' '\n' | sed '/^$/d'; }
store() {
  local joined
  joined=$(paste -sd, -)
  sed -i "s/^INVITE_CODES=.*/INVITE_CODES=$joined/" "$env_file"
  sv restart "$PREFIX/var/service/hestia" >/dev/null
}
case "${1:-}" in
  new)
    code=$(openssl rand -hex 5)
    { codes; echo "$code"; } | store
    echo "$code" ;;
  list) codes ;;
  del)
    codes | grep -qxF -- "${2:?code}" || { echo "no such code"; exit 1; }
    { codes | grep -vxF -- "$2" || true; } | store
    echo "revoked" ;;
  *) sed -n '2,5p' "$0"; exit 1 ;;
esac
