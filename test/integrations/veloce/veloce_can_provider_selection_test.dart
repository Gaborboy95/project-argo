import 'package:argo/core/runtime/argo_runtime_mode.dart';
import 'package:argo/core/vehicle/vehicle_transport_lifecycle.dart';
import 'package:argo/integrations/veloce/restartable_can_provider.dart';
import 'package:argo/integrations/veloce/socket_can_provider.dart';
import 'package:argo/integrations/veloce/veloce_can_provider_selection.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('production without explicit SocketCAN remains fail-closed', () async {
    var socketCanStarted = false;

    final selection = await selectVeloceCanProvider(
      runtimeMode: ArgoRuntimeMode.production,
      environment: const {},
      startSocketCan: (configuration) async {
        socketCanStarted = true;
        return InMemoryCanProvider();
      },
    );

    expect(selection.source, VeloceCanProviderSource.failClosed);
    expect(selection.provider, isNull);
    expect(selection.transportLifecycle, isA<NoOpVehicleTransportLifecycle>());
    expect(socketCanStarted, isFalse);
  });

  test(
    'production explicitly selects the configured SocketCAN provider',
    () async {
      final provider = InMemoryCanProvider();
      SocketCanConfiguration? startedConfiguration;

      final selection = await selectVeloceCanProvider(
        runtimeMode: ArgoRuntimeMode.production,
        environment: const {
          'VELOCE_CAN_INPUT': 'socketcan',
          'VELOCE_SOCKETCAN_INTERFACE': 'vcan0',
          'VELOCE_CAN_BUS': 'comfort',
        },
        startSocketCan: (configuration) async {
          startedConfiguration = configuration;
          return provider;
        },
      );

      expect(selection.source, VeloceCanProviderSource.socketCan);
      expect(selection.provider, isA<RestartableCanProvider>());
      expect(selection.transportLifecycle, same(selection.provider));
      expect(startedConfiguration?.interfaceName, 'vcan0');
      expect(startedConfiguration?.logicalBus, 'comfort');
      await selection.provider!.close();
    },
  );

  test(
    'listen-only profile disables sends even with a write-enabled environment',
    () async {
      final selection = await selectVeloceCanProvider(
        runtimeMode: ArgoRuntimeMode.production,
        requiresListenOnly: true,
        environment: const {
          'VELOCE_CAN_INPUT': 'socketcan',
          'VELOCE_CAN_WRITE_ENABLED': 'true',
        },
        startSocketCan: (config) async {
          expect(config.requiresListenOnly, isTrue);
          expect(config.writesEnabled, isFalse);
          return InMemoryCanProvider(writesEnabled: config.writesEnabled);
        },
      );
      final provider = selection.provider!;
      addTearDown(provider.close);
      await expectLater(
        provider.send(
          ownerId: 'observer',
          frame: CanFrame(bus: 'comfort', id: 1, data: [1]),
        ),
        throwsA(isA<CanWriteDisabledException>()),
      );
    },
  );

  const multi = {
    'VELOCE_CAN_INPUT': 'socketcan-listen',
    'VELOCE_SOCKETCAN_BUSES': '{"a":{"interface":"can9","ifindex":8},"b":{"interface":"can2","ifindex":7}}',
    'VELOCE_CAN_WRITE_ENABLED': 'true',
  };
  test('two physical channels route independently and restore subscriptions after resume', () async {
    final peers = <String, InMemoryCanProvider>{};
    final selection = await selectVeloceCanProvider(
      runtimeMode: ArgoRuntimeMode.production,
      environment: multi,
      startSocketCan: (c) async {
        expect(c.writesEnabled, isFalse);
        expect(c.requiresListenOnly, isTrue);
        expect(c.expectedInterfaceIndex, c.logicalBus == 'a' ? 8 : 7);
        return peers[c.logicalBus] = InMemoryCanProvider();
      },
    );
    final can = selection.provider!;
    addTearDown(can.close);
    final events = <String>[];
    for (final bus in ['a', 'b']) {
      await can.subscribe(
        ownerId: 'test',
        filter: CanFilter(bus: bus),
        onFrame: (f) {
          events.add(f.bus);
        },
      );
    }
    Future<void> receive() async {
      for (final bus in ['a', 'b']) {
        final frame = CanFrame(bus: bus, id: 1, data: [1]);
        expect(peers[bus]!.inject(frame).matchedSubscriptions, 1);
        expect(
          peers[bus == 'a' ? 'b' : 'a']!.inject(frame).matchedSubscriptions,
          0,
        );
        await peers[bus]!.flush();
        await expectLater(
          can.send(ownerId: 'test', frame: frame),
          throwsA(isA<CanWriteDisabledException>()),
        );
        expect(peers[bus]!.sentHistory, isEmpty);
      }
    }

    await receive();
    await selection.transportLifecycle.quiesce();
    await selection.transportLifecycle.resume();
    await receive();
    expect(events, ['a', 'b', 'a', 'b']);
  });

  test('partial multibus startup closes the first channel', () async {
    final first = InMemoryCanProvider();
    await expectLater(
      selectVeloceCanProvider(
        runtimeMode: ArgoRuntimeMode.production,
        environment: multi,
        startSocketCan: (c) async {
          if (c.logicalBus == 'b') throw StateError('offline');
          return first;
        },
      ),
      throwsStateError,
    );
    expect(
      () => first.inject(CanFrame(bus: 'a', id: 1, data: [0])),
      throwsStateError,
    );
  });

  test('simulation selects a write-disabled in-memory provider', () async {
    final selection = await selectVeloceCanProvider(
      runtimeMode: ArgoRuntimeMode.simulation,
      environment: const {},
    );

    expect(selection.source, VeloceCanProviderSource.simulation);
    expect(selection.provider, same(selection.simulationProvider));
    expect(selection.simulationProvider, isA<InMemoryCanProvider>());
    expect(selection.simulationProvider!.writesEnabled, isFalse);
    expect(selection.transportLifecycle, isA<NoOpVehicleTransportLifecycle>());
    await selection.simulationProvider!.close();
  });

  test('simulation never constructs SocketCAN even when configured', () async {
    var socketCanStarted = false;

    final selection = await selectVeloceCanProvider(
      runtimeMode: ArgoRuntimeMode.simulation,
      environment: const {
        'VELOCE_CAN_INPUT': 'socketcan',
        'VELOCE_SOCKETCAN_INTERFACE': 'can0',
        'VELOCE_CAN_WRITE_ENABLED': 'not-a-boolean',
      },
      startSocketCan: (configuration) async {
        socketCanStarted = true;
        throw StateError('SocketCAN must not start in simulation.');
      },
    );

    expect(socketCanStarted, isFalse);
    expect(selection.source, VeloceCanProviderSource.simulation);
    await selection.simulationProvider!.close();
  });
}
