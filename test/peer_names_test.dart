import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/peer_names.dart';
import 'package:hestia/services/push_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a call push gets the name from this phone', () async {
    SharedPreferences.setMockInitialValues({});
    await PeerNames.save({'u1': 'Alice'});
    const push = PushAction(
      type: PushActionType.incomingCall,
      requestId: 'c1',
      fromUserId: 'u1',
      video: true,
    );
    final named = await FirebasePushService.withCallerName(push);
    expect(named!.fromUsername, 'Alice');
    expect(named.video, isTrue);
    expect(named.requestId, 'c1');
    await PeerNames.clear();
    expect(await PeerNames.nameFor('u1'), isNull);
  });
}
