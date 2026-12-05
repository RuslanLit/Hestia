/// A one-time registration code this account created.
class InviteCode {
  const InviteCode({required this.code, required this.expiresAt});

  factory InviteCode.fromJson(Map<String, dynamic> json) => InviteCode(
        code: json['code'] as String? ?? '',
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          (json['expiresAt'] as num?)?.toInt() ?? 0,
        ),
      );

  /// Eight characters, as stored on the server.
  final String code;
  final DateTime expiresAt;

  /// As shown to people: XXXX-XXXX.
  String get display => code.length == 8
      ? '${code.substring(0, 4)}-${code.substring(4)}'
      : code;
}
