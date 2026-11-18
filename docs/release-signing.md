# Android Release Signing

Hestia uses the production Android application id `site.hestiachat.app`.
This intentionally differs from the earlier development id `com.example.hestia`.
That means production APKs install as a new app compared to older development
builds. This is acceptable now because public in-app update continuity has not
been established yet.

## Generate a Keystore

Create the keystore outside git-controlled source, for example:

```bash
mkdir -p "$HOME/.hestia/android-signing"
keytool -genkeypair \
  -v \
  -keystore "$HOME/.hestia/android-signing/hestia-release.jks" \
  -storetype JKS \
  -keyalg RSA \
  -keysize 4096 \
  -validity 10000 \
  -alias hestia-release
```

Keep this file backed up securely. Losing it means future APKs cannot update
existing installs signed by that certificate.

## Create `android/key.properties`

Create `android/key.properties` locally:

```properties
storeFile=/absolute/path/to/hestia-release.jks
storePassword=your-keystore-password
keyAlias=hestia-release
keyPassword=your-key-password
```

The Gradle setup also accepts these environment variables as value fallbacks
when `android/key.properties` exists:

```text
HESTIA_ANDROID_STORE_FILE
HESTIA_ANDROID_STORE_PASSWORD
HESTIA_ANDROID_KEY_ALIAS
HESTIA_ANDROID_KEY_PASSWORD
```

## Never Commit Secrets

Do not commit:

- `android/key.properties`
- `android/app/key.properties`
- `*.jks`
- `*.keystore`
- `*.p12`
- `*.pfx`
- `*.pem`
- `*.key`
- `android/local.properties`
- generated APK/AAB files
- Firebase service account files
- `android/app/google-services.json`

These files are ignored by the repository, but always check `git status` before
publishing.

## Build Production APKs

Run the preflight first:

```bash
npm run check:release-signing
```

Then build split APKs:

```bash
flutter build apk --release --split-per-abi
```

or use the helper:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build/build_android_apk.ps1
```

Debug builds do not require `android/key.properties`. Release builds must have
complete signing credentials and will fail if the file is missing.

## Update Continuity

Future APK updates can install over an existing Hestia APK only when all of
these remain true:

- the `applicationId` stays `site.hestiachat.app`
- the APK is signed with the same signing certificate
- `versionCode` is higher than the installed version
- the APK ABI is compatible with the device

Do not enable in-app updates until release signing, artifact naming, checksum
validation, and ABI selection are stable.
