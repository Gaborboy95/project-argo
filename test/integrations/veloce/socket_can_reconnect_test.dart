import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argo/integrations/veloce/socket_can_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';

// Enable inside a disposable Linux network namespace with vcan support.
void main() {
  test(
    'a passive profile rejects vcan and disabling writes still allows RX',
    () async {
      final name = 'silent$pid';
      final links = await Process.run('ip', ['-j', 'link']);
      expect(
        (jsonDecode(links.stdout as String) as List).map(
          (link) => link['ifname'],
        ),
        ['lo'],
      );
      Future<void> ip(List<String> args) async {
        final result = await Process.run('ip', ['link', ...args]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await ip(['add', name, 'type', 'vcan']);
      addTearDown(() => ip(['del', name]));
      await ip(['set', name, 'up']);
      await expectLater(
        SocketCanProvider.start(
          SocketCanConfiguration(
            interfaceName: name,
            logicalBus: 'test',
            requiresListenOnly: true,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'error',
            contains('LISTEN-ONLY'),
          ),
        ),
      );

      final observer = await SocketCanProvider.start(
        SocketCanConfiguration(interfaceName: name, logicalBus: 'test'),
      );
      addTearDown(observer.close);
      final peer = await SocketCanProvider.start(
        SocketCanConfiguration(
          interfaceName: name,
          logicalBus: 'test',
          writesEnabled: true,
        ),
      );
      addTearDown(peer.close);
      final received = Completer<void>();
      final sentByObserver = <int>[];
      await peer.subscribe(
        ownerId: 'peer',
        filter: CanFilter(bus: 'test'),
        onFrame: (frame) {
          sentByObserver.add(frame.id);
        },
      );
      await observer.subscribe(
        ownerId: 'observer',
        filter: CanFilter(bus: 'test'),
        onFrame: (frame) {
          if (frame.id == 0x321 && !received.isCompleted) received.complete();
        },
      );
      await expectLater(
        observer.send(
          ownerId: 'observer',
          frame: CanFrame(bus: 'test', id: 0x322, data: [1]),
        ),
        throwsA(isA<CanWriteDisabledException>()),
      );
      await peer.send(
        ownerId: 'peer',
        frame: CanFrame(bus: 'test', id: 0x321, data: [1]),
      );
      await received.future.timeout(const Duration(seconds: 2));
      expect(sentByObserver, isNot(contains(0x322)));
    },
    skip: Platform.environment['ARGO_TEST_VCAN'] != '1',
  );

  test('recovers both directions after a CAN interface is recreated', () async {
    final links = await Process.run('ip', ['-j', 'link']);
    final interfaces = jsonDecode(links.stdout as String) as List<Object?>;
    expect(interfaces.map((entry) => (entry as Map)['ifname']), [
      'lo',
    ], reason: 'Run this test in an isolated network namespace.');
    final name = 'argotest$pid';
    Future<void> ip(List<String> args) async {
      final result = await Process.run('ip', ['link', ...args]);
      if (result.exitCode != 0) fail(result.stderr.toString());
    }

    Future<void> createInterface() async {
      await ip(['add', name, 'type', 'vcan']);
      await ip(['set', name, 'up']);
    }

    await createInterface();
    addTearDown(() async {
      if ((await Process.run('ip', ['link', 'show', name])).exitCode == 0) {
        await ip(['del', name]);
      }
    });
    final config = SocketCanConfiguration(
      interfaceName: name,
      logicalBus: 'bench',
      writesEnabled: true,
    );
    final lost = Completer<void>();
    final provider = await SocketCanProvider.start(
      config,
      onError: (_, _) {
        if (!lost.isCompleted) lost.complete();
      },
    );
    addTearDown(provider.close);
    var received = Completer<void>();
    await provider.subscribe(
      ownerId: 'test',
      filter: CanFilter(bus: 'bench'),
      onFrame: (_) {
        if (!received.isCompleted) received.complete();
      },
    );
    final frame = CanFrame(bus: 'bench', id: 0x321, data: [1]);
    final firstPeer = await SocketCanProvider.start(config);
    try {
      await firstPeer.send(ownerId: 'peer', frame: frame);
      await received.future.timeout(const Duration(seconds: 3));
    } finally {
      await firstPeer.close();
    }

    await ip(['del', name]);
    await lost.future.timeout(const Duration(seconds: 3));
    await expectLater(
      provider.send(ownerId: 'test', frame: frame),
      throwsStateError,
    );

    received = Completer<void>();
    await createInterface();
    final peer = await SocketCanProvider.start(config);
    addTearDown(peer.close);
    final reply = Completer<void>();
    await peer.subscribe(
      ownerId: 'peer',
      filter: CanFilter(bus: 'bench'),
      onFrame: (_) {
        if (!reply.isCompleted) reply.complete();
      },
    );
    final deadline = Stopwatch()..start();
    while (!received.isCompleted &&
        deadline.elapsed < const Duration(seconds: 4)) {
      await peer.send(ownerId: 'peer', frame: frame);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(received.isCompleted, isTrue);
    expect(
      reply.isCompleted,
      isFalse,
      reason: 'An offline write was replayed.',
    );
    await provider.send(ownerId: 'test', frame: frame);
    await reply.future.timeout(const Duration(seconds: 3));
  }, skip: Platform.environment['ARGO_TEST_VCAN'] != '1');
}
