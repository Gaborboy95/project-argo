import 'package:argo/core/climate/climate_service.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/app/app.dart';
import 'package:argo/app/shell/dashboard_dock.dart';
import 'package:argo/app/shell/dashboard_geometry.dart';
import 'package:argo/app/shell/dashboard_climate.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:argo/integrations/projection/projection_media_source.dart';

import 'dart:async';

import 'package:argo/core/connectivity/connectivity_service.dart';

import '../../fixtures/phone_fixture.dart';

import 'package:argo/core/projection/in_memory_projection_backend.dart';
import 'package:argo/core/projection/projection_models.dart';
import 'package:argo/core/projection/projection_service.dart';
import 'package:argo/core/projection/projection_types.dart';
import 'package:argo/features/projection/projection_view.dart';
import 'package:argo/features/projection/projection_page.dart';
import 'package:argo/features/projection/projection_input_scope.dart';
import 'package:argo/features/projection/projection_presentation_scope.dart';
import 'package:argo/app/argo_environment.dart';
import 'package:argo/app/navigation/app_module.dart';
import 'package:argo/app/navigation/app_module_registry.dart';
import 'package:argo/app/shell/app_shell.dart';
import 'package:argo/core/services/service_registry.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/settings/settings_store.dart';
import 'package:argo/features/media/media_page.dart';
import 'package:argo/core/projection/projection_touch_mapper.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'foreground projection hides duplicate guidance and split view restores it',
    (tester) async {
      final phone = PhoneFixture();
      addTearDown(phone.changes.close);
      final backend = InMemoryProjectionBackend();
      final service = _DirectProjectionService(backend);
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: _GeometryStore(),
      );
      final modules = AppModuleRegistry();
      for (final id in ['home', 'settings', 'camera']) {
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
              services: ServiceRegistry()
                ..register(settings)
                ..register<ConnectivityService>(phone)
                ..register<ProjectionService>(service),
              moduleRegistry: modules,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      backend.emit(
        _liveSnapshot(
          metadata: const ProjectionSessionMetadata(
            revision: 1,
            updatedAtMs: 1,
            navigation: ProjectionNavigation(
              instruction: 'Take the next exit',
              distanceMeters: 400,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final cue = find.text('400 m · Take the next exit');
      expect(cue, findsNothing);
      final dock = tester.getRect(find.byType(DashboardDock));
      phone.active = [
        {'id': 'fixture-call', 'state': 'incoming', 'name': 'Test caller'},
      ];
      phone.changes.add(phone.connectivity);
      await tester.pumpAndSettle();
      final slot = find.byKey(const ValueKey('dashboard-call-slot'));
      expect(slot, findsOneWidget);
      expect(tester.getRect(slot).bottom, lessThan(dock.top));
      expect(find.text('Incoming call'), findsOneWidget);
      expect(cue, findsNothing);
      await tester.tap(find.byTooltip('Answer'));
      await tester.pumpAndSettle();
      expect(phone.commands.single, ('callsAnswer', 'fixture-call'));
      phone.active = [];
      phone.changes.add(phone.connectivity);
      await tester.pumpAndSettle();
      expect(slot, findsNothing);
      expect(find.byTooltip('Expand media'), findsOneWidget);
      await tester.tap(find.byTooltip('Media strip'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Expand media'), findsNothing);
      expect(cue, findsNothing);
      final car = find.byTooltip('Settings');
      final handle = find.byKey(const ValueKey('app-handle-settings'));
      bool homeInputBlocked() => tester
          .widget<ProjectionInputScope>(
            find
                .ancestor(
                  of: find.text('home content'),
                  matching: find.byType(ProjectionInputScope),
                )
                .first,
          )
          .blocked;
      expect(homeInputBlocked(), isFalse);
      final pull = await tester.startGesture(tester.getCenter(car));
      await pull.moveBy(const Offset(0, -95));
      await tester.pump();
      expect(homeInputBlocked(), isTrue);
      expect(tester.getTopLeft(handle).dy, closeTo(dock.top - 95, 1));
      await pull.cancel();
      await tester.pumpAndSettle();
      expect(homeInputBlocked(), isFalse);
      expect(handle, findsNothing);
      await tester.drag(car, const Offset(0, -130));
      await tester.pumpAndSettle();
      final draggedTop = tester.getTopLeft(handle).dy;
      expect(draggedTop, greaterThan(0));
      expect(homeInputBlocked(), isTrue);
      expect(service.visibility, isEmpty);
      await tester.tap(car);
      await tester.pumpAndSettle();
      await tester.tap(car);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(handle).dy, draggedTop);
      expect(find.text('settings content'), findsOneWidget);
      expect(cue, findsOneWidget);
      expect(tester.getRect(cue).bottom, lessThan(dock.top));
      backend.emit(_liveSnapshot());
      await tester.pumpAndSettle();
      expect(cue, findsNothing);
      expect(find.text('settings content'), findsOneWidget);
      expect(tester.getRect(find.byType(DashboardDock)), dock);
      expect(service.visibility, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await service.close();
      await settings.close();
    },
  );

  testWidgets('Apps sends only advertised shortcuts to the visible phone', (
    tester,
  ) async {
    final backend = InMemoryProjectionBackend();
    final service = _DirectProjectionService(backend);
    final settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: _GeometryStore(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          environment: ArgoEnvironment(
            services: ServiceRegistry()
              ..register(settings)
              ..register<ProjectionService>(service),
            moduleRegistry: AppModuleRegistry()
              ..register(
                AppModule(
                  id: 'home',
                  label: 'Home',
                  icon: Icons.home,
                  builder: (_, _) => const SizedBox(),
                ),
              )
              ..register(
                AppModule(
                  id: 'media',
                  label: 'Media',
                  icon: Icons.music_note,
                  builder: (_, _) => const SizedBox(),
                ),
              ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> showPhone(
      String id,
      ProjectionProtocol protocol,
      Set<ProjectionInputButton> shortcuts, {
      bool focused = true,
    }) async {
      backend.emit(
        ProjectionSnapshot(
          backendAvailable: true,
          activeSessionId: id,
          sessions: [
            ProjectionSession(
              id: id,
              state: ProjectionSessionState.streaming,
              device: ProjectionDevice(
                id: id,
                displayName: 'Phone',
                protocol: protocol,
                transport: ProjectionTransport.usb,
              ),
              metadata: ProjectionSessionMetadata(
                revision: 1,
                updatedAtMs: 1,
                shortcuts: shortcuts,
              ),
              videoStreams: [
                ProjectionVideoStream(
                  id: 'main',
                  sessionId: id,
                  role: ProjectionVideoRole.main,
                  codec: ProjectionVideoCodec.h264,
                  width: 1280,
                  height: 720,
                  framesPerSecond: 30,
                  focused: focused,
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> openApps() async {
      await tester.tap(find.byTooltip('Apps'));
      await tester.pumpAndSettle();
    }

    const aa = ProjectionProtocol.androidAuto, cp = ProjectionProtocol.carPlay;
    const nav = ProjectionInputButton.openNavigation,
        media = ProjectionInputButton.openMedia;
    const guidance = ProjectionInputButton.navigationGuidance;
    await openApps();
    expect(find.text('Open navigation'), findsNothing);
    await showPhone('android', aa, {nav, guidance});
    expect(find.text('Open navigation'), findsOneWidget);
    expect(find.text('Open phone media'), findsNothing);
    expect(find.text('Navigation guidance'), findsNothing);
    await showPhone('android', aa, {nav, media}, focused: false);
    expect(find.text('Open navigation'), findsNothing);
    await showPhone('android', aa, {nav, media});
    await tester.tap(find.text('Open phone media'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close apps'), findsNothing);
    expect(service.buttonEvents, [
      ('android', media, true),
      ('android', media, false),
    ]);
    await openApps();
    service.buttonHold = Completer<void>();
    await tester.tap(find.text('Open navigation'));
    await tester.pumpAndSettle();
    await showPhone('iphone', cp, {
      nav,
      guidance,
      ProjectionInputButton.zoomOut,
    });
    service.buttonHold!.complete();
    await tester.pumpAndSettle();
    expect(service.buttonEvents.last, ('android', nav, false));
    await openApps();
    expect(find.text('Open navigation'), findsNothing);
    await tester.tap(find.text('Navigation guidance'));
    await tester.pumpAndSettle();
    expect(service.buttonEvents.sublist(4), [
      ('iphone', guidance, true),
      ('iphone', guidance, false),
    ]);
    await openApps();
    await tester.tap(find.text('Zoom out'));
    await tester.pumpAndSettle();
    expect(service.buttonEvents.last, (
      'iphone',
      ProjectionInputButton.zoomOut,
      false,
    ));
    await openApps();
    await tester.tap(find.text('Media'));
    await tester.pumpAndSettle();
    await openApps();
    expect(find.text('Navigation guidance'), findsNothing);
    expect(service.activations, isEmpty);
    expect(service.connections, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await service.close();
    await settings.close();
  });

  testWidgets(
    'waiting status stays above a taller player and long failures scroll',
    (tester) async {
      final backend = InMemoryProjectionBackend(
        initial: ProjectionSnapshot(backendAvailable: true),
      );
      final service = _DirectProjectionService(backend);
      const reserve = 100.0;
      Widget page({String? error}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              key: const ValueKey('waiting-viewport'),
              width: 320,
              height: 290,
              child: ProjectionPresentationScope(
                waiting: false,
                error: error,
                bottomOverlayHeight: reserve,
                child: ProjectionPage(projection: service),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      final viewport = tester.getRect(
        find.byKey(const ValueKey('waiting-viewport')),
      );
      expect(
        tester.getRect(find.text('Connect Android Auto or CarPlay')).bottom,
        lessThan(viewport.bottom - reserve),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        page(error: List.filled(12, 'Reconnect the selected phone.').join(' ')),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await backend.close();
    },
  );

  testWidgets('Home activates an unselected replacement; Media does not', (
    tester,
  ) async {
    final backend = InMemoryProjectionBackend(
      initial: ProjectionSnapshot(backendAvailable: true),
    );
    final service = _DirectProjectionService(backend);
    final settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: _GeometryStore(),
    );
    final modules = AppModuleRegistry()
      ..register(
        AppModule(
          id: 'home',
          label: 'Home',
          icon: Icons.home,
          builder: (_, _) => ProjectionPage(projection: service),
        ),
      )
      ..register(
        AppModule(
          id: 'media',
          label: 'Media',
          icon: Icons.music_note,
          builder: (_, _) => const SizedBox(),
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          environment: ArgoEnvironment(
            services: ServiceRegistry()
              ..register(settings)
              ..register<ProjectionService>(service),
            moduleRegistry: modules,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ProjectionSnapshot connected(String id) => ProjectionSnapshot(
      backendAvailable: true,
      sessions: [
        ProjectionSession(
          id: id,
          state: ProjectionSessionState.ready,
          device: const ProjectionDevice(
            id: 'phone',
            displayName: 'iPhone',
            protocol: ProjectionProtocol.carPlay,
            transport: ProjectionTransport.usb,
          ),
        ),
      ],
    );
    backend.emit(connected('first'));
    await tester.pumpAndSettle();
    expect(service.activations, ['first']);
    backend.emit(ProjectionSnapshot(backendAvailable: false));
    await tester.pump();
    backend.emit(connected('replacement'));
    await tester.pumpAndSettle();
    expect(service.activations, ['first', 'replacement']);
    await tester.tap(find.byTooltip('Apps'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Media'));
    await tester.pumpAndSettle();
    backend.emit(connected('hidden-replacement'));
    await tester.pumpAndSettle();
    expect(service.activations, ['first', 'replacement']);
    await tester.pumpWidget(const SizedBox());
    await service.close();
    await settings.close();
  });
  testWidgets(
    'IHS emits a platform-view layer with matching ID and maps input once',
    (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          calls.add(call);
          return call.method == 'create' ? (call.arguments as Map)['id'] : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final backend = InMemoryProjectionBackend(initial: _liveSnapshot());
      final service = _DirectProjectionService(backend);
      final stream = ProjectionVideoStream(
        id: 'main',
        sessionId: 'session',
        role: ProjectionVideoRole.main,
        codec: ProjectionVideoCodec.h264,
        width: 1280,
        height: 720,
        framesPerSecond: 30,
      );
      Widget page(double width) => MaterialApp(
        home: Center(
          child: SizedBox(
            width: width,
            height: width * 720 / 1280,
            child: ProjectionView(
              service: service,
              sessionId: 'session',
              stream: stream,
            ),
          ),
        ),
      );
      await tester.pumpWidget(page(320));
      await tester.pumpAndSettle();
      final create =
          calls.singleWhere((call) => call.method == 'create').arguments as Map;
      final id = create['id'];
      expect(create['viewType'], ProjectionView.viewType);
      expect(create['width'], 320.0); // Logical size, despite DPR 2.
      expect(create['height'], 180.0);
      final crop = ByteData.sublistView(create['params'] as Uint8List);
      expect(crop.lengthInBytes, 20);
      expect(crop.getUint32(0), 0x41525657);
      expect(crop.getUint32(4), 1);
      expect(
        [for (var i = 0; i < 6; i++) crop.getUint16(8 + i * 2)],
        [1280, 720, 0, 0, 0, 0],
      );
      expect(
        tester.layers.whereType<PlatformViewLayer>().map(
          (layer) => layer.viewId,
        ),
        [id],
      );
      expect(tester.layers.whereType<TextureLayer>(), isEmpty);

      await tester.pumpWidget(page(300));
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'create'), hasLength(1));
      final resize =
          calls.lastWhere((call) => call.method == 'resize').arguments as Map;
      expect(resize, {'id': id, 'width': 300.0, 'height': 168.75});

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ProjectionView)),
      );
      await gesture.up();
      await tester.pump();

      expect(backend.touches.map((touch) => touch.phase), [
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.up,
      ]);
      expect(backend.touches.first.x, closeTo(0.5, 0.01));
      expect(calls.where((call) => call.method == 'touch'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
      await backend.close();
    },
  );

  testWidgets('portrait projection sends held drag moves without repainting', (
    tester,
  ) async {
    final stream = _portraitStream();
    final backend = InMemoryProjectionBackend(
      initial: _liveSnapshot(stream: stream),
    );
    final service = _DirectProjectionService(backend);
    await tester.pumpWidget(_gesturePage(service, stream: stream));
    final gesture = await tester.startGesture(
      const Offset(350, 300),
      pointer: 42,
    );
    await tester.idle();
    await gesture.moveTo(const Offset(375, 315));
    await tester.idle();
    // No pump: native projection video must not gate phone input on a Flutter
    // repaint, and the phone needs MOVE before the contact is lifted.
    expect(backend.touches.map((t) => t.phase), [
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.move,
    ]);
    await gesture.moveTo(const Offset(425, 330));
    await tester.idle();
    await gesture.up();
    await tester.idle();
    expect(backend.touches.map((t) => t.phase), [
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.move,
      ProjectionTouchPhase.move,
      ProjectionTouchPhase.up,
    ]);
    expect(backend.touches.map((t) => t.pointerId), everyElement(42));
    for (final (index, point) in const [
      Offset(.3, .5),
      Offset(.4, .55),
      Offset(.6, .6),
      Offset(.6, .6),
    ].indexed) {
      expect(backend.touches[index].x, closeTo(point.dx, .0001));
      expect(backend.touches[index].y, closeTo(point.dy, .0001));
    }
    await tester.pumpWidget(const SizedBox());
    await backend.close();
  });

  testWidgets(
    'pinch motion survives contact transitions and transport backpressure',
    (tester) async {
      final stream = _portraitStream();
      final backend = InMemoryProjectionBackend(
        initial: _liveSnapshot(stream: stream),
      );
      final service = _DirectProjectionService(backend)
        ..hold = Completer<void>();
      await tester.pumpWidget(
        _gesturePage(service, stream: stream, inputDiagnostics: true),
      );
      final first = await tester.startGesture(
        const Offset(350, 300),
        pointer: 1001,
      );
      await first.moveTo(const Offset(325, 300));
      final second = await tester.startGesture(
        const Offset(450, 300),
        pointer: 969,
      );
      await first.moveTo(const Offset(300, 300));
      await second.moveTo(const Offset(475, 300));
      await second.moveTo(const Offset(487.5, 300));
      await first.up();
      await second.moveTo(const Offset(500, 300));
      await second.up();
      expect(backend.touches, hasLength(1));
      service.hold!.complete();
      await tester.idle();
      expect(backend.touches.map((t) => t.phase), [
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.move,
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.move,
        ProjectionTouchPhase.move,
        ProjectionTouchPhase.up,
        ProjectionTouchPhase.move,
        ProjectionTouchPhase.up,
      ]);
      expect(backend.touches.map((t) => t.pointerId), [
        1001,
        1001,
        969,
        1001,
        969,
        1001,
        969,
        969,
      ]);
      for (final (index, x) in const [
        .3,
        .2,
        .7,
        .1,
        .85,
        .1,
        .9,
        .9,
      ].indexed) {
        expect(backend.touches[index].x, closeTo(x, .0001));
        expect(backend.touches[index].y, closeTo(.5, .0001));
      }
      await tester.pumpWidget(const SizedBox());
      await backend.close();
    },
  );

  testWidgets('accepted pointers end outside content and later gestures work', (
    tester,
  ) async {
    final backend = InMemoryProjectionBackend(initial: _liveSnapshot());
    final service = _DirectProjectionService(backend);
    await tester.pumpWidget(_gesturePage(service));
    final outside = await tester.startGesture(
      const Offset(210, 170),
      pointer: 1,
    );
    await outside.up();
    expect(backend.touches, isEmpty);
    final inside = await tester.startGesture(
      const Offset(400, 300),
      pointer: 2,
    );
    await inside.moveTo(const Offset(10, 10));
    await inside.up();
    await tester.pump();
    expect(backend.touches.map((t) => t.phase), [
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.up,
    ]);
    expect(backend.touches.last.x, backend.touches.first.x);
    final next = await tester.startGesture(const Offset(400, 300), pointer: 3);
    await next.moveTo(const Offset(10, 10));
    await next.cancel();
    await tester.pump();
    final again = await tester.startGesture(const Offset(400, 300), pointer: 4);
    await again.up();
    await tester.pump();
    expect(backend.touches.map((t) => t.phase), [
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.up,
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.cancel,
      ProjectionTouchPhase.down,
      ProjectionTouchPhase.up,
    ]);
    // Hover/secondary mouse presses do not create remote touches.
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.addPointer(location: const Offset(400, 300));
    await mouse.down(const Offset(400, 300));
    await mouse.up();
    await tester.pump();
    expect(backend.touches, hasLength(6));
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox());
    await backend.close();
  });

  testWidgets(
    'ownership loss cancels once and terminal events bypass pending moves',
    (tester) async {
      final backend = InMemoryProjectionBackend(initial: _liveSnapshot());
      final service = _DirectProjectionService(backend)
        ..hold = Completer<void>();
      await tester.pumpWidget(_gesturePage(service));
      final gesture = await tester.startGesture(
        const Offset(400, 300),
        pointer: 5,
      );
      for (var i = 0; i < 12; i++) {
        await gesture.moveTo(Offset(410 + i.toDouble(), 300));
      }
      await tester.pumpWidget(_gesturePage(service, active: false));
      await gesture.up();
      // Other loss notifications must not emit another ACTION_CANCEL.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      service.hold!.complete();
      await tester.pump();
      expect(backend.touches.map((t) => t.phase), [
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.cancel,
      ]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(_gesturePage(service));
      final next = await tester.startGesture(
        const Offset(400, 300),
        pointer: 6,
      );
      await next.up();
      await tester.pump();
      expect(backend.touches.map((t) => t.phase), [
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.cancel,
        ProjectionTouchPhase.down,
        ProjectionTouchPhase.up,
      ]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(backend.touches, hasLength(4));
      await backend.close();
    },
  );

  testWidgets(
    'Home owns one fullscreen layer across metadata, phone Exit and same-session resume',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1600, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          calls.add(call);
          return call.method == 'create' ? (call.arguments as Map)['id'] : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      ProjectionVideoStream streamAt(int revision) => ProjectionVideoStream(
        presentationRevision: revision,
        id: 'main',
        sessionId: 'session',
        role: ProjectionVideoRole.main,
        codec: ProjectionVideoCodec.h264,
        width: 1280,
        height: 720,
        framesPerSecond: 30,
        contentInsets: const ProjectionInsets(left: 80, right: 80),
        safeInsets: const ProjectionInsets(left: 40, top: 20),
      );
      final stream = streamAt(0);
      final backend = InMemoryProjectionBackend(
        initial: _liveSnapshot(stream: stream),
      );
      final service = _DirectProjectionService(backend);
      final media = CachedMediaSessionService();
      final mediaSource = ProjectionMediaSource(service, media);
      // The production dock only opens climate for declared, available zones.
      // Supply the capability fixture required by these modal-ownership checks.
      final climate = VehicleClimateService(
        capabilities: ClimateCapabilities(
          zones: {
            'front_left': ClimateTemperatureRange(18, 26, .5),
            'front_right': ClimateTemperatureRange(18, 26, .5),
          },
        ),
        publish: (_) async {},
        authorize: (_) async => false,
        diagnostics: DiagnosticsService(),
      )..invalidate(available: true);
      addTearDown(climate.close);
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: _GeometryStore(),
      );
      final modules = AppModuleRegistry()
        ..register(
          AppModule(
            id: 'home',
            label: 'Home',
            icon: Icons.home,
            builder: (_, _) => ProjectionPage(projection: service),
          ),
        )
        ..register(
          AppModule(
            id: 'media',
            label: 'Media',
            icon: Icons.music_note,
            builder: (_, _) => MediaPage(projection: service, media: media),
          ),
        );
      await tester.pumpWidget(
        ArgoApp(
          environment: ArgoEnvironment(
            services: ServiceRegistry()
              ..register(settings)
              ..register<ClimateService>(climate)
              ..register<ProjectionService>(service),
            moduleRegistry: modules,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.activations, ['session']);
      expect(find.byTooltip('Home'), findsOneWidget);
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      const metadata = ProjectionSessionMetadata(
        revision: 1,
        updatedAtMs: 1700000000000,
        media: MediaDetails(
          title: 'Synthetic track',
          artist: 'Artist',
          album: 'Album',
          playback: MediaPlaybackState.playing,
          positionMs: 12000,
        ),
        phone: PhoneDetails(batteryPercent: 70),
      );
      backend.emit(_liveSnapshot(stream: streamAt(1), metadata: metadata));
      await tester.pumpAndSettle();
      expect(find.text('ARGO'), findsNothing);
      final nativeId = tester.layers
          .whereType<PlatformViewLayer>()
          .single
          .viewId;
      backend.emit(
        _liveSnapshot(
          stream: streamAt(1),
          metadata: metadata,
          audioFailure: ProjectionAudioFailure.gain,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(ProjectionAudioFailure.gain.message), findsOneWidget);
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      backend.emit(_liveSnapshot(stream: streamAt(1), metadata: metadata));
      await tester.pumpAndSettle();
      expect(find.text(ProjectionAudioFailure.gain.message), findsNothing);
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      expect(tester.layers.whereType<TextureLayer>(), isEmpty);
      final initialClient = tester.getRect(
        find.byKey(const ValueKey('dashboard-client-area')),
      );
      final initialLayout = DashboardGeometry(initialClient.size);
      final fitted = ProjectionViewGeometry(
        width: initialClient.width,
        height: initialLayout.dockTop,
        devicePixelRatio: 2,
      ).fit(1280, 720, contentInsets: stream.contentInsets)!;
      expect(
        tester.getRect(find.byType(PlatformViewSurface)),
        Rect.fromLTWH(
          initialClient.left + fitted.left,
          initialClient.top + fitted.top,
          fitted.width,
          fitted.height,
        ),
      );
      expect(fitted.physicalHeight, 2 * initialLayout.dockTop);
      final beforeRect = tester.getRect(find.byType(PlatformViewSurface));
      final beforeVisibility = List.of(service.visibility);
      // Actual PlatformViewLayer, not just a calculated rectangle. Exercise
      // metrics changes and all host-only dashboard state on the same session.
      for (final metrics in [
        (const Size(800, 600), 1.0),
        (const Size(1024, 768), 1.25),
        (const Size(2000, 1500), 1.25),
        (const Size(2048, 1536), 1.25),
        (const Size(1600, 1200), 2.0),
      ]) {
        tester.view.physicalSize = metrics.$1;
        tester.view.devicePixelRatio = metrics.$2;
        await tester.pumpAndSettle();
        final rectangle = tester.getRect(find.byType(PlatformViewSurface));
        final viewport = metrics.$1 / metrics.$2;
        final client = tester.getRect(
          find.byKey(const ValueKey('dashboard-client-area')),
        );
        final bar = tester.getRect(
          find.byKey(const ValueKey('dashboard-status-bar')),
        );
        expect(client.top, bar.bottom);
        final layout = DashboardGeometry(client.size);
        expect(rectangle.width, lessThanOrEqualTo(viewport.width));
        final expected = ProjectionViewGeometry(
          width: client.width,
          height: layout.dockTop,
          devicePixelRatio: metrics.$2,
        ).fit(1280, 720, contentInsets: stream.contentInsets)!;
        expect(
          rectangle,
          Rect.fromLTWH(
            client.left + expected.left,
            client.top + expected.top,
            expected.width,
            expected.height,
          ),
        );
        expect(rectangle.height / rectangle.width, closeTo(720 / 1120, .00001));
        final dock = tester.getRect(find.byType(DashboardDock));
        if (find.byTooltip('Expand media').evaluate().isEmpty) {
          await tester.tap(find.byTooltip('Media strip'));
          await tester.pumpAndSettle();
        }
        final floating = tester.getRect(
          find.byKey(const ValueKey('floating-media-surface')),
        );
        expect(floating.left, closeTo(client.left + client.width * .025, .001));
        expect(
          floating.top,
          closeTo(client.top + layout.primaryHeight + 4, .001),
        );
        expect(floating.bottom, closeTo(dock.top - 4, .001));

        for (final size in [1.0, 1.15, 1.3]) {
          await settings.set(AppSettingKeys.appearanceControlSize, size);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Media strip'));
          await tester.tap(find.byKey(const ValueKey('temperature-Left')));
          await tester.pumpAndSettle();
          expect(find.byType(DashboardClimate), findsOneWidget);
          expect(tester.getRect(find.byType(PlatformViewSurface)), rectangle);
          expect(tester.getRect(find.byType(DashboardDock)), dock);
          expect(
            tester.layers.whereType<PlatformViewLayer>().single.viewId,
            nativeId,
          );
          await tester.tap(find.byTooltip('Close climate'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Apps'));
          await tester.pumpAndSettle();
          expect(tester.getRect(find.byType(PlatformViewSurface)), rectangle);
          expect(tester.getRect(find.byType(DashboardDock)), dock);
          expect(
            tester.layers.whereType<PlatformViewLayer>().single.viewId,
            nativeId,
          );
          await tester.tap(find.byTooltip('Close apps'));
          await tester.pumpAndSettle();
          if (find.byTooltip('Expand media').evaluate().isEmpty) {
            await tester.tap(find.byTooltip('Media strip'));
            await tester.pumpAndSettle();
          }
          await tester.fling(
            find.byTooltip('Expand media'),
            const Offset(0, -80),
            700,
          );
          await tester.pumpAndSettle();
          expect(find.byTooltip('Close media'), findsOneWidget);
          expect(find.byType(DashboardClimate), findsNothing);
          expect(tester.getRect(find.byType(PlatformViewSurface)), rectangle);
          expect(tester.getRect(find.byType(DashboardDock)), dock);
          expect(
            tester.layers.whereType<PlatformViewLayer>().single.viewId,
            nativeId,
          );
          await tester.fling(
            find.byTooltip('Close media'),
            const Offset(0, 140),
            900,
          );
          await tester.pumpAndSettle();
          expect(find.byTooltip('Close media'), findsNothing);
        }
      }
      await settings.set(AppSettingKeys.appearanceControlSize, 1.0);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Apps'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tray-media')));
      await tester.pumpAndSettle();
      final handle = find.byKey(const ValueKey('app-handle-Media'));
      expect(handle, findsOneWidget);
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      expect(tester.getRect(find.byType(PlatformViewSurface)), beforeRect);
      expect(tester.getTopLeft(handle).dy, greaterThan(initialClient.top));
      final touchesBeforeSheet = backend.touches.length;
      final splitTop = tester.getTopLeft(handle).dy;
      await tester.fling(handle, const Offset(0, -52), 800);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(handle).dy, initialClient.top);
      expect(tester.getRect(find.byType(PlatformViewSurface)), beforeRect);
      await tester.fling(handle, const Offset(0, 52), 800);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(handle).dy, splitTop);
      await tester.fling(handle, const Offset(0, 150), 800);
      await tester.pumpAndSettle();
      expect(handle, findsNothing);
      expect(backend.touches.length, touchesBeforeSheet);
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      expect(service.visibility, beforeVisibility);
      expect(service.activations, ['session']);
      final heldModal = await tester.startGesture(
        const Offset(400, 200),
        pointer: 50,
      );
      await tester.tap(find.byKey(const ValueKey('temperature-Left')));
      await tester.pumpAndSettle();
      expect(backend.touches.last.phase, ProjectionTouchPhase.cancel);
      final touchCount = backend.touches.length;
      await tester.tapAt(
        Offset(initialClient.center.dx, initialClient.top + 10),
      ); // Barrier dismisses; no phone input.
      await heldModal.up();
      await tester.pumpAndSettle();
      expect(backend.touches, hasLength(touchCount));
      backend.touches.clear();
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);

      await settings.set(AppSettingKeys.appearanceThemeMode, 'light');
      await settings.set(AppSettingKeys.appearanceSeedColor, '#006A6A');
      await tester.pumpAndSettle();
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      expect(tester.layers.whereType<TextureLayer>(), isEmpty);
      expect(tester.getRect(find.byType(PlatformViewSurface)), beforeRect);
      expect(service.activations, ['session']);
      expect(service.connections, isEmpty);
      expect(service.visibility, beforeVisibility);
      expect(find.text('ARGO'), findsNothing);
      expect(
        tester
            .widgetList<ColoredBox>(
              find.descendant(
                of: find.byType(ProjectionPage),
                matching: find.byType(ColoredBox),
              ),
            )
            .first
            .color,
        Colors.black,
      );
      final pointer = await tester.startGesture(
        Offset(
          initialClient.left + fitted.left + fitted.width * 0.25,
          initialClient.top + fitted.top + fitted.height / 2,
        ),
      );
      await pointer.up();
      await tester.pump();
      expect(backend.touches.first.x, closeTo(0.25, 0.0001));
      expect(backend.touches.first.y, closeTo(0.5, 0.0001));
      final bars = await tester.startGesture(
        Offset(initialClient.right - 5, initialClient.top + 10),
      );
      await bars.up();
      await tester.pump();
      expect(backend.touches, hasLength(2));
      final held = await tester.startGesture(const Offset(400, 300));
      await tester.pump();
      // A transient stop alone must not navigate. The explicit phone intent does.
      backend.emit(
        _liveSnapshot(
          stream: streamAt(1),
          metadata: metadata,
          state: ProjectionSessionState.suspended,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Home'), findsOneWidget);
      backend.emit(
        _liveSnapshot(
          stream: streamAt(1),
          metadata: metadata,
          state: ProjectionSessionState.suspended,
          hostReturnRevision: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Now Playing'), findsOneWidget);
      expect(find.text('Synthetic track'), findsOneWidget);
      expect(find.text('Artist'), findsOneWidget);
      expect(find.text('Album'), findsOneWidget);
      expect(find.textContaining('Phone battery 70%'), findsOneWidget);
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      expect(backend.touches.last.phase, ProjectionTouchPhase.cancel);
      await held.up();
      await tester.pump();
      expect(
        backend.touches.where((t) => t.phase == ProjectionTouchPhase.cancel),
        hasLength(1),
      );
      expect(service.activations, ['session']);
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      expect(calls.where((c) => c.method == 'dispose'), isEmpty);
      service.activationHold = Completer<void>();
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip('Home'),
      ); // explicit repeated Home, coalesced while in flight
      await tester.pump();
      expect(service.activations, ['session', 'session']);
      service.activationHold!.complete();
      await tester.pump();
      await tester.tap(
        find.byTooltip('Home'),
      ); // already selected, request again after completion
      await tester.pump();
      expect(service.activations, ['session', 'session', 'session']);
      backend.emit(
        _liveSnapshot(
          stream: streamAt(2),
          metadata: metadata,
          hostReturnRevision: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.layers.whereType<PlatformViewLayer>().single.viewId,
        nativeId,
      );
      expect(service.connections, isEmpty);
      tester.view.physicalSize = const Size(1000, 700);
      await tester.pumpAndSettle();
      final smallSize = tester.getSize(find.byType(PlatformViewSurface));
      final smallClient = tester.getRect(
        find.byKey(const ValueKey('dashboard-client-area')),
      );
      final smallFit = ProjectionViewGeometry(
        width: smallClient.width,
        height: DashboardGeometry(smallClient.size).dockTop,
      ).fit(1280, 720, contentInsets: stream.contentInsets)!;
      expect(smallSize, Size(smallFit.width, smallFit.height));
      backend.emit(
        _liveSnapshot(
          stream: streamAt(2),
          metadata: metadata,
          state: ProjectionSessionState.suspended,
          hostReturnRevision: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Now Playing'), findsOneWidget);
      // A delayed phone request on Media must not re-activate or navigate.
      backend.emit(
        _liveSnapshot(
          stream: streamAt(2),
          metadata: metadata,
          hostReturnRevision: 3,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Now Playing'), findsOneWidget);
      expect(service.activations, hasLength(3));
      expect(calls.where((c) => c.method == 'create'), hasLength(1));
      // Exit wins even if Home is awaiting a new presentation revision. Four
      // rapid Exit/resume cycles must never get stuck on black/cached AA video.
      await tester.pump(const Duration(minutes: 4));
      for (var revision = 4; revision < 8; revision++) {
        await tester.tap(find.byTooltip('Home'));
        await tester.pump();
        backend.emit(
          _liveSnapshot(
            stream: streamAt(2),
            metadata: metadata,
            state: ProjectionSessionState.suspended,
            hostReturnRevision: revision,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Now Playing'), findsOneWidget);
        expect(calls.where((c) => c.method == 'create'), hasLength(1));
      }
      backend.emit(ProjectionSnapshot(backendAvailable: true));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic track'), findsNothing);
      expect(calls.where((c) => c.method == 'dispose'), hasLength(1));
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Back to Argo'), findsNothing);
      expect(find.byTooltip('Home'), findsOneWidget);
      expect(find.text('Connect Android Auto or CarPlay'), findsOneWidget);
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await settings.close();
      await tester.runAsync(() async {
        await mediaSource.close();
        await backend.close();
        await media.close();
      });
    },
  );

  testWidgets(
    'old session events and activation errors cannot take replacement ownership',
    (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          calls.add(call);
          return call.method == 'create' ? (call.arguments as Map)['id'] : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      final backend = InMemoryProjectionBackend(initial: _liveSnapshot());
      final service = _DirectProjectionService(backend)
        ..activationHold = Completer<void>();
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: _GeometryStore(),
      );
      final modules = AppModuleRegistry()
        ..register(
          AppModule(
            id: 'home',
            label: 'Home',
            icon: Icons.home,
            builder: (_, _) => ProjectionPage(projection: service),
          ),
        )
        ..register(
          AppModule(
            id: 'media',
            label: 'Media',
            icon: Icons.music_note,
            builder: (_, _) => MediaPage(projection: service),
          ),
        );
      await tester.pumpWidget(
        MaterialApp(
          home: AppShell(
            environment: ArgoEnvironment(
              services: ServiceRegistry()
                ..register(settings)
                ..register<ProjectionService>(service),
              moduleRegistry: modules,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final replacement = ProjectionSession(
        id: 'replacement',
        device: _liveSnapshot().sessions.single.device,
        state: ProjectionSessionState.streaming,
        videoStreams: [
          ProjectionVideoStream(
            id: 'replacement:main',
            sessionId: 'replacement',
            role: ProjectionVideoRole.main,
            codec: ProjectionVideoCodec.h264,
            width: 1280,
            height: 720,
            framesPerSecond: 30,
          ),
        ],
      );
      backend.emit(
        ProjectionSnapshot(
          backendAvailable: true,
          activeSessionId: replacement.id,
          sessions: [replacement],
        ),
      );
      await tester.pumpAndSettle();
      final id = tester.layers.whereType<PlatformViewLayer>().single.viewId;
      service.activationHold!.completeError(StateError('old session gone'));
      await tester.pumpAndSettle();
      backend.emit(
        ProjectionSnapshot(
          backendAvailable: true,
          activeSessionId: replacement.id,
          sessions: [
            replacement,
            _liveSnapshot(hostReturnRevision: 9).sessions.single,
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ARGO'), findsNothing);
      expect(find.textContaining('old session gone'), findsNothing);
      expect(tester.layers.whereType<PlatformViewLayer>().single.viewId, id);
      expect(service.activations, ['session']);
      expect(
        service.visibility,
        isEmpty,
      ); // retired surface never sends a stale hide
      backend.emit(
        ProjectionSnapshot(
          backendAvailable: true,
          activeSessionId: replacement.id,
          sessions: [
            ProjectionSession(
              id: replacement.id,
              device: replacement.device,
              state: ProjectionSessionState.suspended,
              videoStreams: replacement.videoStreams,
              hostReturnRevision: 1,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Now Playing'), findsOneWidget);
      expect(service.visibility, isEmpty);
      expect(calls.where((c) => c.method == 'create'), hasLength(2));
      expect(calls.where((c) => c.method == 'dispose'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'dispose'), hasLength(2));
      await settings.close();
      await tester.runAsync(backend.close);
    },
  );

  testWidgets(
    'IHS cleans up delayed creation and reports unavailable channels',
    (tester) async {
      final pending = Completer<Object?>();
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async {
          calls.add(call);
          return call.method == 'create' ? pending.future : null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      await tester.pumpWidget(
        const MaterialApp(home: ProjectionView.rendererTest()),
      );
      await tester.pump();
      final id = (calls.single.arguments as Map)['id'];
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      await tester.pumpWidget(const SizedBox());
      expect(calls.where((call) => call.method == 'dispose'), isEmpty);
      pending.complete(id);
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'dispose'), hasLength(1));
      expect((calls.last.arguments as Map)['id'], id);
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      expect(tester.takeException(), isNull);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (_) async => throw MissingPluginException('Not an IHS runner'),
      );
      await tester.pumpWidget(
        const MaterialApp(home: ProjectionView.rendererTest()),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Native projection surface unavailable'),
        findsOneWidget,
      );
      expect(tester.layers.whereType<PlatformViewLayer>(), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}

final class _DirectProjectionService implements ProjectionService {
  _DirectProjectionService(this.backend);
  final InMemoryProjectionBackend backend;
  Completer<void>? hold, activationHold;
  Completer<void>? buttonHold;
  final buttonEvents = <(String, ProjectionInputButton, bool)>[];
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
  }) async {
    buttonEvents.add((sessionId, button, pressed));
    await backend.sendButton(sessionId, button, pressed: pressed);
    if (pressed) await buttonHold?.future;
  }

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

ProjectionVideoStream _mainStream() => ProjectionVideoStream(
  id: 'main',
  sessionId: 'session',
  role: ProjectionVideoRole.main,
  codec: ProjectionVideoCodec.h264,
  width: 1280,
  height: 720,
  framesPerSecond: 30,
);
ProjectionVideoStream _portraitStream() => ProjectionVideoStream(
  id: 'main',
  sessionId: 'session',
  role: ProjectionVideoRole.main,
  codec: ProjectionVideoCodec.h264,
  width: 1280,
  height: 720,
  framesPerSecond: 30,
  contentInsets: const ProjectionInsets(left: 340, right: 340),
);
ProjectionSnapshot _liveSnapshot({
  ProjectionVideoStream? stream,
  ProjectionSessionMetadata? metadata,
  ProjectionSessionState state = ProjectionSessionState.streaming,
  int hostReturnRevision = 0,
  ProjectionAudioFailure? audioFailure,
}) => ProjectionSnapshot(
  backendAvailable: true,
  activeSessionId: 'session',
  audioFailure: audioFailure,
  sessions: [
    ProjectionSession(
      id: 'session',
      device: const ProjectionDevice(
        id: 'phone',
        displayName: 'Phone',
        protocol: ProjectionProtocol.androidAuto,
        transport: ProjectionTransport.usb,
      ),
      state: state,
      hostReturnRevision: hostReturnRevision,
      videoStreams: [stream ?? _mainStream()],
      metadata: metadata,
    ),
  ],
);
Widget _gesturePage(
  ProjectionService service, {
  bool active = true,
  bool inputDiagnostics = false,
  ProjectionVideoStream? stream,
}) => MaterialApp(
  home: Center(
    child: SizedBox(
      width: 400,
      height: 300,
      child: ProjectionInputScope(
        active: active,
        child: ProjectionView(
          service: service,
          inputDiagnostics: inputDiagnostics,
          sessionId: 'session',
          stream: stream ?? _mainStream(),
          nativeViewBuilder: (_, _) => const ColoredBox(color: Colors.black),
        ),
      ),
    ),
  ),
);

class _GeometryStore implements SettingsStore {
  SettingsDocument document = SettingsDocument();
  @override
  Future<SettingsDocument> read() async => document;
  @override
  Future<void> write(SettingsDocument value) async {
    document = value;
  }
}
