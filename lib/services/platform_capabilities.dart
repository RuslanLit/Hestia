import 'package:flutter/foundation.dart';

enum HestiaPlatform {
  android,
  web,
  linux,
  ios,
  macos,
  other,
}

enum PlatformReleaseStatus {
  production,
  beta,
  experimental,
  unsupported,
}

enum CapabilityStatus {
  supported,
  beta,
  experimental,
  unsupported,
}

class PlatformCapabilityContract {
  const PlatformCapabilityContract({
    required this.platform,
    required this.releaseStatus,
    required this.textMessaging,
    required this.attachments,
    required this.encryptedLocalData,
    required this.voiceCalls,
    required this.videoCalls,
    required this.backgroundIncomingCalls,
    required this.pushNotifications,
    required this.foregroundService,
    required this.wakeUpReliability,
    required this.offlineQueue,
    required this.localNotifications,
    required this.updater,
    required this.installUpdateFlow,
    required this.fileSaveOpen,
    required this.webRtc,
    required this.persistentSockets,
    required this.autoplayRestricted,
    required this.notes,
  });

  final HestiaPlatform platform;
  final PlatformReleaseStatus releaseStatus;
  final CapabilityStatus textMessaging;
  final CapabilityStatus attachments;
  final CapabilityStatus encryptedLocalData;
  final CapabilityStatus voiceCalls;
  final CapabilityStatus videoCalls;
  final CapabilityStatus backgroundIncomingCalls;
  final CapabilityStatus pushNotifications;
  final CapabilityStatus foregroundService;
  final CapabilityStatus wakeUpReliability;
  final CapabilityStatus offlineQueue;
  final CapabilityStatus localNotifications;
  final CapabilityStatus updater;
  final CapabilityStatus installUpdateFlow;
  final CapabilityStatus fileSaveOpen;
  final CapabilityStatus webRtc;
  final CapabilityStatus persistentSockets;
  final bool autoplayRestricted;
  final String notes;
}

class PlatformCapabilities {
  const PlatformCapabilities._();

