import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argo/core/connectivity/connectivity_service.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:argo/core/projection/projection_models.dart';
import 'package:argo/core/projection/projection_service.dart';
import 'package:argo/core/projection/projection_types.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/json_file_settings_store.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/integrations/projection/projection_media_source.dart';
import 'package:argo/integrations/veloce/argo_host_state_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';
import 'package:veloce_lua_native/veloce_lua_native.dart';

void main() {
  final library = Platform.environment['VELOCE_LUA_LIBRARY'];
  test(
    'native Lua reads current host state, invalidations, reload, permissions and generation cleanup',
    () async {
      final root = await Directory.systemTemp.createTemp('argo-host-lua-');
      final demo = Directory(
        'tool/vehicle_integrations/example-vehicle/plugins/host_media',
      );
      for (final name in ['allowed', 'denied', 'cluster']) {
        final directory = Directory('${root.path}/$name');
        await directory.create();
        final manifest = jsonDecode(
          await File('${demo.path}/manifest.json').readAsString(),
        ) as Map<String, dynamic>;
        if (name == 'cluster') {
          manifest['id'] = 'dev.example.cluster';
          manifest['permissions'] = [
            ...manifest['permissions'] as List,
            'argo.calls.recent.read.v1',
          ];
        }
        if (name == 'denied') {
          manifest['id'] = 'dev.example.denied';
          manifest['permissions'] = ['events', 'logging'];
        }
        await File('${directory.path}/manifest.json')
            .writeAsString(jsonEncode(manifest));
        await File('${directory.path}/main.lua')
            .writeAsString(await File('${demo.path}/main.lua').readAsString());
      }
      final manager = PluginManager(
        pluginRoot: root,
        runtimeFactory: IsolatedNativeLuaRuntimeFactory(libraryPath: library),
        capabilityManager: ArgoHostStateBridge.capabilityManager(),
        loader: ArgoHostStateBridge.loader(),
      );
      final bridge = ArgoHostStateBridge()..register(manager);
      final projection = _Projection();
      final media = CachedMediaSessionService();
      final connectivity = _Connectivity();
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: JsonFileSettingsStore(file: File('${root.path}/settings.json')),
      );
      final source = ProjectionMediaSource(projection, media);
      addTearDown(() async {
        await bridge.close();
        await manager.close();
        await source.close();
        await media.close();
        await projection.close();
        await connectivity.close();
        await settings.close();
        await root.delete(recursive: true);
      });
      const id = 'dev.example.host_media';
      await manager.discover();
      expect(
        manager.pluginRegistry[id]?.state,
        PluginState.running,
        reason: manager.pluginRegistry[id]?.latestError.toString(),
      );
      expect(
        manager.pluginRegistry['dev.example.denied']?.state,
        PluginState.failed,
      );
      expect(
        manager.logManager.recent.any(
          (e) => e.pluginId == id && e.message == 'Host media unavailable',
        ),
        isTrue,
      );
      final route = ProjectionNavigation(
        instruction: 'Turn right',
        road: 'Main Street',
        distanceMeters: 150,
        maneuverType: 'roundabout',
        roundaboutExit: 2,
        remainingDistanceMeters: 3000,
        remainingTimeSeconds: 420,
        destination: 'Station',
        eta: '12:45',
        lanes: [
          ProjectionLane(const [(angle: -90, recommended: false)]),
          ProjectionLane(const [(angle: 0, recommended: true)]),
        ],
      );
      projection.emit('First track', navigation: route);
      Map<String, Object?> read(String generation) =>
          manager.apiRegistry.invoke(
            PluginApiCall(
              pluginId: id,
              generation: generation,
              namespace: 'argo_host',
              method: 'snapshot',
              arguments: const [],
            ),
          ) as Map<String, Object?>;
      final generation = manager.pluginRegistry[id]!.generation!;
      expect(read(generation)['settings'], isEmpty);
      bridge.attach(
        projection,
        media,
        connectivity: connectivity,
        settings: settings,
      );
      final initial = read(generation);
      expect(initial['settings'], {
        'showCameraInReverse': true,
        'androidAutoMapAppearance': 'vehicle',
      });
      expect((initial['media'] as Map)['activeSourceId'], isNotNull);
      expect(initial['navigation'], {
        'instruction': 'Turn right',
        'road': 'Main Street',
        'distanceMeters': 150,
        'maneuverType': 'roundabout',
        'roundaboutExit': 2,
        'remainingDistanceMeters': 3000,
        'remainingTimeSeconds': 420,
        'destination': 'Station',
        'eta': '12:45',
        'rerouting': false,
        'lanes': [
          [
            {'angle': -90, 'recommended': false},
          ],
          [
            {'angle': 0, 'recommended': true},
          ],
        ],
      });
      const disconnectedCalls = {
        'connected': false,
        'deviceName': null,
        'states': <String>[],
      };
      expect(initial['calls'], disconnectedCalls);
      final hints = <PluginEvent>[];
      final hintSub = manager.eventBus.subscribe(
        ownerId: 'test.host.hints',
        topic: ArgoHostStateBridge.topic,
        handler: hints.add,
      );
      addTearDown(hintSub.cancel);
      projection.emit('Second track');
      projection.emit('Final track');
      expect(read(generation)['navigation'], isNull);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await manager.eventBus.flush();
      expect(hints, hasLength(1));
      expect(hints.single.data, isEmpty);
      expect(
        manager.logManager.recent.any(
          (e) => e.pluginId == id && e.message.contains('Final track'),
        ),
        isTrue,
      );
      final before = read(generation)['revision'];
      projection.emit('Final track');
      expect(read(generation)['revision'], before);
      await settings.set(AppSettingKeys.showAllBluetoothDevices, true);
      expect(read(generation)['revision'], before);
      hints.clear();
      await settings.set(AppSettingKeys.showCameraInReverse, false);
      await settings.set(AppSettingKeys.androidAutoMapAppearance, 'night');
      final updated = read(generation);
      expect(updated['settings'], {
        'showCameraInReverse': false,
        'androidAutoMapAppearance': 'night',
      });
      expect(updated['revision'], greaterThan(before as int));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await manager.eventBus.flush();
      expect(hints.single.data, isEmpty);
      // An untrusted event cannot replace protected host state or trigger duplicate content logging.
      final logs = manager.logManager.recent
          .where((e) => e.pluginId == id)
          .length;
      manager.eventBus.publish(ArgoHostStateBridge.topic, {'title': 'forged'});
      await manager.eventBus.flush();
      expect(
        manager.logManager.recent.where((e) => e.pluginId == id).length,
        logs,
      );
      await manager.reloadPlugin(id);
      final nextGeneration = manager.pluginRegistry[id]!.generation!;
      expect(nextGeneration, isNot(generation));
      expect(
        () => read(generation),
        throwsA(isA<StalePluginCallbackException>()),
      );
      expect(
        manager.logManager.recent.lastWhere((e) => e.pluginId == id).message,
        contains('Final track'),
      );
      // HFP can update independently of projection. Only call states and the
      // connected device's display name are part of the plugin contract.
      const callEntries = [
        {'state': 'active', 'number': '+15550100123', 'name': 'Fixture caller'},
        {'state': 'waiting', 'number': '+15550100456'},
      ];
      const devices = [
        ConnectivityDevice('hci0/AA:BB:CC:DD:EE:FF', 'Bench phone', true, true),
      ];
      const calls = {
        'phase': 'connected',
        'device': 'hci0/aa_bb_cc_dd_ee_ff',
        'calls': callEntries,
      };
      connectivity.emit(
        const ConnectivitySnapshot(
          daemonConnected: true,
          devices: devices,
          calls: calls,
        ),
      );
      Object? recents(String plugin) => manager.apiRegistry.invoke(
        PluginApiCall(
          pluginId: plugin,
          generation: manager.pluginRegistry[plugin]!.generation!,
          namespace: 'argo_host',
          method: 'recent_calls',
          arguments: const [],
        ),
      );
      const cluster = 'dev.example.cluster';
      expect(() => recents(id), throwsA(isA<Exception>()));
      void setBook(String kind, {bool connected = true, bool failed = false}) {
        connectivity.emit(
          ConnectivitySnapshot(
            daemonConnected: connected,
            devices: devices,
            calls: {
              ...calls,
              'phonebook': {
                'kind': kind,
                'failed': failed,
                'entries': [
                  {
                    'name': 'History fixture',
                    'numbers': ['+1555001'],
                  },
                  {
                    'name': 'Unnamed contact',
                    'numbers': ['+1555002'],
                  },
                ],
              },
            },
          ),
        );
      }

      setBook('contacts');
      expect(recents(cluster), {'status': 'unloaded'});
      setBook('recent', failed: true);
      expect(recents(cluster), {'status': 'unavailable'});
      setBook('recent', connected: false);
      expect(recents(cluster), {'status': 'offline'});
      setBook('recent');
      expect(recents(cluster), {
        'status': 'ready',
        'entries': ['History fixture', '+1555002'],
      });
      expect(
        jsonEncode(read(nextGeneration)),
        isNot(contains('History fixture')),
      );
      final withCalls = read(nextGeneration);
      expect(withCalls['calls'], {
        'connected': true,
        'deviceName': 'Bench phone',
        'states': ['active', 'waiting'],
      });
      final encoded = jsonEncode(withCalls);
      expect(encoded, isNot(contains('+15550100')));
      expect(encoded, isNot(contains('Fixture caller')));
      connectivity.emit(
        const ConnectivitySnapshot(devices: devices, calls: calls),
      );
      expect(read(nextGeneration)['calls'], disconnectedCalls);
      connectivity.emit(
        ConnectivitySnapshot(
          daemonConnected: true,
          devices: devices,
          calls: {...calls, 'phase': 'disconnected'},
        ),
      );
      expect(read(nextGeneration)['calls'], disconnectedCalls);
      projection.emit(
        'Final track',
        navigation: const ProjectionNavigation(rerouting: true),
      );
      expect((read(nextGeneration)['navigation'] as Map)['rerouting'], isTrue);
      final staleMedia = media.current;
      projection.emitDisconnected();
      final delayed = media.register('delayed-fixture')
        ..publish(1, staleMedia.sources);

      expect((read(nextGeneration)['media'] as Map)['sources'], isEmpty);
      expect(read(nextGeneration)['navigation'], isNull);
      expect(read(nextGeneration)['phones'], isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await manager.eventBus.flush();
      expect(
        manager.logManager.recent.lastWhere((e) => e.pluginId == id).message,
        'Host media disconnected',
      );
      delayed.close();
      final bluetooth = media.register('bluetooth');
      bluetooth.publish(1, [
        const MediaSourceState(
          id: 'bluetooth:test',
          kind: MediaSourceKind.bluetooth,
          deviceId: 'bluez:device',
          sessionId: 'bluetooth:test',
          details: MediaDetails(
            title: 'Bluetooth track',
            artworkPath: '/private/daemon-owned-cover.img',
            playback: MediaPlaybackState.playing,
          ),
          revision: 1,
          updatedAtMs: 1,
          commands: ['play', 'pause'],
        ),
      ]);
      media.reflectSelection('bluetooth:test');
      final musicSources =
          (read(nextGeneration)['media'] as Map)['sources'] as List;
      expect((musicSources.single as Map)['sourceKind'], 'bluetooth');
      expect((musicSources.single as Map)['title'], 'Bluetooth track');
      expect((musicSources.single as Map)['hasArtwork'], isTrue);
      expect(
        jsonEncode(read(nextGeneration)),
        isNot(contains('/private/daemon-owned-cover.img')),
      );
      expect((musicSources.single as Map)['commands'], ['play', 'pause']);
      bluetooth.close();
      await manager.unloadPlugin(id);
      expect(
        () => read(nextGeneration),
        throwsA(isA<StalePluginCallbackException>()),
      );
      final remainingLogs = manager.logManager.recent
          .where((e) => e.pluginId == id)
          .length;
      projection.emit('After unload');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await manager.eventBus.flush();
      expect(
        manager.logManager.recent.where((e) => e.pluginId == id).length,
        remainingLogs,
      );
    },
    skip: library == null
        ? 'Set VELOCE_LUA_LIBRARY for the native Lua exercise.'
        : false,
  );
}

