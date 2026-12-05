import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/l10n/app_localizations.dart';
import 'package:hestia/models/invite_code.dart';
import 'package:hestia/screens/invite_screen.dart';
import 'package:hestia/services/chat_service.dart';

Future<void> serverSends(List<String> codes, int? limit) =>
    ChatService.instance.handleServerMessage(jsonEncode({
      'type': 'invites',
      'invites': [
        for (final code in codes)
          {'code': code, 'expiresAt': DateTime(2030, 1, 8).millisecondsSinceEpoch},
      ],
      'limit': limit,
    }));

Widget app([Locale locale = const Locale('en')]) => MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const InviteScreen(),
    );

bool createEnabled(WidgetTester tester) => tester
    .widget<ButtonStyleButton>(find.ancestor(
      of: find.text('Create code'),
      matching: find.bySubtype<ButtonStyleButton>(),
    ))
    .enabled;

void main() {
  test('a code is shown as XXXX-XXXX', () {
    final invite = InviteCode.fromJson({'code': 'ABCD2345', 'expiresAt': 0});
    expect(invite.display, 'ABCD-2345');
  });

  testWidgets('lists own codes and stops at the limit', (tester) async {
    await tester.pumpWidget(app());
    // Not connected in a test: says so instead of waiting for ever.
    expect(find.text('No server connection.'), findsOneWidget);

    await serverSends(['ABCD2345'], 5);
    await tester.pump();
    expect(find.text('No server connection.'), findsNothing);
    expect(find.text('ABCD-2345'), findsOneWidget);
    expect(find.text('Active codes: 1 of 5'), findsOneWidget);
    expect(createEnabled(tester), isTrue);

    await serverSends(
        ['AAAA2222', 'BBBB2222', 'CCCC2222', 'DDDD2222', 'EEEE2222'], 5);
    await tester.pump();
    expect(createEnabled(tester), isFalse);
  });

  testWidgets('an administrator has no limit', (tester) async {
    await serverSends(
        ['AAAA2222', 'BBBB2222', 'CCCC2222', 'DDDD2222', 'EEEE2222'], null);
    await tester.pumpWidget(app());
    // initState could not ask (no connection); the list is already there.
    await serverSends(['AAAA2222'], null);
    await tester.pump();
    expect(find.text('No limit on active codes.'), findsOneWidget);
    expect(createEnabled(tester), isTrue);
  });

  test('the shared text has the code, the date and the site in every language',
      () async {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = await AppLocalizations.delegate.load(locale);
      final text = l10n.inviteShareText(
          'ABCD-2345', 'https://hestiachat.site', '8.1.2030');
      expect(text, contains('ABCD-2345'), reason: '$locale');
      expect(text, contains('https://hestiachat.site'), reason: '$locale');
      expect(text, contains('8.1.2030'), reason: '$locale');
    }
  });
}
