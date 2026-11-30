import 'dart:async';

import 'package:argo/core/media/media_state.dart';
import 'package:argo/core/projection/in_memory_projection_backend.dart';
import 'package:argo/core/projection/projection_models.dart';
import 'package:argo/core/projection/projection_service.dart';
import 'package:argo/core/projection/projection_types.dart';

import 'package:argo/app/argo_environment.dart';
import 'package:argo/app/navigation/app_module.dart';
import 'package:argo/app/navigation/app_module_registry.dart';
import 'package:argo/app/shell/app_shell.dart';
import 'package:argo/core/camera/camera_presentation_policy.dart';
import 'package:argo/core/camera/camera_service.dart';
import 'package:argo/core/services/service_registry.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/vehicle/vehicle_data_service.dart';
import 'package:argo/core/vehicle/vehicle_data_point.dart';
import 'package:argo/core/vehicle/vehicle_signal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/camera/camera_test.dart' show MemoryCameraSettings;
import 'camera_navigation_test.dart' show CameraFixture;

class NormalizedVehicle implements VehicleDataService {
  final _events = StreamController<VehicleDataPoint<Object?>>.broadcast(
    sync: true,
  );
  int _sequence = 0;
  @override
  Map<String, VehicleDataPoint<Object?>> get snapshot => {};
  @override
  VehicleDataPoint<T>? current<T>(VehicleSignal<T> signal) => null;
  @override
  Stream<VehicleDataPoint<T>> watch<T>(
    VehicleSignal<T> signal, {
    bool emitCurrent = false,
  }) => _events.stream
      .where((point) => point.key == signal.key)
      .map(
        (point) => VehicleDataPoint(
          key: point.key,
          value: signal.decode(point.value),
          timestamp: point.timestamp,
          sequence: point.sequence,
        ),
      );
  void emit<T>(VehicleSignal<T> signal, T value) {
    _events.add(
      VehicleDataPoint(
        key: signal.key,
        value: value,
        timestamp: DateTime.now(),
        sequence: ++_sequence,
      ),
    );
  }

  Future<void> close() => _events.close();
}

