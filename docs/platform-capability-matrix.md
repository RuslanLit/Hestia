# Platform Capability Matrix

This document is the release-safety contract for Hestia platform support. It is
declarative only and must not be used to imply runtime behavior that is not
already implemented in code.

Runtime feature gates live in `lib/config.dart` and
`lib/services/platform_capabilities.dart`. Backend behavior, signaling, media,
file transfer, crypto, TURN/STUN, update flow, and Android wake-up behavior are
outside the scope of this document.

## Release Status

| Platform | Release status | Contract |
| --- | --- | --- |
| Android | production | Primary production platform. |
| Web | beta | Foreground-focused browser client with browser lifecycle limits. |
| Linux | beta | Experimental desktop target for controlled testing. |
| iOS | experimental | Scaffolded target; no production distribution contract. |
| macOS | experimental | Unsigned/not-notarized desktop target. |

Status terms:

- `production`: primary supported platform for public release.
- `supported`: expected to work for the stated release scope.
- `beta`: available for testing with known platform limits.
- `experimental`: build or code path exists, but production reliability is not
  promised.
- `unsupported`: not implemented or intentionally disabled for that platform.

## Capability Matrix

| Capability | Android | Web | Linux | iOS | macOS |
| --- | --- | --- | --- | --- | --- |
| Text messaging | supported | beta | beta | experimental | experimental |
| Attachments | supported | beta | beta | experimental | experimental |
| Encrypted local data | supported | beta | beta | experimental | experimental |
| Voice calls | supported | beta | experimental | experimental | experimental |
| Video calls | experimental | experimental | experimental | experimental | experimental |
| Background incoming calls | supported | unsupported | unsupported | unsupported | unsupported |
| Push notifications | supported | unsupported | unsupported | unsupported | unsupported |
| Foreground service | supported | unsupported | unsupported | unsupported | unsupported |
| Wake-up reliability | supported | unsupported | experimental | unsupported | unsupported |
| Offline queue | supported | supported | supported | supported | supported |
| Local notifications | supported | unsupported | unsupported | unsupported | unsupported |
| Updater | supported | unsupported | unsupported | unsupported | unsupported |
| Install/update flow | supported | unsupported | experimental | unsupported | experimental |
| File save/open | supported | beta | beta | experimental | experimental |
| WebRTC support level | supported | beta | experimental | experimental | experimental |
| Persistent sockets | supported | beta | experimental | experimental | experimental |
| Autoplay restrictions | not applicable | restricted | not applicable | not applicable | not applicable |
| Production readiness | production | beta | beta/experimental | experimental | experimental |

## Production, Experimental, And Hidden Features

Production features for the current release contract:

- Android registration/login, contacts, one-to-one messaging, offline queue,
  attachments, local encrypted data, voice calls, FCM push, foreground-service
  fallback, local notifications, diagnostics, and APK update checks.

Experimental features:

- Video calls. The client default is disabled and the backend config may enable
  or disable the feature.
- Linux desktop packaging and runtime behavior.
- macOS unsigned desktop builds.
- iOS development builds.
- Desktop/Web WebRTC beyond foreground testing.

Hidden or disabled features:

- Backup UI is implemented behind `AppConfig.enableBackupUi`, currently
  disabled.
- QR key verification is represented by `AppConfig.enableKeyQrVerification`,
  currently disabled.
- Non-Android push, local notifications, foreground services, and update
  installers are unsupported in the current runtime gates.

## Platform Notes

Android:

- Android 8.0/API 26+ is the primary production target.
- FCM is preferred for incoming call/message wake-up when Google Play Services
  and a valid token are available.
- The foreground-service WebSocket is the Android fallback when FCM is
  unavailable.
- Android force-stop, battery optimization, vendor task managers, and
  full-screen-intent restrictions can still prevent or delay delivery.

Web:

- Web is foreground-focused beta.
- Browser storage, tab suspension, page lifecycle, notification permission,
  media permission, and autoplay policies restrict background delivery and
  ringtone reliability.
- Android FCM, foreground service, APK updater, and native wake-up logic do not
  run on Web.

Linux:

- Linux is a desktop testing target. Flutter can build a bundle, but production
  packaging, signing, desktop notifications, autostart, and background socket
  reliability are not part of the supported contract yet.

iOS/macOS:

- iOS and macOS are scaffolded/experimental.
- Production distribution requires Apple signing, bundle ownership,
  provisioning, and for macOS notarization.
- Android-specific wake-up, FCM data message handling, and foreground-service
  behavior do not apply.

TURN:

- TURN is strongly recommended for reliable WebRTC calls on all platforms.
- STUN-only calls can fail behind mobile carrier NAT, strict NAT, VPNs,
  enterprise Wi-Fi, and firewalls.
