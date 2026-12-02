import '../../core/connectivity/connectivity_service.dart';

import 'dart:async';
import 'dart:convert';

import '../../core/media/media_state.dart';

import '../../core/diagnostics/diagnostics_service.dart';
import '../../core/projection/projection_backend.dart';
import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_preferences.dart';
import '../../core/projection/projection_types.dart';
import '../../core/projection/projection_configuration.dart';
import '../../core/projection/projection_vehicle_telemetry.dart';
import 'projection_ipc.dart';

final class AndroidAutoProjectionBackend
    implements
        ProjectionBackend,
        ProjectionConfigurationBackend,
        ProjectionForegroundControl,
        ConnectivityService {
  AndroidAutoProjectionBackend({
    required this.socketPath,
    required this.preferences,
    required this.diagnostics,
    this.connectivityOnly = false,
    this.vehicleTelemetry,
    ProjectionControlTransportFactory? transportFactory,
  }) : _transportFactory =
           transportFactory ?? UnixProjectionControlTransport.connect;

  ConnectivitySnapshot _connectivity = const ConnectivitySnapshot();
  final _connectivityChanges = StreamController<ConnectivitySnapshot>.broadcast(
    sync: true,
  );
  @override
  ConnectivitySnapshot get connectivity => _connectivity;
  @override
  Stream<ConnectivitySnapshot> get connectivityChanges =>
      _connectivityChanges.stream;
  @override
  Future<void> connectivityCommand(
    String action, {
    String target = '',
    bool accept = false,
    int prompt = 0,
  }) async {
    if (_closed || !_hello || _transport == null) {
      throw StateError('Connectivity daemon unavailable');
    }
    await _transport!.send(
      ProjectionIpcMessage(
        ProjectionIpcKind.connectivityCommand,
        utf8.encode(
          jsonEncode({
            'action': action,
            'target': target,
            'accept': accept,
            'prompt': prompt,
          }),
        ),
      ),
    );
  }

  bool _manageForeground = false;
  @override
  bool foregroundSupported = false;
  @override
  void manageForeground() => _manageForeground = true;
  @override
  Future<void> setForeground(String sessionId, bool selected) => _send(
    ProjectionIpcKind.foreground,
    ProjectionIpcWriter()..string(selected ? sessionId : ''),
  );

  final bool connectivityOnly;
  final ProjectionVehicleTelemetry Function()? vehicleTelemetry;
  Timer? _telemetryTimer;
  bool _sendingTelemetry = false;
  bool _vehicleNightSupported = false;
  ProjectionVehicleTelemetry? _lastTelemetry;
  final _heartbeat = Stopwatch();
  Future<void> _sendTelemetry() async {
    final transport = _transport;
    if (_sendingTelemetry || _closed || !_hello || transport == null) return;
    _sendingTelemetry = true;
    try {
      final sample = vehicleTelemetry!();
      if (sample == _lastTelemetry &&
          _heartbeat.elapsed < const Duration(seconds: 1)) {
        return;
      }
      final values = [
        sample.speedMmPerSecond,
        sample.rpmMilli,
        sample.temperatureMilliCelsius,
        if (_vehicleNightSupported)
          switch (sample.nightMode) {
            true => 1,
            false => 0,
            null => null,
          },
      ];
      var mask = 0;
      for (var index = 0; index < values.length; index++) {
        if (values[index] != null) mask |= 1 << index;
      }
      if (sample == _lastTelemetry && mask == 0) return;
      final payload = ProjectionIpcWriter()..uint8(mask);
      for (final value in values.nonNulls) {
        payload.uint32(value.toUnsigned(32));
      }
      await transport.send(
        ProjectionIpcMessage(
          ProjectionIpcKind.vehicleTelemetry,
          payload.takeBytes(),
        ),
      );
      _lastTelemetry = sample;
      _heartbeat
        ..reset()
        ..start();
    } on Object {
      // The transport listener reports connection loss. Retry the newest snapshot.
    } finally {
      _sendingTelemetry = false;
    }
  }

  final String socketPath;
  ProjectionPreferences preferences;
  ProjectionConfigurationState _configuration =
      const ProjectionConfigurationState();
  final _configurationChanges =
      StreamController<ProjectionConfigurationState>.broadcast(sync: true);
  int _revision = 0;
  bool _hello = false;
  bool _requestedLanes = false;
  bool _requestedNavDetails = false;
  bool _awaitingLaneSnapshot = false;
  bool _metadataWarning = false;
  @override
  ProjectionConfigurationState get configuration => _configuration;
  @override
  Stream<ProjectionConfigurationState> get configurationChanges =>
      _configurationChanges.stream;
  final DiagnosticsService diagnostics;
  final ProjectionControlTransportFactory _transportFactory;
  final StreamController<ProjectionSnapshot> _changes =
      StreamController<ProjectionSnapshot>.broadcast(sync: true);
  final Map<String, ProjectionDevice> _devices = {};
  final Map<String, ProjectionSession> _sessions = {};
  ProjectionControlTransport? _transport;
  StreamSubscription<ProjectionIpcMessage>? _subscription;
  ProjectionSnapshot _current = ProjectionSnapshot(backendAvailable: false);
  String? _activeSessionId;
  bool _closed = false;

  @override
  ProjectionProtocol get protocol => ProjectionProtocol.androidAuto;
  @override
  ProjectionSnapshot get current => _current;
  @override
  Stream<ProjectionSnapshot> get changes => _changes.stream;

  @override
  Future<void> start() async {
    if (_closed) throw StateError('Projection backend is closed.');
    try {
      final transport = await _transportFactory(socketPath);
      if (_closed) {
        await transport.close();
        return;
      }
      _transport = transport;
      _subscription = transport.messages.listen(
        _handleMessage,
        onError: (Object error, StackTrace stackTrace) {
          _fail(
            'Projection sidecar protocol failed: $error',
            error,
            stackTrace,
          );
        },
        onDone: () {
          if (!_closed && (_hello || _current.failureMessage == null)) {
            _fail('Projection sidecar disconnected.');
          }
        },
      );
      await transport.send(const ProjectionIpcMessage(ProjectionIpcKind.hello));
    } on Object catch (error, stackTrace) {
      _fail(
        'Could not connect to Android Auto projection sidecar at "$socketPath".',
        error,
        stackTrace,
      );
    }
  }

  void _handleMessage(ProjectionIpcMessage message) {
    try {
      final reader = ProjectionIpcReader(message.payload);
      switch (message.kind) {
        case ProjectionIpcKind.connectivity:
          final info =
              jsonDecode(utf8.decode(message.payload)) as Map<String, dynamic>;
          if (!foregroundSupported &&
              _manageForeground &&
              info['projection_foreground_available'] == true) {
            foregroundSupported = true;
            // Retain this gate across sessions; a newly plugged-in Android
            // phone needs a fresh foreground grant before opening a microphone.
            unawaited(
              _transport!
                  .send(
                    ProjectionIpcMessage(
                      ProjectionIpcKind.foreground,
                      (ProjectionIpcWriter()..string('')).takeBytes(),
                    ),
                  )
                  .catchError((Object error) {
                    _fail('Could not initialize foreground selection.', error);
                  }),
            );
          }
          _vehicleNightSupported = info['vehicle_night_mode_available'] == true;
          _connectivity = ConnectivitySnapshot.fromJson(info);
          if (_hello &&
              !connectivityOnly &&
              vehicleTelemetry != null &&
              info['vehicle_telemetry_available'] == true &&
              _telemetryTimer == null) {
            _telemetryTimer = Timer.periodic(
              const Duration(milliseconds: 250),
              (_) => _sendTelemetry(),
            );
            unawaited(_sendTelemetry());
          }
          if (_hello &&
              !_requestedLanes &&
              !connectivityOnly &&
              info['navigation_lanes_available'] == true) {
            _requestedLanes = true;
            _requestedNavDetails = info['navigation_details_available'] == true;
            _awaitingLaneSnapshot = true;
            unawaited(
              _transport!
                  .send(
                    ProjectionIpcMessage(
                      ProjectionIpcKind.subscribeNavigationLanes,
                      _requestedNavDetails ? const [2] : const [],
                    ),
                  )
                  .catchError((Object error) {
                    diagnostics.warning(
                      'projection.navigation',
                      'Could not subscribe to lane guidance: $error',
                    );
                  }),
            );
          }
          _connectivityChanges.add(_connectivity);
          return;
        case ProjectionIpcKind.connectivityCommand:
          throw const FormatException('Daemon sent connectivity request');
        case ProjectionIpcKind.hello:
          if (!reader.isDone) throw const FormatException('Malformed hello.');
          _hello = true;
          unawaited(
            connectivityCommand(
              'projectionEnabled',
              accept: !connectivityOnly,
            ).catchError((Object error) {
              diagnostics.warning(
                'connectivity',
                'Projection enable request failed: $error',
              );
            }),
          );
          return;
        case ProjectionIpcKind.capabilities:
          _handleCapabilities(reader);
          unawaited(
            requestConfiguration(preferences)
                .catchError((Object error, StackTrace stack) {
                  _fail('Could not send projection preferences.', error, stack);
                }),
          );
          return;
        case ProjectionIpcKind.configuration:
          _handleConfiguration(reader);
          return;
        case ProjectionIpcKind.metadata:
          try {
            _handleMetadata(reader);
          } on Object {
            // Optional metadata cannot tear down otherwise valid native media.
            if (!_metadataWarning) {
              _metadataWarning = true;
              diagnostics.warning(
                'projection.metadata',
                'Discarded malformed optional metadata; further warnings suppressed for this connection.',
              );
            }
          }
          return;
        case ProjectionIpcKind.vehicleTelemetry:
        case ProjectionIpcKind.foreground:
        case ProjectionIpcKind.subscribeNavigationLanes:
        case ProjectionIpcKind.configure:
          throw const FormatException(
            'Daemon sent client configuration request.',
          );
        case ProjectionIpcKind.device:
          final device = ProjectionDevice(
            id: reader.string(),
            displayName: reader.string(),
            protocol: _enumAt(ProjectionProtocol.values, reader.uint8()),
            transport: _enumAt(ProjectionTransport.values, reader.uint8()),
          );
          _requireDone(reader);
          _devices[device.id] = device;
          _publish();
          return;
        case ProjectionIpcKind.deviceRemoved:
          _devices.remove(reader.string());
          _requireDone(reader);
          _publish();
          return;
        case ProjectionIpcKind.session:
          final id = reader.string();
          final deviceId = reader.string();
          final state = _enumAt(ProjectionSessionState.values, reader.uint8());
          final failure = reader.string();
          final hostReturnRevision = reader.uint32();
          _requireDone(reader);
          final device = _devices[deviceId];
          if (device == null) {
            throw FormatException(
              'Session references unknown device "$deviceId".',
            );
          }
          final previous = _sessions[id];
          _sessions[id] = ProjectionSession(
            id: id,
            device: device,
            state: state,
            metadata:
                state == ProjectionSessionState.failed ||
                    state == ProjectionSessionState.disconnected
                ? null
                : previous?.metadata,
            videoStreams: previous?.videoStreams ?? const [],
            audioStreams: previous?.audioStreams ?? const [],
            failureMessage: failure.isEmpty ? null : failure,
            hostReturnRevision: hostReturnRevision,
          );
          _publish();
          return;
        case ProjectionIpcKind.sessionRemoved:
          final removed = reader.string();
          _requireDone(reader);
          _sessions.remove(removed);
          if (_activeSessionId == removed) _activeSessionId = null;
          _publish();
          return;
        case ProjectionIpcKind.videoStream:
          _handleVideoStream(reader);
          return;
        case ProjectionIpcKind.audioStream:
          _handleAudioStream(reader);
          return;
        case ProjectionIpcKind.error:
          final message = reader.string();
          _requireDone(reader);
          _fail(message);
          return;
        case ProjectionIpcKind.connect ||
            ProjectionIpcKind.disconnect ||
            ProjectionIpcKind.activate ||
            ProjectionIpcKind.touch ||
            ProjectionIpcKind.button ||
            ProjectionIpcKind.rotary ||
            ProjectionIpcKind.videoVisibility ||
            ProjectionIpcKind.audioGain:
          throw FormatException(
            'Sidecar sent command-only message ${message.kind.name}.',
          );
      }
    } on Object catch (error, stackTrace) {
      _fail('Malformed projection IPC message: $error', error, stackTrace);
    }
  }

  ProjectionPreferences _readPreferences(ProjectionIpcReader r) {
    final width = r.uint16(),
        height = r.uint16(),
        dpi = r.uint16(),
        fps = r.uint8(),
        side = r.uint8();
    if (side > 1) throw const FormatException('Invalid driver side');
    return ProjectionPreferences(
      width: width,
      height: height,
      dpi: dpi,
      framesPerSecond: fps,
      driverSide: ProjectionDriverSide.values[side],
      viewInsets: ProjectionInsets(
        left: r.uint16().toDouble(),
        top: r.uint16().toDouble(),
        right: r.uint16().toDouble(),
        bottom: r.uint16().toDouble(),
      ),
      safeInsets: ProjectionInsets(
        left: r.uint16().toDouble(),
        top: r.uint16().toDouble(),
        right: r.uint16().toDouble(),
        bottom: r.uint16().toDouble(),
      ),
    );
  }

  void _handleCapabilities(ProjectionIpcReader r) {
    if (!_hello) throw const FormatException('Capabilities before hello');
    final status = r.uint8();
    if (status > 3) throw const FormatException('Unknown readiness');
    final detail = r.string();
    final resolutions = <(int, int)>[];
    final count = r.uint8();
    for (var i = 0; i < count; i++) {
      resolutions.add((r.uint16(), r.uint16()));
    }
    final fps = <int>[];
    final fpsCount = r.uint8();
    for (var i = 0; i < fpsCount; i++) {
      fps.add(r.uint8());
    }
    final minimum = r.uint16(), maximum = r.uint16();
    final defaults = _readPreferences(r);
    final audio = <ProjectionAudioFormat>[];
    final audioCount = r.uint8();
    for (var i = 0; i < audioCount; i++) {
      final role = r.uint8();
      if (role > 2) throw const FormatException('Invalid audio role');
      audio.add(
        ProjectionAudioFormat(
          ['Media', 'Speech/navigation', 'System'][role],
          r.uint16(),
          r.uint8(),
          r.uint8(),
        ),
      );
    }
    _requireDone(r);
    final caps = ProjectionCapabilities(
      resolutions: resolutions,
      frameRates: fps,
      minimumDpi: minimum,
      maximumDpi: maximum,
      defaults: defaults,
      audio: audio,
    );
    if (!caps.supports(defaults)) {
      throw const FormatException('Invalid capability defaults');
    }
    _configuration = ProjectionConfigurationState(
      readiness: ProjectionReadiness.values[status + 1],
      message: detail,
      capabilities: caps,
    );
    _configurationChanges.add(_configuration);
    _publish(
      backendAvailable: status == 0,
      failureMessage: status == 0 ? null : detail,
    );
  }

  void _handleConfiguration(ProjectionIpcReader r) {
    final revision = r.uint32();
    final accepted = r.uint8();
    final reason = r.string();
    final pending = _readPreferences(r);
    final id = r.string();
    final active = id.isEmpty ? null : _readPreferences(r);
    _requireDone(r);
    if (accepted > 1) {
      throw const FormatException('Invalid configuration acknowledgement');
    }
    // Initial session snapshot is authoritative even while our first request is in flight.
    if (revision < _configuration.revision ||
        (revision != 0 && revision < _revision)) {
      return;
    }
    _configuration = ProjectionConfigurationState(
      readiness: _configuration.readiness,
      message: _configuration.message,
      capabilities: _configuration.capabilities,
      pending: pending,
      active: active,
      sessionId: id.isEmpty ? null : id,
      revision: revision,
      accepted: accepted == 1,
      rejection: reason.isEmpty ? null : reason,
    );
    _configurationChanges.add(_configuration);
  }

  @override
  Future<void> requestConfiguration(ProjectionPreferences value) async {
    preferences = value;
    if (!_hello || _transport == null || _closed) {
      throw StateError('Projection control unavailable');
    }
    final w = ProjectionIpcWriter()
      ..uint32(++_revision)
      ..uint16(value.width)
      ..uint16(value.height)
      ..uint16(value.dpi)
      ..uint8(value.framesPerSecond)
      ..uint8(value.driverSide.index);
    for (final v in [value.viewInsets, value.safeInsets]) {
      w
        ..uint16(v.left.toInt())
        ..uint16(v.top.toInt())
        ..uint16(v.right.toInt())
        ..uint16(v.bottom.toInt());
    }
    await _transport!.send(
      ProjectionIpcMessage(ProjectionIpcKind.configure, w.takeBytes()),
    );
  }

  void _handleMetadata(ProjectionIpcReader r) {
    final sessionId = r.string(), deviceId = r.string();
    final session = _sessions[sessionId];
    if (session == null ||
        session.device.id != deviceId ||
        session.state == ProjectionSessionState.failed ||
        session.state == ProjectionSessionState.disconnected) {
      return;
    }
    final revision = r.uint32(), timestamp = r.uint64();
    bool present() {
      final v = r.uint8();
      if (v > 1) throw const FormatException('Invalid presence');
      return v == 1;
    }

    String? text() {
      if (!present()) return null;
      final value = r.string();
      if (utf8.encode(value).length > 1024 || value.contains('\u0000')) {
        throw const FormatException('Invalid text');
      }
      return value;
    }

    int? millis() {
      if (!present()) return null;
      final value = r.uint64();
      if (value > 9007199254740991) throw const FormatException('Invalid time');
      return value;
    }

    final received = present();
    final title = text(), artist = text(), album = text();
    final playback = _enumAt(MediaPlaybackState.values, r.uint8());
    final application = text(), position = millis(), duration = millis();
    final name = text(), manufacturer = text(), model = text();
    final battery = r.uint8(), critical = r.uint8();
    final artworkPath = text();
    final playlist = text();
    bool? mode() => switch (r.uint8()) {
      0 => null,
      1 => false,
      2 => true,
      _ => throw const FormatException('Invalid playback mode'),
    };
    final shuffle = mode(), repeat = mode(), repeatOne = mode();
    final ratingPresent = present();
    final ratingBits = ratingPresent ? r.uint32() : null;
    final rating = ratingBits == null
        ? null
        : ratingBits >= 0x80000000
        ? ratingBits - 0x100000000
        : ratingBits;
    final commands = r.uint16();
    if (commands & ~2047 != 0) {
      throw const FormatException('Invalid input capabilities');
    }
    var hasLaneTail = false;
    List<ProjectionLane> readLanes() {
      if (r.isDone) return const [];
      if (!_requestedLanes) throw const FormatException('Unexpected lane data');
      hasLaneTail = true;
      final count = r.uint8();
      if (count > 12) throw const FormatException('Too many lanes');
      return List.unmodifiable(
        List.generate(count, (_) {
          final arrows = r.uint8();
          if (arrows > 8) {
            throw const FormatException('Too many lane directions');
          }
          return ProjectionLane(
            List.generate(arrows, (_) {
              final angle = r.int16();
              if (angle < -360 || angle > 360) {
                throw const FormatException('Invalid lane direction');
              }
              return (angle: angle, recommended: present());
            }),
          );
        }),
      );
    }

    ProjectionNavigation readNavigation() {
      final instruction = text(),
          road = text(),
          destination = text(),
          eta = text();
      final distance = present() ? r.uint32() : null;
      final lanes = readLanes();
      final details = _requestedNavDetails && hasLaneTail;
      return ProjectionNavigation(
        instruction: instruction,
        road: road,
        destination: destination,
        eta: eta,
        distanceMeters: distance,
        lanes: lanes,
        maneuverType: details ? text() : null,
        roundaboutExit: details && present() ? r.uint8() : null,
        remainingDistanceMeters: details && present() ? r.uint32() : null,
        remainingTimeSeconds: details && present() ? r.uint32() : null,
      );
    }

    final navigation = switch (r.uint8()) {
      0 => null,
      1 => readNavigation(),
      2 => const ProjectionNavigation(rerouting: true),
      _ => throw const FormatException('Invalid navigation status'),
    };
    _requireDone(r);
    if ((battery > 100 && battery != 255) ||
        critical > 2 ||
        timestamp > 9007199254740991) {
      throw const FormatException('Invalid phone state');
    }
    final currentRevision = session.metadata?.revision;
    if (currentRevision != null &&
        (revision < currentRevision ||
            (revision == currentRevision &&
                !(hasLaneTail && _awaitingLaneSnapshot)))) {
      return;
    }
    if (hasLaneTail) _awaitingLaneSnapshot = false;
    _sessions[sessionId] = ProjectionSession(
      id: session.id,
      device: session.device,
      hostReturnRevision: session.hostReturnRevision,
      state: session.state,
      videoStreams: session.videoStreams,
      audioStreams: session.audioStreams,
      failureMessage: session.failureMessage,
      phoneDucking: session.phoneDucking,
      metadata: ProjectionSessionMetadata(
        revision: revision,
        updatedAtMs: timestamp,
        navigation: navigation,
        shortcuts: Set.unmodifiable({
          if (commands & 32 != 0) ProjectionInputButton.openNavigation,
          if (commands & 64 != 0) ProjectionInputButton.openMedia,
          if (commands & 512 != 0) ProjectionInputButton.zoomIn,
          if (commands & 1024 != 0) ProjectionInputButton.zoomOut,
        }),
        mediaCommands: List.unmodifiable([
          if (commands & 1 != 0) 'previous',
          if (commands & 2 != 0) 'play',
          if (commands & 4 != 0) 'pause',
          if (commands & 8 != 0) 'next',
          if (commands & 16 != 0) 'playPause',
          if (commands & 128 != 0) 'rewind',
          if (commands & 256 != 0) 'fastForward',
        ]),
        media: received
            ? MediaDetails(
                title: title,
                artist: artist,
                album: album,
                artworkPath: artworkPath,
                playback: playback,
                application: application,
                positionMs: position,
                durationMs: duration,
                playlist: playlist,
                shuffle: shuffle,
                repeat: repeat,
                repeatOne: repeatOne,
                rating: rating,
              )
            : null,
        phone: PhoneDetails(
          displayName: name,
          manufacturer: manufacturer,
          model: model,
          batteryPercent: battery == 255 ? null : battery,
          criticalBattery: critical == 0 ? null : critical == 2,
        ),
      ),
    );
    _publish();
  }

  void _handleVideoStream(ProjectionIpcReader reader) {
    final sessionId = reader.string();
    final session = _sessions[sessionId];
    if (session == null) {
      throw FormatException('Video stream references unknown session.');
    }
    final stream = ProjectionVideoStream(
      id: reader.string(),
      sessionId: sessionId,
      role: _enumAt(ProjectionVideoRole.values, reader.uint8()),
      codec: _enumAt(ProjectionVideoCodec.values, reader.uint8()),
      width: reader.uint16(),
      height: reader.uint16(),
      framesPerSecond: reader.uint8(),
      contentInsets: ProjectionInsets(
        left: reader.uint16().toDouble(),
        top: reader.uint16().toDouble(),
        right: reader.uint16().toDouble(),
        bottom: reader.uint16().toDouble(),
      ),
      safeInsets: ProjectionInsets(
        left: reader.uint16().toDouble(),
        top: reader.uint16().toDouble(),
        right: reader.uint16().toDouble(),
        bottom: reader.uint16().toDouble(),
      ),
      visible: reader.uint8() != 0,
      focused: reader.uint8() != 0,
      presentationRevision: reader.uint32(),
    );
    _requireDone(reader);
    final streams = [
      for (final current in session.videoStreams)
        if (current.id != stream.id) current,
      stream,
    ];
    _sessions[sessionId] = ProjectionSession(
      id: session.id,
      device: session.device,
      hostReturnRevision: session.hostReturnRevision,
      state: session.state,
      metadata: session.metadata,
      videoStreams: streams,
      audioStreams: session.audioStreams,
      failureMessage: session.failureMessage,
    );
    _publish();
  }

  void _handleAudioStream(ProjectionIpcReader reader) {
    final sessionId = reader.string();
    final session = _sessions[sessionId];
    if (session == null) {
      throw FormatException('Audio stream references unknown session.');
    }
    final stream = ProjectionAudioStream(
      id: reader.string(),
      sessionId: sessionId,
      role: _enumAt(ProjectionAudioRole.values, reader.uint8()),
      active: reader.uint8() != 0,
      hasFocus: reader.uint8() != 0,
      sampleRate: reader.uint16(),
      bitsPerSample: reader.uint8(),
      channelCount: reader.uint8(),
    );
    _requireDone(reader);
    final streams = [
      for (final current in session.audioStreams)
        if (current.id != stream.id) current,
      stream,
    ];
    _sessions[sessionId] = ProjectionSession(
      id: session.id,
      device: session.device,
      hostReturnRevision: session.hostReturnRevision,
      state: session.state,
      metadata: session.metadata,
      videoStreams: session.videoStreams,
      audioStreams: streams,
      failureMessage: session.failureMessage,
    );
    _publish();
  }

  static T _enumAt<T>(List<T> values, int index) {
    if (index >= values.length) {
      throw FormatException('Unknown projection enum value $index.');
    }
    return values[index];
  }

  static void _requireDone(ProjectionIpcReader reader) {
    if (!reader.isDone) {
      throw const FormatException('Trailing IPC payload data.');
    }
  }

  void _publish({bool? backendAvailable, String? failureMessage}) {
    final next = ProjectionSnapshot(
      backendAvailable: backendAvailable ?? _current.backendAvailable,
      devices: _devices.values,
      sessions: _sessions.values,
      activeSessionId: _activeSessionId,
      failureMessage:
          failureMessage ??
          ((backendAvailable ?? _current.backendAvailable)
              ? null
              : _configuration.message),
    );
    if (next == _current) return;
    _current = next;
    _changes.add(next);
  }

  void _fail(String message, [Object? error, StackTrace? stackTrace]) {
    if (_closed) return;
    _hello = false;
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
    _lastTelemetry = null;
    _vehicleNightSupported = false;
    foregroundSupported = false;
    _requestedLanes = false;
    _requestedNavDetails = false;
    _awaitingLaneSnapshot = false;
    _connectivity = const ConnectivitySnapshot();
    _connectivityChanges.add(_connectivity);
    _configuration = ProjectionConfigurationState(message: message);
    _configurationChanges.add(_configuration);
    _devices.clear();
    _sessions.clear();
    _activeSessionId = null;
    diagnostics.error(
      'projection.androidAuto',
      message,
      error: error,
      stackTrace: stackTrace,
    );
    _publish(backendAvailable: false, failureMessage: message);
  }

  Future<void> _send(ProjectionIpcKind kind, ProjectionIpcWriter writer) async {
    if (_closed) throw StateError('Projection backend is closed.');
    final transport = _transport;
    if (transport == null || !_current.backendAvailable) {
      throw StateError('Projection sidecar is unavailable.');
    }
    await transport.send(ProjectionIpcMessage(kind, writer.takeBytes()));
  }

  @override
  Future<void> connect(String deviceId) =>
      _send(ProjectionIpcKind.connect, ProjectionIpcWriter()..string(deviceId));

  @override
  Future<void> disconnect(String sessionId) => _send(
    ProjectionIpcKind.disconnect,
    ProjectionIpcWriter()..string(sessionId),
  );

  @override
  Future<void> activate(String sessionId) async {
    await _send(
      ProjectionIpcKind.activate,
      ProjectionIpcWriter()..string(sessionId),
    );
    if (_closed || !_sessions.containsKey(sessionId)) return;
    _activeSessionId = sessionId;
    _publish();
  }

  @override
  Future<void> sendTouch(String sessionId, ProjectionTouch touch) => _send(
    ProjectionIpcKind.touch,
    ProjectionIpcWriter()
      ..string(sessionId)
      ..uint16(touch.pointerId)
      ..uint8(touch.phase.index)
      ..float32(touch.x)
      ..float32(touch.y),
  );

  @override
  Future<void> sendButton(
    String sessionId,
    ProjectionInputButton button, {
    required bool pressed,
  }) {
    if (pressed &&
        (button == ProjectionInputButton.openNavigation ||
            button == ProjectionInputButton.openMedia ||
            button == ProjectionInputButton.zoomIn ||
            button == ProjectionInputButton.zoomOut)) {
      final session = _sessions[sessionId];
      if (session?.metadata?.shortcuts.contains(button) != true ||
          session?.state != ProjectionSessionState.streaming ||
          session?.videoStreams.any(
                (stream) =>
                    stream.role == ProjectionVideoRole.main &&
                    stream.visible &&
                    stream.focused,
              ) !=
              true) {
        throw StateError(
          'Android Auto does not own the requested screen shortcut.',
        );
      }
    }
    return _send(
      ProjectionIpcKind.button,
      ProjectionIpcWriter()
        ..string(sessionId)
        ..uint8(button.index)
        ..uint8(pressed ? 1 : 0),
    );
  }

  @override
  Future<void> sendRotary(String sessionId, int detents) => _send(
    ProjectionIpcKind.rotary,
    ProjectionIpcWriter()
      ..string(sessionId)
      ..int16(detents),
  );

  @override
  Future<void> setVideoVisibility(String streamId, bool visible) => _send(
    ProjectionIpcKind.videoVisibility,
    ProjectionIpcWriter()
      ..string(streamId)
      ..uint8(visible ? 1 : 0),
  );

  @override
  Future<void> setAudioGain(String sessionId, String streamId, double gain) {
    if (!gain.isFinite || gain < 0 || gain > 1) {
      return Future.error(RangeError.range(gain, 0, 1, 'gain'));
    }
    return _send(
      ProjectionIpcKind.audioGain,
      ProjectionIpcWriter()
        ..string(sessionId)
        ..string(streamId)
        ..float32(gain),
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _telemetryTimer?.cancel();
    await _subscription?.cancel();
    await _transport?.close();
    await _connectivityChanges.close();
    await _configurationChanges.close();
    await _changes.close();
  }
}
