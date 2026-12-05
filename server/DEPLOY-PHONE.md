# Hestia on a phone (Termux)

Tested on a Redmi Note 5 (Android 13, no root), December 2026. Nothing is
flashed or wiped. Steps marked TODO are not done yet.

Layout on the phone:

| Path | Content |
|---|---|
| `~/hestia/app` | backend code, `.env` (mode 600) |
| `~/hestia/data` | SQLite database, queue and attachment blobs |
| `~/hestia/secrets/fcm.json` | Firebase service account (mode 600, never in git) |
| `~/hestia/public` | landing page |
| `~/hestia/acme` | HTTP-01 webroot |
| `$PREFIX/etc/nginx/nginx.conf` | copy of `server/phone/nginx.conf` |
| `$PREFIX/var/log/sv/hestia/current` | server log |

## 1. Termux and SSH

1. Install Termux and Termux:Boot from F-Droid; open each once.
2. Connect the phone to Wi-Fi, use the device MAC (not random), auto-connect.
3. In Termux: `pkg update && pkg upgrade`, `pkg install openssh`, put the PC's
   public key into `~/.ssh/authorized_keys`, run `sshd` (port 8022).
4. Disable password login in `$PREFIX/etc/ssh/sshd_config.d/10-hestia.conf`:

       PasswordAuthentication no
       KbdInteractiveAuthentication no
       PubkeyAuthentication yes

## 2. Keep Android from killing it (from the PC)

    adb shell dumpsys deviceidle whitelist +com.termux
    adb shell dumpsys deviceidle whitelist +com.termux.boot
    adb shell settings put global settings_enable_monitor_phantom_procs false

Revert the last one with `adb shell settings delete global
settings_enable_monitor_phantom_procs`. Re-check it after an OS update.

Without root the charge level cannot be limited: keep the phone on its own
charger and check the battery for swelling every few weeks.

## 3. Backend

    pkg install nodejs-lts nginx rsync termux-services cronie openssl-tool \
        sqlite make clang pkg-config python

From the repository on the PC (`phone` = SSH host):

    ssh phone 'mkdir -p ~/hestia/{app,public,data,secrets,acme}; chmod 700 ~/hestia/{data,secrets}'
    rsync -a --relative server.js storage scripts/invite.js scripts/admin.js package.json package-lock.json phone:hestia/app/
    rsync -a --exclude='*.apk' --exclude='*.ps1' Landing_Hestia/ phone:hestia/public/
    rsync -a --chmod=F600 /path/to/fcm.json phone:hestia/secrets/fcm.json

On the phone. npm 12 blocks install scripts, so `better-sqlite3` is built by
hand (about 3 minutes):

    cd ~/hestia/app && npm ci --omit=dev
    cd node_modules/better-sqlite3
    GYP_DEFINES="android_ndk_path=''" node \
      $PREFIX/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js rebuild --release

Then restart Termux (or `. $PREFIX/etc/profile.d/start-services.sh`) and run
`server/phone/setup-env-and-service.sh` once:

    ssh phone 'bash -s' < server/phone/setup-env-and-service.sh
    ssh phone 'export SVDIR=$PREFIX/var/service; sv-enable hestia'

Limits set there: 50 MiB per file, undelivered data kept 3 days, 512 MiB per
recipient, 5 GiB for the server. Registration is invite-only.

### Invite codes

    rsync --chmod=F700 server/phone/invite.sh phone:hestia/invite.sh
    ssh phone '~/hestia/invite.sh new'        # prints XXXX-XXXX and its expiry
    ssh phone '~/hestia/invite.sh list'       # unused, not expired
    ssh phone '~/hestia/invite.sh del XXXX-XXXX'

A code creates one account and is valid for 3 days. Codes live in the server
database; nothing is restarted. Deleting a code does not touch accounts. The
user types it in the app on the registration screen (case, spaces and dashes do
not matter).

The app has its own "Invite" screen: each account creates codes (also valid
for 3 days), at most 5 active at a time, and sees and revokes only its own. An
administrator has no limit. Only the server can make one:

    ssh phone 'cd ~/hestia/app && node scripts/admin.js add NICKNAME'   # remove, list

## 4. nginx

