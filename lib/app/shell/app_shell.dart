import '../../integrations/spotify/spotify_connect_source.dart';
import '../../core/projection/projection_recovery.dart';
import '../../core/projection/carplay_settings_service.dart';
import '../../features/setup/setup_assistant.dart';
import '../../features/calls/call_controls.dart';
import '../../core/connectivity/connectivity_service.dart';
import '../../core/connectivity/device_connection_service.dart';
import '../../features/camera/camera_page.dart' show CameraActivityScope;
import '../../core/camera/camera_service.dart';
import '../../core/camera/camera_presentation_policy.dart';
import '../../core/climate/climate_service.dart';
import 'dashboard_geometry.dart';
import '../../core/projection/projection_settings_service.dart';
import 'dashboard_dock.dart';
import 'dashboard_app_tray.dart';
import 'dashboard_app_sheet.dart';
import 'dashboard_floating_media.dart';
import '../../features/projection/projection_guidance.dart';
import 'dashboard_climate.dart';
import '../../core/audio/audio_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';
import '../../features/media/widgets/media_transport_controls.dart';
import '../../integrations/veloce/vehicle_input_bridge.dart';
import 'dashboard_panel.dart';
import 'argo_background.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/settings/app_setting_keys.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_types.dart';
import '../../features/projection/projection_page.dart';
import '../../core/settings/settings_service.dart';
import '../argo_environment.dart';
import '../../features/projection/projection_input_scope.dart';
import '../../features/projection/projection_presentation_scope.dart';
import '../navigation/app_module.dart';
import '../navigation/dashboard_navigation.dart';

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.environment,
    this.showSetupOnFirstRun = false,
    this.initialModuleId,
  });
  final bool showSetupOnFirstRun;
  final String? initialModuleId;

  final ArgoEnvironment environment;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with SingleTickerProviderStateMixin {
  late int _selectedIndex;
  ConnectivityService? _callService;
  StreamSubscription<ConnectivitySnapshot>? _callSubscription;
  DashboardCall? _call;
  void _updateCall(ConnectivitySnapshot snapshot) {
    final calls = currentCalls(snapshot);
    final call = calls.where(ringing).firstOrNull ?? calls.firstOrNull;
    if (!mounted || call == _call) return;
    setState(() {
      _call = call;
      if (call != null && _panel == 'media') _panel = null;
    });
  }

  ProjectionService? _projection;
  StreamSubscription<ProjectionSnapshot>? _projectionSubscription;
  ProjectionSnapshot? _previous;
  String? _waitingSession, _activationError;
  bool _activating = false;
  String? _activatingSession, _queuedHomeSession;
  int _requestedAfterRevision = 0;
  int _navigationEpoch = 0;
  int _recentCallsRequest = 0;
  bool get _home =>
      widget.environment.moduleRegistry.modules[_selectedIndex].id == 'home';
  CameraService? get _camera =>
      widget.environment.services.contains<CameraService>()
      ? widget.environment.services.get<CameraService>()
      : null;
  CameraPresentationService? _automaticCamera;
  StreamSubscription<CameraPresentationRequest?>? _automaticSubscription;
  int? _automaticPreviousIndex;
  String? _automaticOwner;
  CameraRole? _automaticPreviousRole;
  String? _automaticPreviousProjection;
  bool _mediaVisible = true;
  String? _panel, _climateSide;
  double? _volume;
  String? _backdropSession;
  bool _editingDock = false;
  late List<String> _favorites, _recents;

  void _editDock(bool editing) {
    if (_reverseOwnsPresentation) return;
    setState(() {
      _panel = 'apps';
      _editingDock = editing;
    });
  }

  void _pin(String id, String? at) {
    if (!DashboardAppTray.canPin(id)) return;
    final pinned = _favorites.contains(id);
    final next = _favorites.where((v) => v != id).toList();
    final index = at == null ? -1 : _favorites.indexOf(at);
    if (!pinned && next.length >= AppSettingKeys.maxDockFavorites) {
      next.removeAt(index < 0 ? next.length - 1 : index);
    }
    next.insert(index < 0 ? next.length : index.clamp(0, next.length), id);
    _saveFavorites(next);
  }

  void _saveFavorites(List<String> next) {
    setState(() => _favorites = List.unmodifiable(next));
    unawaited(
      _settings
          .set(AppSettingKeys.dockFavorites, _favorites)
          .catchError(_saveError),
    );
  }

  void _saveError(Object error) {
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Could not save dock preferences.')),
      );
    }
  }

  int _devicesRequest = 0;
  void _openDevices() {
    if (_reverseOwnsPresentation) return;
    _devicesRequest++;
    _openApp('settings');
  }

  void _openApp(String id) {
    _dismissPanel();
    _selectId(id);
  }

  // Presentation priority: reverse > local modal > selected projection > page.
  bool get _reverseOwnsPresentation => _automaticOwner == 'reverse';
  bool get _modal => _panel != null;
  void _togglePanel(String panel) {
    if (_reverseOwnsPresentation) return;
    setState(() {
      _panel = _panel == panel ? null : panel;
      _editingDock = false;
    });
  }

  void _dismissPanel() => setState(() {
    _panel = null;
    _climateSide = null;
    _editingDock = false;
  });
  final _contentKey = GlobalKey();
  final _settingsPageKey = GlobalKey();
  late final _settingsReveal = AnimationController.unbounded(vsync: this);
  double? _settingsTravel;

  void _pullSettings(double delta, Size viewport) {
    if (_reverseOwnsPresentation) return;
    if (_settingsTravel == null) {
      if (delta >= 0 ||
          !widget.environment.moduleRegistry.modules.any(
            (m) => m.id == 'settings',
          ) ||
          widget.environment.moduleRegistry.modules[_selectedIndex].id ==
              'settings') {
        return;
      }
      final split = _canKeepBackdrop ? _split(viewport) : 0.0;
      _settingsReveal.value = 0;
      setState(() {
        _settingsTravel = viewport.height * (1 - split);
        _panel = null;
        _editingDock = false;
      });
    }
    _settingsReveal.value = (_settingsReveal.value - delta).clamp(
      0.0,
      _settingsTravel!,
    );
  }

  bool get _canKeepBackdrop =>
      (_home || _hasBackdrop) &&
      projectionVideoUsable(_projection?.current.activeSession);
  bool get _hasBackdrop =>
      _backdropSession != null &&
      _projection?.current.activeSession?.id == _backdropSession &&
      projectionVideoUsable(_projection?.current.activeSession);
  double _split(Size viewport) => viewport.height > viewport.width ? .30 : .12;

  void _releaseSettings(double velocity, {bool cancel = false}) {
    final travel = _settingsTravel;
    if (travel == null) return;
    final open =
        !cancel &&
        (velocity < -600 ||
            velocity <= 600 &&
                _settingsReveal.value >= travel.clamp(0.0, 64.0));
    _settingsReveal
        .animateTo(
          open ? travel : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        )
        .then((_) {
          if (!mounted || _settingsTravel == null) return;
          setState(() => _settingsTravel = null);
          if (open) _openApp('settings');
        });
  }

  SettingsService get _settings =>
      widget.environment.services.get<SettingsService>();

  @override
  void initState() {
    super.initState();
    if (widget.environment.services.contains<ConnectivityService>()) {
      _callService = widget.environment.services.get<ConnectivityService>();
      _updateCall(_callService!.connectivity);
      _callSubscription = _callService!.connectivityChanges.listen(_updateCall);
    }
    if (widget.environment.services.contains<VehicleInputBridge>()) {
      _vehicleInput = widget.environment.services.get<VehicleInputBridge>()
        ..attach(_handleVehicleInput);
    }
    final modules = widget.environment.moduleRegistry.modules;
    final available = modules.map((m) => m.id).toSet();
    _favorites = _settings
        .get(AppSettingKeys.dockFavorites)
        .where((id) => available.contains(id) && DashboardAppTray.canPin(id))
        .toList();
    _recents = _settings
        .get(AppSettingKeys.recentModules)
        .where(available.contains)
        .toList();
    final storedId =
        widget.initialModuleId ?? _settings.get(AppSettingKeys.lastModule);
    final storedIndex = modules.indexWhere(
      (module) => module.id == storedId && module.id != 'camera',
    );
    final homeIndex = modules.indexWhere((module) => module.id == 'home');
    _selectedIndex = storedIndex >= 0
        ? storedIndex
        : homeIndex >= 0
        ? homeIndex
        : 0;
    if (widget.environment.services.contains<CameraPresentationService>()) {
      _automaticCamera = widget.environment.services
          .get<CameraPresentationService>();
      _automaticSubscription = _automaticCamera!.changes.listen(
        _onAutomaticCamera,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _automaticCamera!.current != null) {
          _onAutomaticCamera(_automaticCamera!.current);
        }
      });
    }
    if (widget.environment.services.contains<ProjectionService>()) {
      _projection = widget.environment.services.get<ProjectionService>();
      _previous = _projection!.current;
      _projectionSubscription = _projection!.changes.listen(_onProjection);
      if (_home) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _home) _resumeHome();
        });
      }
    }
    if (widget.showSetupOnFirstRun &&
        _settings.get(AppSettingKeys.setupStep) < 9 &&
        widget.environment.services.contains<AudioService>()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _automaticCamera?.current != null) return;
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SetupAssistant(
              deviceConnections:
                  widget.environment.services
                      .contains<DeviceConnectionService>()
                  ? widget.environment.services.get<DeviceConnectionService>()
                  : null,
              settings: _settings,
              audio: widget.environment.services.get<AudioService>(),
              camera: _camera,
              presentation: _automaticCamera,
              connectivity:
                  widget.environment.services.contains<ConnectivityService>()
                  ? widget.environment.services.get<ConnectivityService>()
                  : null,
            ),
          ),
        );
      });
    }
  }

  void _onAutomaticCamera(CameraPresentationRequest? request) {
    if (!mounted) return;
    if (request == null) {
      var previous = _automaticPreviousIndex;
      final projectionId = _automaticPreviousProjection;
      _automaticPreviousProjection = null;
      if (projectionId != null && _projection != null) {
        final session = selectedProjectionSession(_projection!.current);
        if (session?.id != projectionId ||
            (session?.state != ProjectionSessionState.ready &&
                session?.state != ProjectionSessionState.streaming)) {
          final host = widget.environment.moduleRegistry.modules.indexWhere(
            (m) => m.id == 'media',
          );
          if (host >= 0) previous = host;
        }
      }
      if (_automaticOwner != null && previous != null) {
        _automaticOwner = null;
        _automaticPreviousIndex = null;
        if (previous == _selectedIndex && _automaticPreviousRole != null) {
          unawaited(_camera?.start(_automaticPreviousRole!));
        } else {
          _selectModule(
            previous,
            automatic: true,
            cameraRole: _automaticPreviousRole ?? CameraRole.rear,
          );
        }
        _automaticPreviousRole = null;
      }
      return;
    }
    final camera = _camera;
    if (camera == null ||
        !camera.current.assignments.containsKey(request.role)) {
      return;
    }
    final index = widget.environment.moduleRegistry.modules.indexWhere(
      (m) => m.id == 'camera',
    );
    if (index < 0) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (_panel != null) _dismissPanel();
    if (_automaticPreviousIndex == null) {
      _automaticPreviousRole = _camera?.current.activeRole;
      _automaticPreviousProjection = _home && _projection != null
          ? selectedProjectionSession(_projection!.current)?.id
          : null;
    }
    _automaticPreviousIndex ??= _selectedIndex;
    _automaticOwner = request.owner;
    if (index == _selectedIndex) {
      unawaited(camera.start(request.role));
    } else {
      _selectModule(index, automatic: true, cameraRole: request.role);
    }
  }

  void _onProjection(ProjectionSnapshot snapshot) {
    final session = selectedProjectionSession(snapshot);
    final previous = _previous?.sessions
        .where((s) => s.id == session?.id)
        .firstOrNull;
    _previous = snapshot;
    final hostReturn =
        session != null &&
        previous != null &&
        session.hostReturnRevision > previous.hostReturnRevision;
    // Phone Exit is explicit navigation intent even during a pending resume.
    // Presentation snapshots can lag the phone's focus request.
    if (_backdropSession != null &&
        (session?.id != _backdropSession || hostReturn)) {
      _backdropSession = null;
    }
    if (_home && hostReturn) {
      debugPrint(
        'Argo projection presentation: phone host-return revision=${session.hostReturnRevision}',
      );
      _returnToHost(phoneRequested: true);
      return;
    }
    if (_waitingSession != session?.id) _waitingSession = null;
    if (_waitingSession != null &&
        projectionVideoUsable(session) &&
        mainProjectionStream(session)!.presentationRevision >
            _requestedAfterRevision) {
      _waitingSession = null;
    }
    if (mounted) setState(() {});
    // Home owns presentation intent, including a replacement session after
    // unplug. A freshly connected backend may deliberately start unselected.
    // Never activate it while another page (particularly Camera) owns the UI.
    if (_home &&
        snapshot.activeSessionId == null &&
        session != null &&
        (session.state == ProjectionSessionState.ready ||
            session.state == ProjectionSessionState.streaming) &&
        (previous == null ||
            previous.state == ProjectionSessionState.connecting)) {
      final epoch = _navigationEpoch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _home &&
            epoch == _navigationEpoch &&
            selectedProjectionSession(_projection!.current)?.id == session.id) {
          _resumeHome();
        }
      });
    }
  }

  void _resumeHome() {
    if (!_home) return;
    final session = selectedProjectionSession(_projection!.current);
    if (session == null || session.state == ProjectionSessionState.connecting) {
      return;
    }
    if (_activating) {
      // Coalesce the same request; serialize an explicit Home action targeting
      // a replacement session behind the old write, never run both in parallel.
      if (_activatingSession != session.id) _queuedHomeSession = session.id;
      return;
    }
    debugPrint('Argo projection presentation: explicit Home activation');
    final epoch = _navigationEpoch;
    setState(() {
      _activating = true;
      _activatingSession = session.id;
      _activationError = null;
      _waitingSession = session.id;
      _requestedAfterRevision =
          mainProjectionStream(session)?.presentationRevision ?? 0;
    });
    unawaited(
      _projection!
          .activate(session.id)
          .catchError((Object error) {
            if (mounted &&
                _home &&
                epoch == _navigationEpoch &&
                selectedProjectionSession(_projection!.current)?.id ==
                    session.id) {
              setState(
                () => _activationError = 'Could not resume projection: $error',
              );
            }
          })
          .whenComplete(() {
            _activating = false;
            _activatingSession = null;
            final queued = _queuedHomeSession;
            _queuedHomeSession = null;
            if (mounted &&
                _home &&
                queued != null &&
                selectedProjectionSession(_projection!.current)?.id == queued) {
              _resumeHome();
            }
          }),
    );
  }

  void _returnToHost({bool phoneRequested = false}) {
    final index = widget.environment.moduleRegistry.modules.indexWhere(
      (m) => m.id == 'media',
    );
    if (index >= 0) _selectModule(index, phoneRequested: phoneRequested);
  }

  @override
  void dispose() {
    unawaited(_callSubscription?.cancel());
    _settingsReveal.dispose();
    _vehicleInput?.detach(_handleVehicleInput);
    unawaited(_camera?.stop());
    unawaited(_automaticSubscription?.cancel());
    _navigationEpoch++;
    unawaited(_projectionSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final modules = widget.environment.moduleRegistry.modules;
    final byId = {for (final m in modules) m.id: m};
    return DashboardNavigation(
      openDevices: _openDevices,
      devicesRequest: _devicesRequest,
      recentCallsRequest: _recentCallsRequest,
      child: ProjectionPresentationScope(
        waiting: _waitingSession != null,
        error: _activationError,
        child: Scaffold(
          body: ArgoBackground(
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final geometry = DashboardGeometry(constraints.biggest);
                  final scale = _settings.get(
                    AppSettingKeys.appearanceControlSize,
                  );
                  final services = widget.environment.services;
                  if (services.contains<ProjectionSettingsService>() ||
                      services.contains<CarPlaySettingsService>()) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) {
                        if (services.contains<ProjectionSettingsService>()) {
                          services.get<ProjectionSettingsService>().setViewport(
                            constraints.maxWidth,
                            geometry.dockTop,
                            geometry.mediaSafeHeight,
                          );
                        }
                        if (services.contains<CarPlaySettingsService>()) {
                          services.get<CarPlaySettingsService>().setViewport(
                            constraints.maxWidth,
                            geometry.dockTop,
                            geometry.mediaSafeHeight,
                          );
                        }
                      }
                    });
                  }

                  final panel = _panel;
                  final route = _shortcutOwner == null
                      ? activeNavigation(_projection?.current)?.$2
                      : null;
                  final call = _call;
                  final callVisible =
                      call != null &&
                      modules[_selectedIndex].id != 'calls' &&
                      panel == null &&
                      _settingsTravel == null &&
                      !_reverseOwnsPresentation;
                  final media = services.contains<MediaSessionService>()
                      ? services.get<MediaSessionService>()
                      : null;
                  final sheetHeight = geometry.dockTop < 360
                      ? geometry.dockTop
                      : geometry.dockTop * .82;
                  return Stack(
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        height:
                            callVisible &&
                                !_home &&
                                modules[_selectedIndex].id != 'camera'
                            ? geometry.primaryHeight
                            : geometry.dockTop,
                        child: ProjectionPresentationScope(
                          waiting: _waitingSession != null,
                          error: _activationError,
                          bottomOverlayHeight: geometry.mediaSafeHeight,
                          child: ExcludeFocus(
                            excluding: _modal,
                            child: _buildContent(modules),
                          ),
                        ),
                      ),
                      if (_modal)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          bottom: geometry.dockHeight,
                          child: ModalBarrier(
                            color: Colors.black45,
                            dismissible: true,
                            onDismiss: _dismissPanel,
                          ),
                        ),
                      if (_panel != null && _panel != 'media')
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: geometry.dockHeight,
                          height: sheetHeight,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minWidth: panel == 'apps'
                                    ? 0
                                    : constraints.maxWidth,
                                maxWidth: panel == 'apps'
                                    ? 820
                                    : constraints.maxWidth,
                                minHeight: panel == 'apps' ? 0 : sheetHeight,
                              ),
                              child: DashboardPanel(
                                key: ValueKey(_panel),
                                height: sheetHeight,
                                label: _panel!,
                                onDismiss: () {
                                  if (_panel == panel) _dismissPanel();
                                },
                                child: switch (_panel) {
                                  'climate' => DashboardClimate(
                                    onDismiss: _dismissPanel,
                                    compact: sheetHeight < 360,
                                    service: services.contains<ClimateService>()
                                        ? services.get<ClimateService>()
                                        : null,
                                  ),
                                  _ => _appsPanel(modules, scale),
                                },
                              ),
                            ),
                          ),
                        ),
                      if (_settingsTravel == null &&
                          _home &&
                          !_mediaVisible &&
                          !callVisible &&
                          !_reverseOwnsPresentation &&
                          panel == null &&
                          route != null)
                        Positioned(
                          left: constraints.maxWidth * .025,
                          right: constraints.maxWidth * .025,
                          bottom:
                              geometry.dockHeight +
                              DashboardGeometry.mediaEdgeGap,
                          height: geometry.closedMediaHeight,
                          child: DashboardNavigationCard(route),
                        ),
                      Positioned(
                        key: const ValueKey('floating-media-slot'),
                        left: constraints.maxWidth * .025,
                        right: constraints.maxWidth * .025,
                        bottom:
                            geometry.dockHeight +
                            DashboardGeometry.mediaEdgeGap,
                        child: callVisible
                            ? SizedBox(
                                key: const ValueKey('dashboard-call-slot'),
                                height: geometry.closedMediaHeight,
                                child: DashboardGuidanceStrip(
                                  guidance: route,
                                  child: CallControls(
                                    key: ValueKey(call.id),
                                    call: call,
                                    service: _callService!,
                                  ),
                                ),
                              )
                            : Visibility(
                                visible:
                                    _settingsTravel == null &&
                                    !_reverseOwnsPresentation &&
                                    _mediaVisible &&
                                    ((_panel == null &&
                                            (_home ||
                                                modules[_selectedIndex].id ==
                                                    'camera')) ||
                                        _panel == 'media'),
                                maintainState: true,
                                child: StreamBuilder<MediaSessionSnapshot>(
                                  stream: media?.changes,
                                  initialData: media?.current,
                                  builder: (context, sources) {
                                    final hasSources =
                                        sources.data?.sources.isNotEmpty ??
                                        false;
                                    final textScale = MediaQuery.textScalerOf(
                                      context,
                                    ).scale(1).clamp(1.0, 2.0);
                                    final idealHeight =
                                        (hasSources ? 460.0 : 300.0) *
                                            textScale +
                                        (route == null ? 0 : 64);
                                    final maxHeight =
                                        (sheetHeight -
                                                DashboardGeometry.mediaEdgeGap)
                                            .clamp(
                                              geometry.closedMediaHeight,
                                              double.infinity,
                                            );
                                    return DashboardFloatingMedia(
                                      spotify:
                                          services
                                              .contains<SpotifyConnectSource>()
                                          ? services.get<SpotifyConnectSource>()
                                          : null,
                                      guidance: (_home || _panel == 'media')
                                          ? route
                                          : null,
                                      onDevices:
                                          services
                                                  .contains<
                                                    DeviceConnectionService
                                                  >() &&
                                              byId.containsKey('settings')
                                          ? _openDevices
                                          : null,
                                      collapsedHeight:
                                          geometry.closedMediaHeight,
                                      expandedHeight: idealHeight.clamp(
                                        geometry.closedMediaHeight,
                                        maxHeight,
                                      ),
                                      open: _panel == 'media',
                                      onOpen: () {
                                        if (!_reverseOwnsPresentation) {
                                          setState(() => _panel = 'media');
                                        }
                                      },
                                      onClose: () {
                                        if (_panel == 'media') {
                                          _dismissPanel();
                                        }
                                      },
                                      media: media,
                                      scale: scale,
                                    );
                                  },
                                ),
                              ),
                      ),
                      Positioned(
                        key: const ValueKey('fixed-dashboard-dock'),
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: geometry.dockHeight,
                        child: DashboardDock(
                          key: const ValueKey('dashboard-dock'),
                          scale: scale,
                          home: _home && !_modal,
                          appsVisible: _panel == 'apps',
                          mediaVisible:
                              _settingsTravel == null &&
                              !_reverseOwnsPresentation &&
                              _mediaVisible &&
                              (_panel == 'media' ||
                                  _panel == null &&
                                      (_home ||
                                          modules[_selectedIndex].id ==
                                              'camera')),
                          onHome: () {
                            _dismissPanel();
                            _selectId('home');
                          },
                          onMedia: () {
                            if (callVisible) {
                              _openApp('calls');
                              return;
                            }
                            setState(() {
                              if (!_home &&
                                  modules[_selectedIndex].id != 'camera') {
                                _mediaVisible = true;
                                _panel = _panel == 'media' ? null : 'media';
                                return;
                              }
                              _mediaVisible = !_mediaVisible;
                              if (!_mediaVisible && _panel == 'media') {
                                _panel = null;
                              }
                            });
                          },
                          onApps: () => _togglePanel('apps'),
                          onSettingsPull: (delta) => _pullSettings(
                            delta,
                            Size(constraints.maxWidth, geometry.dockTop),
                          ),
                          onSettingsRelease: _releaseSettings,
                          onSettingsCancel: () =>
                              _releaseSettings(0, cancel: true),
                          onSettings: () => _openApp(
                            modules[_selectedIndex].id == 'settings'
                                ? 'home'
                                : 'settings',
                          ),
                          camera: _camera,
                          editing: _editingDock && _panel == 'apps',
                          favorites: [for (final id in _favorites) ?byId[id]],
                          recent: [
                            for (final id in _recents)
                              if (!_favorites.contains(id) && byId[id] != null)
                                byId[id]!,
                          ],
                          activeModule: _modal
                              ? ''
                              : modules[_selectedIndex].id,
                          onOpenApp: _openApp,
                          onOpenTray: () => _editDock(false),
                          onEdit: () => _editDock(true),
                          onPin: _pin,
                          onRemove: (id) => _saveFavorites(
                            _favorites.where((v) => v != id).toList(),
                          ),
                          climate: services.contains<ClimateService>()
                              ? services.get<ClimateService>()
                              : null,
                          onClimate: (side) => setState(() {
                            if (_reverseOwnsPresentation) return;
                            _panel = _panel == 'climate' && _climateSide == side
                                ? null
                                : 'climate';
                            _climateSide = side;
                          }),
                          audio: services.contains<AudioService>()
                              ? services.get<AudioService>()
                              : null,
                          onVolume: (v) => setState(() => _volume = v),
                        ),
                      ),
                      if (_volume != null)
                        Positioned(
                          right: 16,
                          bottom: geometry.dockHeight + 12,
                          child: IgnorePointer(
                            child: Material(
                              elevation: 8,
                              borderRadius: BorderRadius.circular(24),
                              child: SizedBox(
                                width: 64,
                                height: 160,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text('${(_volume! * 100).round()}%'),
                                    const SizedBox(height: 12),
                                    SizedBox(
                                      width: 8,
                                      height: 90,
                                      child: RotatedBox(
                                        quarterTurns: 3,
                                        child: LinearProgressIndicator(
                                          value: _volume,
                                          minHeight: 8,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  VehicleInputBridge? _vehicleInput;
  bool _pairingBlocked = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pairingBlocked = ProjectionInputScope.blockedOf(context);
  }

  Future<void> _handleVehicleInput(
    VehicleInputAction action,
    int detents,
  ) async {
    if (!mounted ||
        _reverseOwnsPresentation ||
        _pairingBlocked ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final services = widget.environment.services;
    if (action == VehicleInputAction.openPhone ||
        action == VehicleInputAction.openRecentCalls) {
      if (!widget.environment.moduleRegistry.modules.any(
        (module) => module.id == 'calls',
      )) {
        return;
      }
      if (action == VehicleInputAction.openRecentCalls) _recentCallsRequest++;
      _openApp('calls');
      return;
    }
    if (action == VehicleInputAction.cycleSession) {
      if (!_modal &&
          _automaticOwner == null &&
          widget.environment.moduleRegistry.modules[_selectedIndex].id !=
              'camera' &&
          services.contains<DeviceConnectionService>()) {
        await services.get<DeviceConnectionService>().cycleProjectionSession();
      }
      return;
    }
    if (action == VehicleInputAction.next ||
        action == VehicleInputAction.previous ||
        action == VehicleInputAction.playPause) {
      if (!services.contains<MediaSessionService>()) return;
      final media = services.get<MediaSessionService>();
      final source = media.current.activeSource;
      final command = action == VehicleInputAction.playPause
          ? mediaPrimaryCommand(source)
          : action.name;
      if (source != null &&
          command != null &&
          source.commands.contains(command)) {
        await media.command(source.id, command);
      }
      return;
    }

    final owner = _modal ? null : _shortcutOwner;
    if (owner != null) {
      if (action == VehicleInputAction.rotary) {
        await _projection!.sendRotary(owner.id, detents);
      } else {
        final button = action == VehicleInputAction.voice
            ? ProjectionInputButton.voiceAssistant
            : ProjectionInputButton.values.byName(action.name);
        await _projection!.sendButton(owner.id, button, pressed: true);
        await _projection!.sendButton(owner.id, button, pressed: false);
      }
      return;
    }
    if (action == VehicleInputAction.back) {
      if (_modal) {
        _dismissPanel();
      } else if (!_home) {
        _openApp('home');
      }
      return;
    }
    final focus = FocusManager.instance.primaryFocus;
    final scope = FocusScope.of(context);
    switch (action) {
      case VehicleInputAction.rotary:
        for (var i = 0; i < detents.abs(); i++) {
          final node = FocusManager.instance.primaryFocus ?? scope;
          final moved = detents.isNegative
              ? node.previousFocus()
              : node.nextFocus();
          if (!moved) break;
          FocusManager.instance.applyFocusChangesIfNeeded();
        }
      case VehicleInputAction.select:
        if (focus?.context case final target?) {
          Actions.maybeInvoke(target, const ActivateIntent());
        }
      case VehicleInputAction.up:
      case VehicleInputAction.down:
      case VehicleInputAction.left:
      case VehicleInputAction.right:
        (focus ?? scope).focusInDirection(
          TraversalDirection.values.byName(action.name),
        );
      default:
        return;
    }
  }

  ProjectionSession? get _shortcutOwner {
    final snapshot = _projection?.current;
    final session = snapshot?.activeSession;
    if (!_home ||
        _reverseOwnsPresentation ||
        _waitingSession != null ||
        _activationError != null ||
        snapshot?.backendAvailable != true ||
        snapshot?.switchRecovery != null ||
        !projectionVideoUsable(session)) {
      return null;
    }
    return session;
  }

  Future<void> _sendShortcut(String id, ProjectionInputButton button) async {
    final owner = _shortcutOwner;
    if (_panel != 'apps' ||
        owner?.id != id ||
        owner?.metadata?.shortcuts.contains(button) != true) {
      return;
    }
    final projection = _projection!;
    _dismissPanel();
    try {
      await projection.sendButton(id, button, pressed: true);
      await projection.sendButton(id, button, pressed: false);
    } on Object {
      if (!mounted || _shortcutOwner?.id != id) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not send the shortcut to the phone.'),
        ),
      );
    }
  }

  Widget _appsPanel(List<AppModule> modules, double scale) => LayoutBuilder(
    builder: (context, constraints) {
      final owner = _shortcutOwner;
      final shortcuts =
          [
            if (owner?.device.protocol == ProjectionProtocol.androidAuto) ...[
              (
                ProjectionInputButton.openNavigation,
                'Open navigation',
                Icons.map_outlined,
              ),
              (
                ProjectionInputButton.openMedia,
                'Open phone media',
                Icons.library_music_outlined,
              ),
            ],
            if (owner?.device.protocol == ProjectionProtocol.carPlay)
              (
                ProjectionInputButton.navigationGuidance,
                'Navigation guidance',
                Icons.directions_outlined,
              ),
            (ProjectionInputButton.zoomIn, 'Zoom in', Icons.zoom_in),
            (ProjectionInputButton.zoomOut, 'Zoom out', Icons.zoom_out),
          ].where(
            (action) => owner?.metadata?.shortcuts.contains(action.$1) == true,
          );
      return DashboardAppTray(
        modules: modules,
        scale: scale,
        favorites: _favorites,

        editing: _editingDock,
        onEdit: _editDock,
        onClose: _dismissPanel,
        onOpen: _openApp,
        onToggleFavorite: (id) {
          if (_favorites.contains(id)) {
            _saveFavorites(_favorites.where((v) => v != id).toList());
          } else {
            _pin(id, null);
          }
        },
        shortcuts: [
          for (final (button, label, icon) in shortcuts)
            OutlinedButton.icon(
              onPressed: () => _sendShortcut(owner!.id, button),
              icon: Icon(icon),
              label: Text(label),
            ),
        ],
      );
    },
  );

  Widget _buildContent(List<AppModule> modules) {
    final home = modules.where((m) => m.id == 'home').firstOrNull;
    final selected = modules[_selectedIndex];
    final camera = selected.id == 'camera';
    final hasBackdrop = _hasBackdrop;
    final sheet = !_home && !camera && home != null;
    final settings = modules.where((m) => m.id == 'settings').firstOrNull;
    final pull = _settingsTravel;
    final settingsSheet = pull != null || (selected == settings && sheet);
    final settingsPage = settings == null
        ? null
        : Builder(
            key: _settingsPageKey,
            builder: (context) =>
                settings.builder(context, widget.environment.services),
          );
    final pages = IndexedStack(
      key: _contentKey,
      index: _selectedIndex,
      sizing: StackFit.expand,
      children: [
        for (final m in modules)
          ProjectionInputScope(
            key: ValueKey(m.id),
            active: m == selected,
            blocked: _modal || pull != null,
            child: m == home || (m == settings && settingsSheet)
                ? const SizedBox.shrink()
                : m == settings
                ? settingsPage!
                : Builder(
                    builder: (context) => m.id == 'camera'
                        ? CameraActivityScope(
                            active: m == selected,
                            onManualSelection: _manualCameraSelection,
                            child: AbsorbPointer(
                              absorbing: _reverseOwnsPresentation,
                              child: m.builder(
                                context,
                                widget.environment.services,
                              ),
                            ),
                          )
                        : m.builder(context, widget.environment.services),
                  ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final splitFraction = hasBackdrop ? _split(bounds.biggest) : 0.0;
        Widget appSheet(AppModule module, double split, Widget page) {
          final guidance =
              split > 0 &&
                  module.id != 'media' &&
                  (_call == null || module.id == 'calls' || _modal)
              ? activeNavigation(_projection?.current)?.$2
              : null;
          return DashboardAppSheet(
            key: ValueKey(module.id),
            label: module.label,
            splitFraction: split,
            onClose: () => _openApp('home'),
            child: Column(
              children: [
                if (guidance != null)
                  SizedBox(
                    height: 48,
                    child: DashboardNavigationCard(guidance, singleLine: true),
                  ),
                Expanded(child: page),
              ],
            ),
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            if (home != null)
              Offstage(
                offstage: !_home && !hasBackdrop,
                child: ProjectionInputScope(
                  active: _home || hasBackdrop,
                  blocked: _modal || !_home || pull != null,
                  child: ExcludeFocus(
                    excluding: !_home || pull != null,
                    child: Builder(
                      builder: (context) =>
                          home.builder(context, widget.environment.services),
                    ),
                  ),
                ),
              ),
            if (sheet && hasBackdrop)
              ModalBarrier(
                color: Colors.black26,
                dismissible: true,
                onDismiss: () => _openApp('home'),
              ),
            Positioned.fill(
              child: Offstage(
                offstage: _home || (sheet && selected == settings),
                child: sheet && selected != settings
                    ? appSheet(selected, splitFraction, pages)
                    : pages,
              ),
            ),
            if (settingsSheet && settingsPage != null)
              AnimatedBuilder(
                animation: _settingsReveal,
                builder: (context, child) => Transform.translate(
                  offset: Offset(
                    0,
                    pull == null ? 0 : pull - _settingsReveal.value,
                  ),
                  child: child,
                ),
                child: AbsorbPointer(
                  absorbing: pull != null,
                  child: appSheet(
                    settings!,
                    pull != null && _canKeepBackdrop
                        ? _split(bounds.biggest)
                        : splitFraction,
                    settingsPage,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  void _selectId(String id) {
    final index = widget.environment.moduleRegistry.modules.indexWhere(
      (m) => m.id == id,
    );
    if (index >= 0) _selectModule(index);
  }

  bool _manualCameraSelection() {
    if (_reverseOwnsPresentation) return false;
    _automaticCamera?.manualSelection();
    _automaticOwner = null;
    _automaticPreviousIndex = null;
    _automaticPreviousRole = null;
    return true;
  }

  void _selectModule(
    int index, {
    bool phoneRequested = false,
    bool automatic = false,
    CameraRole cameraRole = CameraRole.rear,
  }) {
    if (_settingsTravel != null) {
      _settingsReveal.stop();
      setState(() => _settingsTravel = null);
    }
    if (_projection case final ProjectionRecovery recovery) {
      recovery.invalidateRecovery();
    }
    if (!automatic && _reverseOwnsPresentation) {
      // A newer explicit destination replaces the old restore decision, but
      // cannot cover a fresh reverse request. Phone focus never enters here.
      if (!phoneRequested) {
        _automaticPreviousIndex = index;
        _automaticPreviousRole = cameraRole;
        _automaticPreviousProjection =
            widget.environment.moduleRegistry.modules[index].id == 'home' &&
                _projection != null
            ? selectedProjectionSession(_projection!.current)?.id
            : null;
        ++_navigationEpoch;
        final id = widget.environment.moduleRegistry.modules[index].id;
        unawaited(
          _settings.set(AppSettingKeys.lastModule, id).catchError((
            Object error,
          ) {
            debugPrint('Could not save queued navigation: $error');
          }),
        );
      }
      return;
    }
    if (!automatic) {
      _manualCameraSelection();
    }
    if (index == _selectedIndex) {
      if (_home && _projection != null) _resumeHome();
      return;
    }
    final modules = widget.environment.moduleRegistry.modules;
    if (modules[_selectedIndex].id == 'camera') unawaited(_camera?.stop());
    if (modules[index].id == 'camera') {
      unawaited(_camera?.start(cameraRole));
    }
    final hadBackdrop =
        _backdropSession != null &&
        _projection?.current.activeSession?.id == _backdropSession;
    final nextId = modules[index].id;
    final keepBackdrop =
        !automatic &&
        !phoneRequested &&
        nextId != 'camera' &&
        nextId != 'home' &&
        _canKeepBackdrop;
    final oldStream = (_home || hadBackdrop) && _projection != null
        ? mainProjectionStream(selectedProjectionSession(_projection!.current))
        : null;
    final epoch = ++_navigationEpoch;

    setState(() {
      _backdropSession = keepBackdrop
          ? _projection!.current.activeSession?.id
          : null;
      _selectedIndex = index;
      _waitingSession = null;
      _queuedHomeSession = null;
      _activationError = null;
    });
    if (oldStream != null && !phoneRequested && !keepBackdrop && !_home) {
      // Allow the ownership scope to cancel gestures first. A later Home action
      // invalidates this hide, so an old surface can never hide a resumed one.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || epoch != _navigationEpoch || _home) return;
        if (selectedProjectionSession(_projection!.current)?.id !=
            oldStream.sessionId) {
          return;
        }
        unawaited(
          _projection!.setVideoVisibility(oldStream.id, false).catchError((
            Object error,
          ) {
            debugPrint(
              'Argo projection: could not relinquish video focus: $error',
            );
          }),
        );
      });
    }
    if (_home &&
        _projection != null &&
        !(hadBackdrop &&
            projectionVideoUsable(_projection!.current.activeSession))) {
      _resumeHome();
    }
    if (automatic) return;
    final moduleId = widget.environment.moduleRegistry.modules[index].id;
    if (!phoneRequested &&
        DashboardAppTray.canPin(moduleId) &&
        _recents.firstOrNull != moduleId) {
      _recents = [
        moduleId,
        ..._recents.where((id) => id != moduleId),
      ].take(6).toList();
      unawaited(
        _settings
            .set(AppSettingKeys.recentModules, _recents)
            .catchError(_saveError),
      );
    }
    unawaited(
      _settings.set(AppSettingKeys.lastModule, moduleId).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'Project Argo navigation',
            context: ErrorDescription('while saving the selected module'),
          ),
        );
      }),
    );
  }
}
