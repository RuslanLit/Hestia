#!/data/data/com.termux/files/usr/bin/sh
# Invite codes of the Hestia server: invite.sh new | list | del CODE
cd "$HOME/hestia/app" && exec node scripts/invite.js "$@"
