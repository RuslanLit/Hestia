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
    rsync -a --relative server.js storage package.json package-lock.json phone:hestia/app/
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
    ssh phone '~/hestia/invite.sh new'        # create and print a code
    ssh phone '~/hestia/invite.sh list'
    ssh phone '~/hestia/invite.sh del CODE'

A code is not single-use and does not expire: anyone who has it can register
until it is deleted. `new` and `del` restart the server (a few seconds).

**TODO: the Android app has no invite code field yet**, so nobody can register
from the app while `INVITE_ONLY=true`.

## 4. nginx

    rsync server/phone/nginx.conf phone:/data/data/com.termux/files/usr/etc/nginx/nginx.conf
    ssh phone 'export SVDIR=$PREFIX/var/service; nginx -t && sv-enable nginx'

nginx listens on 8080 (8443 after step 6); Node only on 127.0.0.1:3000.
`/admin` is not published.

## 5. Autostart

Copy `server/phone/termux-boot-start-services` to
`~/.termux/boot/start-services` (mode 700). Keep no other files in that folder:
Termux:Boot runs all of them. TODO: verify with a reboot.

## 6. Router and DNS (TODO: router)

* DHCP reservation for the phone's Wi-Fi MAC.
* Forward TCP 80 -> phone:8080 and TCP 443 -> phone:8443. Never forward 8022.
* DNS: A records `hestiachat.site` and `www` -> 193.32.69.230 (done).
* The public IP 193.32.69.230 is fixed by the provider contract for at least a
  year (from December 2026), so no DNS update script is needed. Check the
  address when the contract is renewed or changed, although the router shows
  the connection type as "Dynamic IP".

## Update the backend

    rsync -a --relative server.js storage package.json package-lock.json phone:hestia/app/
    ssh phone 'sv restart $PREFIX/var/service/hestia'

Run `npm ci` and the module build again if `package-lock.json` changed.

## TODO

HTTPS (acme.sh, renewal), backups and restore, final check from mobile
internet, APK build and download links.
