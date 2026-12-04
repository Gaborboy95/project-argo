import 'dart:io';

import 'package:argo/app/argo_environment.dart';
import 'package:argo/core/camera/camera_service.dart';
import 'package:argo/core/connectivity/device_connection_service.dart';
import 'package:argo/app/navigation/app_module.dart';
import 'package:argo/app/navigation/app_module_registry.dart';
import 'package:argo/app/shell/app_shell.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:argo/core/services/service_registry.dart';
import 'package:argo/features/projection/projection_input_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:argo/core/audio/audio_service.dart';
import 'package:argo/core/audio/in_memory_audio_backend.dart';
import 'package:argo/core/audio/audio_types.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/settings/settings_store.dart';
import 'package:argo/integrations/veloce/vehicle_audio_control_bridge.dart';
import 'package:argo/integrations/veloce/vehicle_input_bridge.dart';
import 'package:argo/integrations/veloce/vehicle_settings_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';

void main() {
  late _Fixture fixture;

  setUp(() async => fixture = await _Fixture.create());
  tearDown(() => fixture.close());

  test(
    'only the active integration can write the two menu preferences',
    () async {
      final subscription = bindVehicleSettings(
        eventBus: fixture.bus,
        authorizer: fixture.bridge.authorizer,
        settings: fixture.settings,
        diagnostics: fixture.diagnostics,
      );
      addTearDown(subscription.cancel);
      Future<void> send(Object? payload, [String? source]) async {
        fixture.bus.publish(
          'argo.host.setting.set.v1',
          payload,
          sourcePluginId: source,
        );
        await fixture.bus.flush();
      }

      fixture.registerAuthorized();
      const cameraOff = {'setting': 'showCameraInReverse', 'value': false};
      final before = fixture.settings.snapshot;
      await send(cameraOff);
      await send(cameraOff, 'unrelated.plugin');
      for (final data in [
        ['showCameraInReverse', false],
        {'setting': 'showCameraInReverse'},
        {'setting': 'showCameraInReverse', 'value': 'false'},
        {...cameraOff, 'extra': true},
        {'setting': 'androidAutoMapAppearance', 'value': 'invalid'},
        {'setting': 'androidAutoMapAppearance', 'value': false},
        {'setting': AppSettingKeys.showAllBluetoothDevices.id, 'value': true},
      ]) {
        await send(data, fixture.pluginId);
      }
      expect(fixture.settings.snapshot, before);

      await send(cameraOff, fixture.pluginId);
      expect(fixture.settings.get(AppSettingKeys.showCameraInReverse), isFalse);
      for (final mode in ['phone', 'day', 'night', 'vehicle']) {
        await send({
          'setting': 'androidAutoMapAppearance',
          'value': mode,
        }, fixture.pluginId);
        expect(
          fixture.settings.get(AppSettingKeys.androidAutoMapAppearance),
          mode,
        );
      }
      fixture.loaded.clear();
      await send({
        'setting': 'showCameraInReverse',
        'value': true,
      }, fixture.pluginId);
      expect(fixture.settings.get(AppSettingKeys.showCameraInReverse), isFalse);
    },
  );

  test('input actions require the selected plugin, bounded data and an attached shell', () async {
    final input = VehicleInputBridge(
      eventBus: fixture.bus,
      authorizer: fixture.bridge.authorizer,
      diagnostics: fixture.diagnostics,
    );
    addTearDown(input.close);
    final delivered = <(VehicleInputAction, int)>[];
    Future<void> receive(VehicleInputAction action, int detents) async =>
        delivered.add((action, detents));
    input.attach(receive);
    fixture.registerAuthorized();
    Future<void> publish(Object? payload, [String? id]) async {
      fixture.bus.publish('controls.action.v1', payload, sourcePluginId: id);
      await fixture.bus.flush();
    }

    await publish({'action': 'next'});
    await publish({'action': 'voice'}, 'other.plugin');
    for (final payload in [
      {'action': 'rotary', 'detents': 0},
      {'action': 'rotary', 'detents': -17},
      {'action': 'rotary', 'detents': 1.5},
      {'action': 'rotary'},
      {'action': 'back', 'detents': 1},
      {'action': 'setVolume'},
    ]) {
      await publish(payload, fixture.pluginId);
    }
    await publish({'action': 'select'}, fixture.pluginId);
    await publish({'action': 'rotary', 'detents': -2}, fixture.pluginId);
    input.detach(receive);
    await publish({'action': 'voice'}, fixture.pluginId);
    expect(delivered, [
      (VehicleInputAction.select, 0),
      (VehicleInputAction.rotary, -2),
    ]);
  });

  testWidgets(
    'steering traverses visible controls, selects media and respects global modals',
    (tester) async {
      final bridge = VehicleInputBridge(
        eventBus: fixture.bus,
        authorizer: fixture.bridge.authorizer,
        diagnostics: fixture.diagnostics,
      );
      addTearDown(bridge.close);
      fixture.registerAuthorized();
      final focus = [FocusNode(), FocusNode(), FocusNode()];
      for (final node in focus) {
        addTearDown(node.dispose);
      }
      final activations = <int>[];
      final commands = <String>[];
      final media = CachedMediaSessionService();

      final provider = media.register(
        'test',
        select: (_) async {},
        execute: (source, command) async =>
            commands.add('${source.id}/$command'),
      );
      provider.publish(1, [
        for (final id in ['first', 'selected'])
          MediaSourceState(
            id: id,
            kind: MediaSourceKind.local,
            deviceId: id,
            sessionId: id,
            details: const MediaDetails(),
            revision: 1,
            updatedAtMs: 0,
            commands: const ['next'],
          ),
      ]);
      await media.selectSource('selected');
      final hub = _CyclingHub();
      final services = ServiceRegistry()
        ..register<DeviceConnectionService>(hub)
        ..register<CameraService>(_ReadyCamera())
        ..register(fixture.settings)
        ..register(bridge)
        ..register<MediaSessionService>(media);
      final environment = ArgoEnvironment(
        services: services,
        moduleRegistry: AppModuleRegistry()
          ..register(
            AppModule(
              id: 'camera',
              label: 'Camera',
              icon: Icons.videocam,
              builder: (_, _) => const Text('Rear image'),
            ),
          )
          ..register(
            AppModule(
              id: 'home',
              label: 'Home',
              icon: Icons.home,
              builder: (_, _) => Row(
                children: [
                  for (var index = 0; index < focus.length; index++)
                    TextButton(
                      focusNode: focus[index],
                      onPressed: () => activations.add(index),
                      child: Text('Action $index'),
                    ),
                ],
              ),
            ),
          ),
      );
      Widget host(bool blocked) => MaterialApp(
        home: ProjectionInputScope(
          active: true,
          blocked: blocked,
          child: AppShell(environment: environment),
        ),
      );
      Future<void> send(Map<String, Object> payload) async {
        await tester.runAsync(() async {
          fixture.bus.publish(
            'controls.action.v1',
            payload,
            sourcePluginId: fixture.pluginId,
          );
          await fixture.bus.flush();
        });
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(host(false));
      focus.first.requestFocus();
      await tester.pumpAndSettle();
      await send({'action': 'rotary', 'detents': 2});
      expect(focus.last.hasPrimaryFocus, isTrue);
      await send({'action': 'select'});
      expect(activations, [2]);
      await send({'action': 'next'});
      expect(commands, ['selected/next']);
      await send({'action': 'cycleSession'});
      expect(hub.cycles, 1);
      await tester.tap(find.byTooltip('Apps'));
      await tester.pumpAndSettle();
      await send({'action': 'cycleSession'});
      expect(hub.cycles, 1);
      await send({'action': 'back'});
      await tester.tap(find.byTooltip('Camera'));
      await tester.pumpAndSettle();
      expect(find.text('Rear image'), findsOneWidget);
      await send({'action': 'cycleSession'});
      expect(hub.cycles, 1);
      await tester.pumpWidget(host(true));
      await send({'action': 'cycleSession'});
      expect(hub.cycles, 1);
      await send({'action': 'next'});
      await send({'action': 'select'});
      expect(commands, ['selected/next']);
      expect(activations, [2]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await media.close();
      // Finish controller futures in the widget test clock that queued them.
      await fixture.settings.close();
      await bridge.close();
    },
  );

  test('rejects anonymous audio commands', () async {
    final initial = fixture.audio.current.masterVolume;
    await fixture.publish();
    expect(fixture.audio.current.masterVolume, initial);
    expect(fixture.diagnostics.latest?.message, contains('anonymous'));
  });

  test('rejects unrelated plugins', () async {
    final initial = fixture.audio.current.masterVolume;
    await fixture.publish(sourcePluginId: 'unrelated.plugin');
    expect(fixture.audio.current.masterVolume, initial);
    expect(fixture.diagnostics.latest?.message, contains('unauthorized'));
  });

  test('accepts running plugin inside selected integration', () async {
    fixture.registerAuthorized();
    final initial = fixture.audio.current.masterVolume;
    await fixture.publish(sourcePluginId: fixture.pluginId);
    expect(fixture.audio.current.masterVolume, closeTo(initial + .05, .000001));
  });

  test('mute and source commands have fixed safe effects', () async {
    fixture.registerAuthorized();
    await fixture.audio.registerSource(
      AudioSource(id: 'source.one', role: AudioSourceRole.media),
    );
    await fixture.audio.registerSource(
      AudioSource(id: 'source.two', role: AudioSourceRole.media),
    );

    await fixture.publish(
      topic: VehicleAudioControlBridge.muteToggleTopic,
      sourcePluginId: fixture.pluginId,
    );
    await fixture.publish(
      topic: VehicleAudioControlBridge.sourceNextTopic,
      sourcePluginId: fixture.pluginId,
    );
    expect(fixture.audio.current.muted, isTrue);
    expect(fixture.audio.current.selectedSource, 'source.one');
  });

  test('close removes every Veloce event subscription', () async {
    expect(
      fixture.bus.subscriptionCountFor('argo.vehicle-audio-control-bridge'),
      5,
    );
    await fixture.bridge.close();
    expect(
      fixture.bus.subscriptionCountFor('argo.vehicle-audio-control-bridge'),
      0,
    );
  });
}

final class _Fixture {
  _Fixture._({
    required this.root,
    required this.pluginDirectory,
    required this.bus,
    required this.registry,
    required this.diagnostics,
    required this.settings,
    required this.audio,
    required this.bridge,
  });

  final Directory root;
  final Directory pluginDirectory;
  final PluginEventBus bus;
  final PluginRegistry registry;
  final DiagnosticsService diagnostics;
  final SettingsService settings;
  final DefaultAudioService audio;
  final VehicleAudioControlBridge bridge;
  final loaded = <String>{};
  String get pluginId => 'example.audio-policy';

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('argo-audio-bridge-');
    final pluginDirectory = Directory.fromUri(
      root.uri.resolve('plugins/audio/'),
    );
    await pluginDirectory.create(recursive: true);
    final bus = PluginEventBus();
    final registry = PluginRegistry();
    final diagnostics = DiagnosticsService();
    final settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: _MemoryStore(),
    );
    final audio = await DefaultAudioService.start(
      backend: InMemoryAudioBackend(),
      settings: settings,
      diagnostics: diagnostics,
    );
    late _Fixture fixture;
    final bridge = await VehicleAudioControlBridge.start(
      eventBus: bus,
      pluginRegistry: registry,
      isPluginLoaded: (id) => fixture.loaded.contains(id),
      activeIntegrationPluginRoot: Directory.fromUri(
        root.uri.resolve('plugins/'),
      ),
      audio: audio,
      diagnostics: diagnostics,
    );
    fixture = _Fixture._(
      root: root,
      pluginDirectory: pluginDirectory,
      bus: bus,
      registry: registry,
      diagnostics: diagnostics,
      settings: settings,
      audio: audio,
      bridge: bridge,
    );
    return fixture;
  }

  void registerAuthorized() {
    registry.put(
      PluginRecord(
        directoryPath: pluginDirectory.path,
        manifest: PluginManifest(
          id: pluginId,
          name: pluginId,
          version: const SemanticVersion(major: 1, minor: 0, patch: 0),
          apiVersion: '1',
          entrypoint: 'main.lua',
          permissions: const [],
        ),
        state: PluginState.running,
        enabled: true,
      ),
    );
    loaded.add(pluginId);
  }

  Future<void> publish({
    String topic = VehicleAudioControlBridge.volumeUpTopic,
    String? sourcePluginId,
  }) async {
    bus.publish(topic, const {}, sourcePluginId: sourcePluginId);
    await bus.flush();
  }

  Future<void> close() async {
    await bridge.close();
    await audio.close();
    await settings.close();
    await bus.close();
    await registry.close();
    await root.delete(recursive: true);
  }
}

final class _MemoryStore implements SettingsStore {
  var document = SettingsDocument();
  @override
  Future<SettingsDocument> read() async => document;
  @override
  Future<void> write(SettingsDocument document) async =>
      this.document = document;
}

class _CyclingHub extends Fake implements DeviceConnectionService {
  int cycles = 0;
  @override
  Future<void> cycleProjectionSession() async => cycles++;
}

class _ReadyCamera extends Fake implements CameraService {
  @override
  CameraSnapshot get current => const CameraSnapshot(
    available: true,
    devices: [
      CameraDevice(
        stableId: 'rear',
        displayName: 'Rear',
        currentVideoNode: 'test',
      ),
    ],
    assignments: {CameraRole.rear: 'rear'},
  );
  @override
  Stream<CameraSnapshot> get changes => const Stream.empty();
  @override
  Future<void> start(CameraRole role) async {}
  @override
  Future<void> stop() async {}
}
