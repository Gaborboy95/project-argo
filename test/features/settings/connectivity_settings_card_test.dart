import 'dart:async';
import 'dart:io';

import 'package:argo/core/connectivity/connectivity_preferences.dart';
import 'package:argo/core/connectivity/device_connection_service.dart';
import 'package:argo/core/connectivity/device_hub_models.dart';
import 'package:argo/core/projection/projection_models.dart';
import 'package:argo/core/projection/projection_types.dart';
import 'package:argo/features/settings/device_hub_card.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/settings/json_file_settings_store.dart';

import 'package:argo/core/connectivity/connectivity_service.dart';
import 'package:argo/features/settings/connectivity_settings_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'wireless preference survives busy Wi-Fi and can be set while waiting',
    (tester) async {
      final service = _Connectivity();
      ConnectivitySnapshot radio(
        bool free,
        bool disabled, {
        bool projection = true,
      }) => ConnectivitySnapshot(
        available: true,
        projectionEnabled: projection,
        wirelessAvailable: free,
        wirelessDisabled: disabled,
        enabled: projection && free && !disabled,
      );
      service.state = radio(true, false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ConnectivitySettingsCard(
                service: service,
                mode: ConnectivitySettingsMode.androidAuto,
              ),
            ),
          ),
        ),
      );
      final toggle = find.widgetWithText(
        SwitchListTile,
        'Wireless Android Auto',
      );
      for (final free in [false, true, false]) {
        service.state = radio(free, false);
        service.changes.add(service.state);
        await tester.pump();
        expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
        expect(
          find.text('Waiting for a free projection Wi-Fi interface.'),
          free ? findsNothing : findsOneWidget,
        );
      }
      service.state = radio(false, true);
      service.changes.add(service.state);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(service.decisions, [('enable', 0, true)]);
      service.state = radio(true, false, projection: false);
      service.changes.add(service.state);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      await tester.pumpWidget(const SizedBox());
      await service.changes.close();
    },
  );

  testWidgets(
    'Devices wrapper delegates the inventory and configuration links without connection commands',
    (tester) async {
      final service = _Connectivity()
        ..state = const ConnectivitySnapshot(
          available: true,
          daemonConnected: true,
          phase: 'idle',
          adapter: 'hci0',
          devices: [
            ConnectivityDevice(
              'hci0/AA:00:00:00:00:01',
              'My phone',
              true,
              false,
            ),
          ],
        );
      final hub = _Hub(service);
      var aaSettings = 0;
      var cpSettings = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ConnectivitySettingsCard(
                  service: service,
                  deviceConnections: hub,
                  onAndroidAutoSettings: () => aaSettings++,
                  onCarPlaySettings: () => cpSettings++,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DeviceHubCard), findsOneWidget);
      expect(find.text('My phone'), findsOneWidget);
      expect(find.text('Connect Android Auto'), findsNothing);
      expect(find.text('Connect CarPlay'), findsNothing);
      expect(find.text('Use for Android Auto'), findsNothing);
      expect(service.targets, isEmpty);
      for (final label in ['Android Auto settings', 'CarPlay settings']) {
        final link = find.text(label);
        await tester.ensureVisible(link);
        await tester.pumpAndSettle();
        await tester.tap(link);
        await tester.pumpAndSettle();
      }
      expect((aaSettings, cpSettings), (1, 1));
      expect(service.targets, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await hub.events.close();
      await service.changes.close();
    },
  );

  testWidgets(
    'missing device coordinator does not resurrect independent protocol controls',
    (tester) async {
      final service = _Connectivity();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ConnectivitySettingsCard(service: service)),
        ),
      );
      expect(
        find.text('Device management is unavailable in this session.'),
        findsOneWidget,
      );
      expect(find.text('Connect Android Auto'), findsNothing);
      expect(find.text('Connect CarPlay'), findsNothing);
      expect(service.targets, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await service.changes.close();
    },
  );

  test(
    'saved band restores without enabling wireless or taking over a network',
    () async {
      final dir = await Directory.systemTemp.createTemp('argo-band-test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/settings.json');
      Future<SettingsService> load() => SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: JsonFileSettingsStore(file: file),
      );
      var settings = await load();
      final first = _Connectivity();
      var preferences = ConnectivityPreferences(first, settings);
      await preferences.connectivityCommand('band', target: '2.4ghz');
      await preferences.close();
      await settings.close();
      settings = await load();
      expect(settings.get(AppSettingKeys.connectivityBand), '2.4ghz');
      final second = _Connectivity()
        ..state = const ConnectivitySnapshot(
          available: true,
          daemonConnected: true,
          band: '5ghz',
          adapters: [ConnectivityRadio('hci0', 'Bluetooth')],
          networks: [ConnectivityRadio('wifi0', 'Wi-Fi')],
        );
      preferences = ConnectivityPreferences(second, settings);
      await Future<void>.delayed(Duration.zero);
      expect(second.targets, [('band', '2.4ghz')]);
      await preferences.close();
      await settings.close();
      await first.changes.close();
      await second.changes.close();
    },
  );

  testWidgets(
    'band choice is explicit and active configuration stays visible',
    (tester) async {
      final service = _Connectivity()
        ..state = const ConnectivitySnapshot(
          available: true,
          band: '5ghz',
          apFrequencyMhz: 5745,
          phase: 'streaming',
        );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ConnectivitySettingsCard(
                service: service,
                mode: ConnectivitySettingsMode.androidAuto,
              ),
            ),
          ),
        ),
      );
      expect(service.targets, isEmpty);
      expect(find.textContaining('5745 MHz'), findsOneWidget);
      expect(
        find.textContaining('Band changes apply after Disconnect'),
        findsOneWidget,
      );
      await tester.tap(find.text('5 GHz'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2.4 GHz').last);
      await tester.pumpAndSettle();
      expect(service.targets, [('band', '2.4ghz')]);
      expect(find.textContaining('5745 MHz'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await service.changes.close();
    },
  );

  testWidgets(
    'device hub leaves pairing decisions to the global request overlay',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = _Connectivity();
      final hub = _Hub(service);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: ListView(
              children: [
                ConnectivitySettingsCard(
                  service: service,
                  deviceConnections: hub,
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Confirm match'), findsNothing);
      expect(find.text('Reject'), findsNothing);
      expect(service.decisions, isEmpty);
      service.state = const ConnectivitySnapshot(available: true);
      service.changes.add(service.state);
      hub.events.add(null);
      await tester.pump();
      expect(find.text('Confirm match'), findsNothing);
      expect(find.textContaining('123456'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await hub.events.close();
      await service.changes.close();
    },
  );
}

class _Connectivity implements ConnectivityService {
  ConnectivitySnapshot state = const ConnectivitySnapshot(
    available: true,
    phase: 'idle',
    prompt: PairingPrompt(
      42,
      'hci0/02:00:00:00:00:01',
      'Actual requesting phone',
      'Confirm matching passkey 123456',
    ),
  );
  final changes = StreamController<ConnectivitySnapshot>.broadcast(sync: true);
  final targets = <(String, String)>[];
  final decisions = <(String, int, bool)>[];
  @override
  ConnectivitySnapshot get connectivity => state;
  @override
  Stream<ConnectivitySnapshot> get connectivityChanges => changes.stream;
  @override
  Future<void> connectivityCommand(
    String action, {
    String target = '',
    bool accept = false,
    int prompt = 0,
  }) async {
    targets.add((action, target));
    decisions.add((action, prompt, accept));
  }
}

class _Hub extends Fake implements DeviceConnectionService {
  _Hub(this.backend);
  @override
  final _Connectivity backend;
  final events = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get changes => events.stream;
  @override
  List<DeviceHubDevice> get devices => buildDeviceInventory(
    backend.connectivity,
    const ProjectionSnapshot.disabled(),
  );
  @override
  bool get busy => false;
  @override
  String? get error => null;
  @override
  String get selectedId => '';
  @override
  bool get showAllBluetoothDevices => false;
  @override
  bool get autoConnect => true;
  @override
  ProjectionProtocol? get pairingProtocol => null;
  @override
  ConnectivitySnapshot get connectivity => backend.connectivity;
  @override
  bool get carPlayAvailable => true;
}