// These widget tests model a continuously reporting vehicle. Keep each sample
// valid across widget pumps; the policy tests cover real freshness deadlines.
void main() {
  testWidgets(
    'reverse owns presentation until release and then uses newest explicit navigation',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: MemoryCameraSettings(),
      );
      await settings.set(AppSettingKeys.showCameraInReverse, false);
      final vehicle = NormalizedVehicle(), camera = CameraFixture();
      final automatic = CameraPresentationService(
        vehicle,
        settings: settings,
        policy: CameraPresentationPolicy(
          hold: Duration.zero,
          maxAge: const Duration(minutes: 1),
        ),
      );
      final services = ServiceRegistry()
        ..register(settings)
        ..register<CameraService>(camera)
        ..register<CameraPresentationService>(automatic);
      final modules = AppModuleRegistry();
      for (final id in ['home', 'camera', 'settings']) {
        modules.register(
          AppModule(
            id: id,
            label: id,
            icon: Icons.circle,
            builder: (_, _) => Text('$id content'),
          ),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          home: AppShell(
            environment: ArgoEnvironment(
              services: services,
              moduleRegistry: modules,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('home content'), findsOneWidget);
      vehicle.emit(CameraVehicleSignals.reverse, true);
      await tester.pumpAndSettle();
      expect(find.text('home content'), findsOneWidget);
      await settings.set(AppSettingKeys.showCameraInReverse, true);
      await tester.pumpAndSettle();
      expect(find.text('camera content'), findsOneWidget);
      await settings.set(AppSettingKeys.showCameraInReverse, false);
      await tester.pumpAndSettle();
      expect(find.text('home content'), findsOneWidget);
      await settings.set(AppSettingKeys.showCameraInReverse, true);
      await tester.pumpAndSettle();
      expect(find.text('camera content'), findsOneWidget);
      vehicle.emit(CameraVehicleSignals.reverse, false);
      await tester.pumpAndSettle();
      expect(find.text('home content'), findsOneWidget);
      vehicle.emit(CameraVehicleSignals.reverse, true);
      await tester.pumpAndSettle();
      expect(find.text('camera content'), findsOneWidget);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('camera content'), findsOneWidget);
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      vehicle.emit(CameraVehicleSignals.reverse, true);
      await tester.pumpAndSettle();
      expect(find.text('camera content'), findsOneWidget);
      vehicle.emit(CameraVehicleSignals.reverse, false);
      await tester.pumpAndSettle();
      expect(find.text('home content'), findsOneWidget);
      expect(settings.get(AppSettingKeys.lastModule), 'home');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      unawaited(automatic.close());
      unawaited(vehicle.close());
      unawaited(camera.close());
      await settings.close();
      await tester.pumpAndSettle();
    },
  );
  for (final protocol in ProjectionProtocol.values) {
    for (final change in ['unchanged', 'failed', 'replacement']) {
      testWidgets(
        '$protocol reverse preserves ownership across $change projection',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 960);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final settings = await SettingsService.load(
            schema: AppSettingKeys.createSchema(),
            store: MemoryCameraSettings(),
          );
          final vehicle = NormalizedVehicle(), camera = CameraFixture();
          final automatic = CameraPresentationService(
            vehicle,
            policy: CameraPresentationPolicy(
              hold: Duration.zero,
              maxAge: const Duration(minutes: 1),
            ),
          );
          ProjectionSnapshot snapshot(
            String id,
            ProjectionSessionState state,
          ) => ProjectionSnapshot(
            backendAvailable: true,
            activeSessionId: id,
            sessions: [
              ProjectionSession(
                id: id,
                device: ProjectionDevice(
                  id: 'phone',
                  displayName: 'Phone',
                  protocol: protocol,
                  transport: ProjectionTransport.usb,
                ),
                state: state,
                metadata: const ProjectionSessionMetadata(
                  revision: 1,
                  updatedAtMs: 1,
                  shortcuts: {
                    ProjectionInputButton.openNavigation,
                    ProjectionInputButton.navigationGuidance,
                  },
                ),
                videoStreams: [
                  if (state == ProjectionSessionState.streaming)
                    ProjectionVideoStream(
                      id: 'main',
                      sessionId: id,
                      role: ProjectionVideoRole.main,
                      codec: ProjectionVideoCodec.h264,
                      width: 1280,
                      height: 720,
                      framesPerSecond: 30,
                      presentationRevision: 1,
                    ),
                ],
              ),
            ],
          );
          final backend = InMemoryProjectionBackend(
            initial: snapshot('original', ProjectionSessionState.ready),
          );
          final projection = _DirectProjectionService(backend);
          final services = ServiceRegistry()
            ..register(settings)
            ..register<CameraService>(camera)
            ..register<CameraPresentationService>(automatic)
            ..register<ProjectionService>(projection);
          final modules = AppModuleRegistry();
          for (final id in ['home', 'camera', 'media']) {
            modules.register(
              AppModule(
                id: id,
                label: id,
                icon: Icons.circle,
                builder: (_, _) => Text('$id content'),
              ),
            );
          }
          await tester.pumpWidget(
            MaterialApp(
              home: AppShell(
                environment: ArgoEnvironment(
                  services: services,
                  moduleRegistry: modules,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final shortcutLabel = protocol == ProjectionProtocol.androidAuto
              ? 'Open navigation'
              : 'Navigation guidance';
          VoidCallback? priorShortcut;
          if (change == 'unchanged') {
            backend.emit(
              snapshot('original', ProjectionSessionState.streaming),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('Apps'));
            await tester.pumpAndSettle();
            priorShortcut = tester
                .widget<OutlinedButton>(
                  find.ancestor(
                    of: find.text(shortcutLabel),
                    matching: find.bySubtype<OutlinedButton>(),
                  ),
                )
                .onPressed!;
          }
          vehicle.emit(CameraVehicleSignals.reverse, true);
          await tester.pumpAndSettle();
          if (priorShortcut != null) {
            expect(find.text(shortcutLabel), findsNothing);
            priorShortcut();
            await tester.pump();
            expect(backend.buttons, isEmpty);
          }
          projection.activations.clear();
          if (change == 'failed') {
            backend.emit(snapshot('original', ProjectionSessionState.failed));
          }
          if (change == 'replacement') {
            backend.emit(snapshot('replacement', ProjectionSessionState.ready));
          }
          await tester.pumpAndSettle();
          expect(find.text('camera content'), findsOneWidget);
          expect(projection.activations, isEmpty);
          vehicle.emit(CameraVehicleSignals.reverse, false);
          await tester.pumpAndSettle();
          expect(
            find.text(change == 'unchanged' ? 'home content' : 'media content'),
            findsOneWidget,
          );
          expect(
            projection.activations,
            change == 'unchanged' ? ['original'] : isEmpty,
          );
          await tester.pumpWidget(const SizedBox());
          unawaited(automatic.close());
          unawaited(vehicle.close());
          unawaited(camera.close());
          unawaited(projection.close());
          await settings.close();
          await tester.pumpAndSettle();
        },
      );
    }
  }
  test('steering wheel values cannot enter road-wheel overlay contract; PDC requires measured region', () {
    expect(
      () => CameraVehicleSignals.roadWheelAngle.decode(4.0),
      throwsFormatException,
    );
    expect(
      () => CameraVehicleSignals.pdcObservations.decode([
        {'distance_m': 0.3},
      ]),
      throwsFormatException,
    );
    expect(
      CameraVehicleSignals.pdcObservations.decode([
        {
          'measured_vehicle_m': [1.0, 0.2, 0.3],
          'region': 'front_left_sensor',
        },
      ]).single['measured_vehicle_m'],
      [1.0, 0.2, 0.3],
    );
  });
}

final class _DirectProjectionService implements ProjectionService {
  _DirectProjectionService(this.backend);
  final InMemoryProjectionBackend backend;
  Completer<void>? hold, activationHold;
  final activations = <String>[];
  final connections = <String>[];
  final visibility = <(String, bool)>[];
  @override
  ProjectionSnapshot get current => backend.current;
  @override
  Stream<ProjectionSnapshot> get changes => backend.changes;
  @override
  Future<void> activate(String sessionId) async {
    activations.add(sessionId);
    await activationHold?.future;
  }

  @override
  Future<void> close() => backend.close();
  @override
  Future<void> connect(String deviceId) async {
    connections.add(deviceId);
  }

  @override
  Future<void> disconnect(String sessionId) => backend.disconnect(sessionId);
  @override
  Future<void> sendButton(
    String sessionId,
    ProjectionInputButton button, {
    required bool pressed,
  }) => backend.sendButton(sessionId, button, pressed: pressed);
  @override
  Future<void> sendRotary(String sessionId, int detents) =>
      backend.sendRotary(sessionId, detents);
  @override
  Future<void> sendTouch(String sessionId, ProjectionTouch touch) async {
    await backend.sendTouch(sessionId, touch);
    if (touch.phase == ProjectionTouchPhase.down) await hold?.future;
  }

  @override
  Future<void> setVideoVisibility(String streamId, bool visible) async {
    visibility.add((streamId, visible));
  }
}
