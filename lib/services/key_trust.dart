import '../models/models.dart';

/// Whether the key the server reports for a contact may be used.
///
/// [pinned] is the first key this device saw, or the one the user accepted
/// later; [verified] is the one the user confirmed by safety number. Any other
/// key means [PeerKeyTrustState.changed]: nothing is sent to it, nothing is
/// accepted from it and no call is made until the user acts.
PeerKeyTrustState peerKeyState({
  required String? current,
  required String? pinned,
  required String? verified,
}) {
  if (current == null || current.isEmpty) {
    return PeerKeyTrustState.missing;
  }
  final accepted = verified ?? pinned;
  if (accepted != null && accepted != current) {
    return PeerKeyTrustState.changed;
  }
  return verified == null
      ? PeerKeyTrustState.untrusted
      : PeerKeyTrustState.verified;
}
