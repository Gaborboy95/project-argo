import 'dart:async';

import 'package:argo/core/connectivity/connectivity_service.dart';

class PhoneFixture implements ConnectivityService {
  static const phone = 'hci0/11:22:33:44:55:66';
  final changes = StreamController<ConnectivitySnapshot>.broadcast(sync: true);
  final commands = <(String, String)>[];
  bool connected = true;
  int operation = 0;
  List<Map<String, dynamic>> active = [];
  Map<String, dynamic> book = {};
  @override
  ConnectivitySnapshot get connectivity => ConnectivitySnapshot(
    daemonConnected: connected,
    available: connected,
    adapter: 'hci0',
    devices: const [ConnectivityDevice(phone, 'Test phone', true, true)],
    calls: {
      'phase': connected ? 'connected' : 'disconnected',
      'device': phone,
      'calls': active,
      'operation': operation,
      'phonebook': book,
    },
  );
  @override
  Stream<ConnectivitySnapshot> get connectivityChanges => changes.stream;
  @override
  Future<void> connectivityCommand(
    String action, {
    String target = '',
    bool accept = false,
    int prompt = 0,
  }) async {
    commands.add((action, target));
    operation = prompt;
    changes.add(connectivity);
  }
}
