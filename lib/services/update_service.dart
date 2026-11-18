// update_service.dart
// Checks for a new app version and prompts the user to update.
//
// Platforms:
//   Android → manual metadata check only; no in-app APK download/install.
//
// Nothing in this file touches existing chat logic.

import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Config — official Hestia release manifest
// ─────────────────────────────────────────────────────────────────────────────
const String _kVersionUrl = AppConfig.defaultUpdateManifestUrl;

// ─────────────────────────────────────────────────────────────────────────────
// Version manifest returned by the server
// ─────────────────────────────────────────────────────────────────────────────
class _VersionInfo {
  final String version; // e.g. "1.0.2"
  final String build; // e.g. "12"
  final String apkUrl; // direct APK download link (Android only)
  final String downloadUrl; // current-platform installer or release page
  final String notes; // release notes shown in the dialog
  final bool platformAvailable;
  final String unavailableReason;

  const _VersionInfo({
    required this.version,
    required this.build,
    required this.apkUrl,
    required this.downloadUrl,
    required this.notes,
    required this.platformAvailable,
    required this.unavailableReason,
  });

  factory _VersionInfo.fromJson(Map<String, dynamic> j) {
    final platforms = j['platforms'];
    final platform = _platformMetadata(platforms);
    final platformMap =
        platform is Map<String, dynamic> ? platform : <String, dynamic>{};
    final available = platformMap['available'];
    final platformUrl = platformMap['url'] as String?;
    final legacyApkUrl = j['apk_url'] as String? ?? '';
    final legacyDownloadUrl = _legacyDownloadUrl(j);

    return _VersionInfo(
      version: j['version'] as String? ?? '',
      build: (j['build'] as Object?)?.toString() ?? '',
      apkUrl: legacyApkUrl,
      downloadUrl:
          platformUrl?.ifNotEmpty ?? legacyApkUrl.ifNotEmpty ?? legacyDownloadUrl,
      notes: j['notes'] as String? ??
          j['releaseNotesUrl'] as String? ??
          j['release_notes_url'] as String? ??
          '',
      platformAvailable: available is bool ? available : true,
      unavailableReason: platformMap['reason'] as String? ?? '',
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Simple semver comparison  ("1.2.3" > "1.2.2" → true)
// Only handles numeric segments — enough for a simple update system.
// ─────────────────────────────────────────────────────────────────────────────
bool _isNewer(String remote, String current) {
  try {
    final r = remote.split('.').map(int.parse).toList();
    final c = current.split('.').map(int.parse).toList();
    for (var i = 0; i < r.length && i < c.length; i++) {
      if (r[i] > c[i]) return true;
      if (r[i] < c[i]) return false;
    }
    return r.length > c.length;
  } catch (_) {
    return false;
  }
}

bool _isNewerRelease(
  String remoteVersion,
  String remoteBuild,
  String currentVersion,
  String currentBuild,
) {
  if (_isNewer(remoteVersion, currentVersion)) return true;
  if (_isNewer(currentVersion, remoteVersion)) return false;

  final remoteBuildNumber = int.tryParse(remoteBuild);
  final currentBuildNumber = int.tryParse(currentBuild);
  if (remoteBuildNumber == null || currentBuildNumber == null) return false;
  return remoteBuildNumber > currentBuildNumber;
}

String _currentPlatformKey() {
  if (kIsWeb) return 'webStatic';
  if (Platform.isAndroid) return 'android';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linuxAppImage';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isIOS) return 'ios';
  return 'webStatic';
}

Map<String, dynamic>? _platformMetadata(Object? platforms) {
  if (platforms is! Map<String, dynamic>) {
    return null;
  }
  final direct = platforms[_currentPlatformKey()];
  if (direct is Map<String, dynamic>) {
    return direct;
  }
  if (!kIsWeb && Platform.isAndroid) {
    for (final key in const [
      'androidArm64',
      'android',
      'androidArmv7',
      'androidX64',
    ]) {
      final item = platforms[key];
      if (item is Map<String, dynamic> && item['recommended'] == true) {
        return item;
      }
    }
    for (final key in const [
      'androidArm64',
      'android',
      'androidArmv7',
      'androidX64',
    ]) {
      final item = platforms[key];
      if (item is Map<String, dynamic> && item['available'] == true) {
        return item;
      }
    }
  }
  return null;
}

String _legacyDownloadUrl(Map<String, dynamic> j) {
  if (kIsWeb) {
    return j['web_url'] as String? ?? j['downloads_url'] as String? ?? '';
  }
  if (Platform.isAndroid) return j['apk_url'] as String? ?? '';
  if (Platform.isWindows) {
    return j['windows_url'] as String? ?? j['downloads_url'] as String? ?? '';
  }
  if (Platform.isLinux) {
    return j['linux_appimage_url'] as String? ??
        j['downloads_url'] as String? ??
        '';
  }
  if (Platform.isMacOS) {
    return j['macos_dmg_url'] as String? ?? j['downloads_url'] as String? ?? '';
  }
  return j['downloads_url'] as String? ?? '';
}

// ─────────────────────────────────────────────────────────────────────────────
bool get updateChecksSupported => !kIsWeb && Platform.isAndroid;

Future<void> checkForUpdate(BuildContext context) async {
  _log('manual check started');
  if (!updateChecksSupported) {
    _log('check failed reason=unsupported_platform');
    if (context.mounted) {
      await _showMessageDialog(
        context,
        title: context.l10n.checkForUpdates,
        message: context.l10n.updatesUnsupported,
      );
    }
    return;
  }

  try {
    final response = await http
        .get(Uri.parse(_kVersionUrl))
        .timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) {
      _log('check failed reason=http_status_${response.statusCode}');
      if (context.mounted) {
        await _showUnableToCheckDialog(context);
      }
      return;
    }
    _log('latest.json fetched status=${response.statusCode}');

    final info = _VersionInfo.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>);

    final pkg = await PackageInfo.fromPlatform();
    final current = pkg.version;
    final updateAvailable = _isNewerRelease(
      info.version,
      info.build,
      current,
      pkg.buildNumber,
    );
    _log(
      'version comparison current=$current+${pkg.buildNumber} '
      'latest=${info.version}+${info.build} updateAvailable=$updateAvailable',
    );
    _log('update available $updateAvailable');

    if (!info.platformAvailable) {
      _log(
        'check failed reason=platform_unavailable '
        'detail=${info.unavailableReason}',
      );
      if (context.mounted) {
        await _showMessageDialog(
          context,
          title: context.l10n.checkForUpdates,
          message: context.l10n.updatesUnsupported,
        );
      }
      return;
    }

    _log('download URL selected ${_safeUrlForLog(info.downloadUrl)}');
    if (!context.mounted) {
      return;
    }
    if (!updateAvailable) {
      await _showMessageDialog(
        context,
        title: context.l10n.checkForUpdates,
        message: context.l10n.alreadyLatestVersion,
      );
      return;
    }
    await _showUpdateDialog(context, info, pkg);
  } catch (e) {
    _log('check failed reason=${e.runtimeType}');
    if (context.mounted) {
      await _showUnableToCheckDialog(context);
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Update dialog
// ─────────────────────────────────────────────────────────────────────────────
Future<void> _showUpdateDialog(
  BuildContext context,
  _VersionInfo info,
  PackageInfo current,
) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _UpdateDialog(info: info, current: current),
  );
}

Future<void> _showUnableToCheckDialog(BuildContext context) => _showMessageDialog(
      context,
      title: context.l10n.checkForUpdates,
      message: context.l10n.unableToCheckUpdates,
    );

Future<void> _showMessageDialog(
  BuildContext context, {
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.close),
        ),
      ],
    ),
  );
}