final class _Projection implements ProjectionService {
  ProjectionSnapshot _current = ProjectionSnapshot(backendAvailable: false);
  final _changes = StreamController<ProjectionSnapshot>.broadcast(sync: true);
  @override
  ProjectionSnapshot get current => _current;
  @override
  Stream<ProjectionSnapshot> get changes => _changes.stream;
  void emit(String title, {ProjectionNavigation? navigation}) {
    const device = ProjectionDevice(
      id: 'synthetic-device',
      displayName: 'Synthetic phone',
      protocol: ProjectionProtocol.androidAuto,
      transport: ProjectionTransport.usb,
    );
    _current = ProjectionSnapshot(
      backendAvailable: true,
      activeSessionId: 'synthetic-session',
      sessions: [
        ProjectionSession(
          id: 'synthetic-session',
          device: device,
          state: ProjectionSessionState.streaming,
          metadata: ProjectionSessionMetadata(
            revision: title.hashCode & 0xffff,
            updatedAtMs: 1700000000000,
            navigation: navigation,
            media: MediaDetails(
              title: title,
              artist: 'Synthetic artist',
              playback: MediaPlaybackState.playing,
            ),
          ),
        ),
      ],
    );
    _changes.add(_current);
  }

  void emitDisconnected() {
    _current = ProjectionSnapshot(backendAvailable: true);
    _changes.add(_current);
  }

  @override
  Future<void> close() => _changes.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Connectivity extends Fake implements ConnectivityService {
  @override
  ConnectivitySnapshot connectivity = const ConnectivitySnapshot();
  final _changes = StreamController<ConnectivitySnapshot>.broadcast(sync: true);
  @override
  Stream<ConnectivitySnapshot> get connectivityChanges => _changes.stream;
  void emit(ConnectivitySnapshot snapshot) {
    connectivity = snapshot;
    _changes.add(snapshot);
  }

  Future<void> close() => _changes.close();
}
