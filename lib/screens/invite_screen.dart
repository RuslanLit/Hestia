import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../l10n/l10n.dart';
import '../models/invite_code.dart';
import '../services/chat_service.dart';
import '../services/system_channel.dart';

/// Create, share and revoke one-time invite codes.
class InviteScreen extends StatefulWidget {
  const InviteScreen({super.key});

  @override
  State<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<InviteScreen> {
  final _chat = ChatService.instance;
  late bool _offline;

  @override
  void initState() {
    super.initState();
    _chat.addListener(_refresh);
    _offline = !_chat.requestInvites();
  }

  @override
  void dispose() {
    _chat.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      if (_chat.invites != null) _offline = false;
    });
  }

  void _send(bool Function() request) {
    final sent = request();
    setState(() => _offline = !sent);
  }

  Future<void> _share(InviteCode invite) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final text = l10n.inviteShareText(
      invite.display,
      AppConfig.officialWebsite,
      _date(invite.expiresAt),
    );
    if (await SystemChannel.shareText(text)) return;
    // No system share menu (web, desktop).
    await Clipboard.setData(ClipboardData(text: text));
    messenger.showSnackBar(SnackBar(content: Text(l10n.inviteCopied)));
  }

  String _date(DateTime date) =>
      MaterialLocalizations.of(context).formatShortDate(date.toLocal());

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final invites = _chat.invites;
    final limit = _chat.inviteLimit;
    final full = invites != null && limit != null && invites.length >= limit;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.invite)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(l10n.inviteIntro),
          const SizedBox(height: 16),
          if (_offline) ...[
            Text(l10n.inviteOffline),
            TextButton(
              onPressed: () => _send(_chat.requestInvites),
              child: Text(l10n.refresh),
            ),
          ] else if (invites == null)
            const Center(child: CircularProgressIndicator()),
          if (invites != null) ...[
            FilledButton.icon(
              onPressed: full ? null : () => _send(_chat.createInvite),
              icon: const Icon(Icons.add),
              label: Text(l10n.inviteCreate),
            ),
            const SizedBox(height: 8),
            Text(
              limit == null
                  ? l10n.inviteUnlimited
                  : l10n.inviteLimitInfo(invites.length, limit),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (invites.isEmpty) Text(l10n.inviteNone),
            for (final invite in invites)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: SelectableText(invite.display),
                subtitle:
                    Text(l10n.inviteValidUntil(_date(invite.expiresAt))),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l10n.inviteShare,
                      icon: const Icon(Icons.share),
                      onPressed: () => _share(invite),
                    ),
                    IconButton(
                      tooltip: l10n.revoke,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () =>
                          _send(() => _chat.revokeInvite(invite.code)),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
