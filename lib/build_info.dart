/// Short git hash of the commit this build was made from. Set by
/// scripts/build/build_debug_apk.sh (--dart-define=BUILD_HASH=...); empty for
/// a plain `flutter build`.
const buildHash = String.fromEnvironment('BUILD_HASH');

/// "0.6.20+b941445" when the build knows its commit, else "0.6.20+20" (the
/// version code). The server logs this in every "auth ok" line.
String appVersionLabel(String version, String buildNumber) =>
    formatAppVersion(version, buildNumber, buildHash);

String formatAppVersion(String version, String buildNumber, String hash) =>
    hash.isEmpty ? '$version+$buildNumber' : '$version+$hash';