  static bool get isWeb => kIsWeb;
  static bool get isAndroid =>
      !isWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get isLinux =>
      !isWeb && defaultTargetPlatform == TargetPlatform.linux;
  static bool get isIOS =>
      !isWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get isMacOS =>
      !isWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static HestiaPlatform get currentPlatform {
    if (isWeb) return HestiaPlatform.web;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => HestiaPlatform.android,
      TargetPlatform.iOS => HestiaPlatform.ios,
      TargetPlatform.linux => HestiaPlatform.linux,
      TargetPlatform.macOS => HestiaPlatform.macos,
      _ => HestiaPlatform.other,
    };
  }

  static PlatformCapabilityContract get currentContract =>
      contractFor(currentPlatform);

  static PlatformCapabilityContract contractFor(HestiaPlatform platform) =>
      switch (platform) {
        HestiaPlatform.android => androidContract,
        HestiaPlatform.web => webContract,
        HestiaPlatform.linux => linuxContract,
        HestiaPlatform.ios => iosContract,
        HestiaPlatform.macos => macosContract,
        HestiaPlatform.other => otherContract,
      };

  static bool get supportsLocalNotifications => isAndroid;
  static bool get supportsFirebasePush => isAndroid;
  static bool get supportsApkInstall => isAndroid;
  static bool get supportsForegroundService => isAndroid;
  static bool get supportsIoFilePaths => !isWeb;
  static bool get supportsPersistentAttachments => !isWeb;
  static bool get supportsForegroundFileTransfers =>
      isWeb || supportsPersistentAttachments;
  static bool get supportsForegroundVoiceCalls => isWeb || isAndroid;

  // Browser autoplay policy makes a ringtone unreliable without user input.
  static bool get supportsAutomaticRingtonePlayback => !isWeb;

  // Release-support contracts are declarative only. Existing feature gates
  // above remain the runtime source used by the app for behavior.
  static const androidContract = PlatformCapabilityContract(
    platform: HestiaPlatform.android,
    releaseStatus: PlatformReleaseStatus.production,
    textMessaging: CapabilityStatus.supported,
    attachments: CapabilityStatus.supported,
    encryptedLocalData: CapabilityStatus.supported,
    voiceCalls: CapabilityStatus.supported,
    videoCalls: CapabilityStatus.experimental,
    backgroundIncomingCalls: CapabilityStatus.supported,
    pushNotifications: CapabilityStatus.supported,
    foregroundService: CapabilityStatus.supported,
    wakeUpReliability: CapabilityStatus.supported,
    offlineQueue: CapabilityStatus.supported,
    localNotifications: CapabilityStatus.supported,
    updater: CapabilityStatus.supported,
    installUpdateFlow: CapabilityStatus.supported,
    fileSaveOpen: CapabilityStatus.supported,
    webRtc: CapabilityStatus.supported,
    persistentSockets: CapabilityStatus.supported,
    autoplayRestricted: false,
    notes: 'Primary supported production platform.',
  );

  static const webContract = PlatformCapabilityContract(
    platform: HestiaPlatform.web,
    releaseStatus: PlatformReleaseStatus.beta,
    textMessaging: CapabilityStatus.beta,
    attachments: CapabilityStatus.beta,
    encryptedLocalData: CapabilityStatus.beta,
    voiceCalls: CapabilityStatus.beta,
    videoCalls: CapabilityStatus.experimental,
    backgroundIncomingCalls: CapabilityStatus.unsupported,
    pushNotifications: CapabilityStatus.unsupported,
    foregroundService: CapabilityStatus.unsupported,
    wakeUpReliability: CapabilityStatus.unsupported,
    offlineQueue: CapabilityStatus.supported,
    localNotifications: CapabilityStatus.unsupported,
    updater: CapabilityStatus.unsupported,
    installUpdateFlow: CapabilityStatus.unsupported,
    fileSaveOpen: CapabilityStatus.beta,
    webRtc: CapabilityStatus.beta,
    persistentSockets: CapabilityStatus.beta,
    autoplayRestricted: true,
    notes: 'Foreground-focused beta; browser lifecycle limits apply.',
  );

  static const linuxContract = PlatformCapabilityContract(
    platform: HestiaPlatform.linux,
    releaseStatus: PlatformReleaseStatus.beta,
    textMessaging: CapabilityStatus.beta,
    attachments: CapabilityStatus.beta,
    encryptedLocalData: CapabilityStatus.beta,
    voiceCalls: CapabilityStatus.experimental,
    videoCalls: CapabilityStatus.experimental,
    backgroundIncomingCalls: CapabilityStatus.unsupported,
    pushNotifications: CapabilityStatus.unsupported,
    foregroundService: CapabilityStatus.unsupported,
    wakeUpReliability: CapabilityStatus.experimental,
    offlineQueue: CapabilityStatus.supported,
    localNotifications: CapabilityStatus.unsupported,
    updater: CapabilityStatus.unsupported,
    installUpdateFlow: CapabilityStatus.experimental,
    fileSaveOpen: CapabilityStatus.beta,
    webRtc: CapabilityStatus.experimental,
    persistentSockets: CapabilityStatus.experimental,
    autoplayRestricted: false,
    notes: 'Desktop target for controlled testing; not production.',
  );

  static const iosContract = PlatformCapabilityContract(
    platform: HestiaPlatform.ios,
    releaseStatus: PlatformReleaseStatus.experimental,
    textMessaging: CapabilityStatus.experimental,
    attachments: CapabilityStatus.experimental,
    encryptedLocalData: CapabilityStatus.experimental,
    voiceCalls: CapabilityStatus.experimental,
    videoCalls: CapabilityStatus.experimental,
    backgroundIncomingCalls: CapabilityStatus.unsupported,
    pushNotifications: CapabilityStatus.unsupported,
    foregroundService: CapabilityStatus.unsupported,
    wakeUpReliability: CapabilityStatus.unsupported,
    offlineQueue: CapabilityStatus.supported,
    localNotifications: CapabilityStatus.unsupported,
    updater: CapabilityStatus.unsupported,
    installUpdateFlow: CapabilityStatus.unsupported,
    fileSaveOpen: CapabilityStatus.experimental,
    webRtc: CapabilityStatus.experimental,
    persistentSockets: CapabilityStatus.experimental,
    autoplayRestricted: false,
    notes: 'Scaffolded Apple mobile target; no production distribution.',
  );

  static const macosContract = PlatformCapabilityContract(
    platform: HestiaPlatform.macos,
    releaseStatus: PlatformReleaseStatus.experimental,
    textMessaging: CapabilityStatus.experimental,
    attachments: CapabilityStatus.experimental,
    encryptedLocalData: CapabilityStatus.experimental,
    voiceCalls: CapabilityStatus.experimental,
    videoCalls: CapabilityStatus.experimental,
    backgroundIncomingCalls: CapabilityStatus.unsupported,
    pushNotifications: CapabilityStatus.unsupported,
    foregroundService: CapabilityStatus.unsupported,
    wakeUpReliability: CapabilityStatus.unsupported,
    offlineQueue: CapabilityStatus.supported,
    localNotifications: CapabilityStatus.unsupported,
    updater: CapabilityStatus.unsupported,
    installUpdateFlow: CapabilityStatus.experimental,
    fileSaveOpen: CapabilityStatus.experimental,
    webRtc: CapabilityStatus.experimental,
    persistentSockets: CapabilityStatus.experimental,
    autoplayRestricted: false,
    notes: 'Unsigned desktop target; not notarized or production-ready.',
  );

  static const otherContract = PlatformCapabilityContract(
    platform: HestiaPlatform.other,
    releaseStatus: PlatformReleaseStatus.unsupported,
    textMessaging: CapabilityStatus.unsupported,
    attachments: CapabilityStatus.unsupported,
    encryptedLocalData: CapabilityStatus.unsupported,
    voiceCalls: CapabilityStatus.unsupported,
    videoCalls: CapabilityStatus.unsupported,
    backgroundIncomingCalls: CapabilityStatus.unsupported,
    pushNotifications: CapabilityStatus.unsupported,
    foregroundService: CapabilityStatus.unsupported,
    wakeUpReliability: CapabilityStatus.unsupported,
    offlineQueue: CapabilityStatus.unsupported,
    localNotifications: CapabilityStatus.unsupported,
    updater: CapabilityStatus.unsupported,
    installUpdateFlow: CapabilityStatus.unsupported,
    fileSaveOpen: CapabilityStatus.unsupported,
    webRtc: CapabilityStatus.unsupported,
    persistentSockets: CapabilityStatus.unsupported,
    autoplayRestricted: false,
    notes: 'No Hestia release contract for this platform.',
  );
}