class _UpdateDialog extends StatelessWidget {
  final _VersionInfo info;
  final PackageInfo current;
  const _UpdateDialog({required this.info, required this.current});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final safeDownloadUrl = _safeDownloadUrl(info.downloadUrl);
    return AlertDialog(
      title: Row(children: [
        Icon(Icons.system_update, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            l10n.updateAvailable,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.currentVersionLabel('${current.version}+${current.buildNumber}')),
          const SizedBox(height: 6),
          Text(l10n.latestVersionLabel('${info.version}+${info.build}'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          if (info.notes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              l10n.changelog,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(info.notes,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 13,
                )),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton.icon(
          onPressed: safeDownloadUrl == null
              ? null
              : () async {
                  _log('download URL selected ${_safeUrlForLog(safeDownloadUrl)}');
                  await launchUrl(
                    Uri.parse(safeDownloadUrl),
                    mode: LaunchMode.externalApplication,
                  );
                },
          icon: const Icon(Icons.open_in_new),
          label: Text(l10n.download),
        ),
      ],
    );
  }
}

String? _safeDownloadUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || uri.scheme != 'https') {
    return null;
  }
  final host = uri.host.toLowerCase();
  if (host != 'github.com' && host != 'www.github.com') {
    return null;
  }
  if (!uri.path.startsWith('/RuslanLit/Hestia/releases/')) {
    return null;
  }
  return uri.toString();
}

String _safeUrlForLog(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null) {
    return 'invalid';
  }
  return '${uri.scheme}://${uri.host}${uri.path}';
}

void _log(String message) {
  debugPrint('[UpdateService] $message');
}

extension on String {
  String? get ifNotEmpty => isEmpty ? null : this;
}