`server/phone/nginx.conf` expects the certificate of step 7. On a new
installation first use only its port 8080 server without the redirect, get the
certificate, then install the whole file.

    rsync server/phone/nginx.conf phone:/data/data/com.termux/files/usr/etc/nginx/nginx.conf
    ssh phone 'export SVDIR=$PREFIX/var/service; nginx -t && sv-enable nginx'

nginx listens on 8080 (redirect and certificate validation) and 8443 (HTTPS);
Node only on 127.0.0.1:3000.
`/admin` is not published.

## 5. Autostart

Copy `server/phone/termux-boot-start-services` to
`~/.termux/boot/start-services` (mode 700). Keep no other files in that folder:
Termux:Boot runs all of them. TODO: verify with a reboot.

## 6. Router and DNS

* DHCP reservation for the phone's Wi-Fi MAC (192.168.1.113). UPnP and DMZ off.
* Forward TCP 80 -> phone:8080 and TCP 443 -> phone:8443. Never forward 8022.
* DNS: A records `hestiachat.site` and `www` -> 193.32.69.230 (done).
* The public IP 193.32.69.230 is fixed by the provider contract for at least a
  year (from December 2026), so no DNS update script is needed. Check the
  address when the contract is renewed or changed, although the router shows
  the connection type as "Dynamic IP".

## 7. HTTPS (Let's Encrypt, acme.sh, HTTP-01)

Needs ports 80 and 443 forwarded. On the phone:

    git clone --depth 1 https://github.com/acmesh-official/acme.sh ~/hestia/acme.sh-src
    cd ~/hestia/acme.sh-src && bash ./acme.sh --install --nocron --noprofile --home ~/.acme.sh
    A="bash $HOME/.acme.sh/acme.sh"
    # try with --server letsencrypt_test first, then repeat with --force
    $A --issue --server letsencrypt -d hestiachat.site -d www.hestiachat.site \
       -w ~/hestia/acme --keylength ec-256
    mkdir -p ~/hestia/tls && chmod 700 ~/hestia/tls
    $A --install-cert -d hestiachat.site --ecc --key-file ~/hestia/tls/key.pem \
       --fullchain-file ~/hestia/tls/fullchain.pem --reloadcmd "nginx -s reload"

Renewal (daily check by cronie):

    echo "17 4 * * * bash $HOME/.acme.sh/acme.sh --cron --home $HOME/.acme.sh >> $HOME/hestia/acme-cron.log 2>&1" | crontab -
    SVDIR=$PREFIX/var/service sv-enable crond

(`crontab -` replaces the whole crontab.) Check the expiry from the PC:

    echo | openssl s_client -connect hestiachat.site:443 -servername hestiachat.site 2>/dev/null | openssl x509 -noout -enddate

**Home network:** the router does not loop the public address back, so inside
the home Wi-Fi `https://hestiachat.site` does not open.

## Privacy defaults

- Keep `LOG_LEVEL=info`: only `debug` writes who messages or calls whom. Do not leave `debug` on.
- `nginx.conf` has no access log for `/ws` and file transfers; the landing page log and `error_log` stay (errors still include client addresses).
- This server and the app must be updated together: the encrypted message format is V2 and old apps are refused.

## Update the backend

    rsync -a --relative server.js storage scripts/invite.js scripts/admin.js package.json package-lock.json phone:hestia/app/
    ssh phone 'sv restart $PREFIX/var/service/hestia'

Run `npm ci` and the module build again if `package-lock.json` changed.

## Phones with restricted Google services

If a firewall (for example a Magisk module) blocks HTTPS of Google Play
services and leaves only the push port (TCP 5228) open, the app cannot get an
FCM token: logcat shows `fcm token unavailable ... SERVICE_NOT_AVAILABLE` and
the server has no push token for the account, so nothing arrives while the app
is closed. A token the app already has stays in use with the firewall on.

A new token is needed, for example, after reinstalling the app or clearing its
data. To get one:

1. Disable the firewall module and reboot the phone (the rules stay until the
   reboot).
2. Open Hestia, log in if asked, and keep it on screen for a minute.
3. Enable the module again and reboot.

Check: send a message to the phone while Hestia is closed. On the server a
refused push is logged as `[push] send failed for USERID/DEVICE`; successful
ones are not logged at the default log level.

## TODO

Backups and restore, final check from mobile
internet, APK build and download links.
