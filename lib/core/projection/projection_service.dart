import 'projection_recovery.dart';

import 'dart:async';

import '../audio/audio_service.dart';
import '../audio/audio_snapshot.dart';
import '../audio/audio_types.dart';
import '../diagnostics/diagnostics_service.dart';
import 'projection_backend.dart';
import 'projection_models.dart';
import 'projection_types.dart';

abstract interface class ProjectionService {
  ProjectionSnapshot get current;
  Stream<ProjectionSnapshot> get changes;

  Future<void> connect(String deviceId);
  Future<void> disconnect(String sessionId);
  Future<void> activate(String sessionId);
  Future<void> sendTouch(String sessionId, ProjectionTouch touch);
  Future<void> sendButton(
    String sessionId,
    ProjectionInputButton button, {
    required bool pressed,
  });
  Future<void> sendRotary(String sessionId, int detents);
  Future<void> setVideoVisibility(String streamId, bool visible);
  Future<void> close();
}

/// Protocol-neutral projection state and its integration with Argo audio focus.
final class DefaultProjectionService
    implements ProjectionService, ProjectionRecovery {
  DefaultProjectionService._({
    required this.backend,
    required this.audio,
    required this.diagnostics,
  }) : _current = backend.current;

  static Future<DefaultProjectionService> start({
    required ProjectionBackend backend,
    required AudioService audio,
    required DiagnosticsService diagnostics,
  }) async {
    final service = DefaultProjectionService._(
      backend: backend,
      audio: audio,
      diagnostics: diagnostics,
    );
    try {
      await backend.start();
      service._current = backend.current;
      service._backendSubscription = backend.changes.listen(
        service._onBackendSnapshot,
        onError: service._onBackendError,
      );
      service._audioSubscription = audio.changes.listen((_) {
        service._scheduleGains();
      });
      service._scheduleAudio();
      return service;
    } on Object catch (error, stackTrace) {
      try {
        await service.close();
      } on Object {
        // Preserve the startup failure.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  final ProjectionBackend backend;
  final AudioService audio;
  final DiagnosticsService diagnostics;
  final StreamController<ProjectionSnapshot> _changes =
      StreamController<ProjectionSnapshot>.broadcast(sync: true);
  final Map<String, AudioFocusHandle> _focusHandles = {};
  final Map<String, double> _focusDuckingGains = {};
  final Map<String, double> _duckLevels = {};
  final Map<String, ProjectionDucking> _duckTargets = {};
  final Map<String, Timer> _duckTimers = {};
  final Set<String> _registeredAudioSources = {};
  ProjectionSnapshot _current;
  StreamSubscription<ProjectionSnapshot>? _backendSubscription;
  StreamSubscription<AudioSnapshot>? _audioSubscription;
  final Map<String, double> _sentAudioGains = {};
  Future<void>? _audioWork;
  bool _audioPending = false;
  bool _gainsRunning = false;
  Future<void>? _gainOperation;
  bool _entertainmentSelected = false;
  String? _entertainmentSession;
  int _entertainmentDecision = 0;
  bool _gainsPending = false;
  Timer? _gainDeadline;
  Timer? _retry;
  int _generation = 0;
  bool _focusFailed = false;
  ProjectionAudioFailure? _gainFailure;
  ProjectionAudioFailure? get _audioFailure =>
      _focusFailed ? ProjectionAudioFailure.focus : _gainFailure;
  ProjectionSnapshot? _authoritative;
  final Map<String, bool> _sourceActivity = {};
  bool _closed = false;
  bool _notificationPending = false;

  @override
  ProjectionSnapshot get current => _current;

  @override
  Stream<ProjectionSnapshot> get changes => _changes.stream;

  @override
  void invalidateRecovery() {
    if (backend case final ProjectionRecovery recovery) {
      recovery.invalidateRecovery();
    }
  }

  @override
  Future<void> recover(
    ProjectionSwitchRecovery decision, {
    bool returnToPrevious = false,
  }) {
    if (backend case final ProjectionRecovery recovery) {
      return recovery.recover(decision, returnToPrevious: returnToPrevious);
    }
    return Future.error(StateError('Projection recovery is unavailable'));
  }

  @override
  Future<void> connect(String deviceId) => backend.connect(deviceId);

  @override
  Future<void> disconnect(String sessionId) => backend.disconnect(sessionId);

  @override
  Future<void> activate(String sessionId) => backend.activate(sessionId);

  @override
  Future<void> sendTouch(String sessionId, ProjectionTouch touch) {
    touch.validate();
    return backend.sendTouch(sessionId, touch);
  }

  @override
  Future<void> sendButton(
    String sessionId,
    ProjectionInputButton button, {
    required bool pressed,
  }) => backend.sendButton(sessionId, button, pressed: pressed);

  @override
  Future<void> sendRotary(String sessionId, int detents) {
    if (detents == 0 || detents < -100 || detents > 100) {
      return Future.error(
        RangeError.range(detents, -100, 100, 'detents', 'Must be non-zero'),
      );
    }
    return backend.sendRotary(sessionId, detents);
  }

  @override
  Future<void> setVideoVisibility(String streamId, bool visible) =>
      backend.setVideoVisibility(streamId, visible);

  void _onBackendSnapshot(ProjectionSnapshot snapshot) {
    if (_closed) return;
    _generation++;
    _authoritative = snapshot;
    _publish();
    _scheduleAudio();
  }

  void _publish() {
    if (_closed) return;
    final snapshot = _authoritative ?? backend.current;
    final next = ProjectionSnapshot(
      backendAvailable: snapshot.backendAvailable,
      devices: snapshot.devices,
      sessions: snapshot.sessions,
      activeSessionId: snapshot.activeSessionId,
      failureMessage: snapshot.failureMessage,
      audioFailure: _audioFailure,
      failure: snapshot.failure,
      switchRecovery: snapshot.switchRecovery,
    );
    if (next == _current) return;
    _current = next;
    // Synchronous observers may issue another command. Publish once per turn
    // without reentering the broadcast controller or retaining old snapshots.
    if (_notificationPending) return;
    _notificationPending = true;
    scheduleMicrotask(() {
      _notificationPending = false;
      if (!_closed) _changes.add(_current);
    });
  }

  void _failedAudio(
    ProjectionAudioFailure cause,
    Object error,
    StackTrace stack,
  ) {
    if (_closed) return;
    if (cause == ProjectionAudioFailure.focus) {
      _focusFailed = true;
    } else {
      _gainFailure = cause;
    }
    _publish();
    diagnostics.error(
      'projection.audio',
      cause.message,
      error: error,
      stackTrace: stack,
    );
    // One retry timer, never one retry/future per arriving snapshot.
    _retry ??= Timer(const Duration(seconds: 1), () {
      _retry = null;
      _scheduleAudio();
    });
  }

  void _updatePhoneDucking() {
    final sessions = (_authoritative ?? backend.current).sessions;
    final live = {
      for (final s in sessions)
        if (s.state != ProjectionSessionState.disconnected &&
            s.state != ProjectionSessionState.failed)
          s.id,
    };
    for (final id in _duckTargets.keys.toList()) {
      if (live.contains(id) &&
          sessions.any((s) => s.id == id && s.phoneDucking != null)) {
        continue;
      }
      _duckTargets.remove(id);
      _duckLevels.remove(id);
      _duckTimers.remove(id)?.cancel();
    }
    for (final session in sessions) {
      final target = session.phoneDucking;
      if (!live.contains(session.id) ||
          target == null ||
          _duckTargets[session.id] == target) {
        continue;
      }
      _duckTargets[session.id] = target;
      _duckTimers.remove(session.id)?.cancel();
      final start = _duckLevels[session.id] ?? 1.0;
      if (target.rampMs == 0) {
        _duckLevels[session.id] = target.gain;
      } else {
        final clock = Stopwatch()..start();
        _duckTimers[session.id] = Timer.periodic(
          const Duration(milliseconds: 40),
          (timer) {
            final progress = (clock.elapsedMilliseconds / target.rampMs).clamp(
              0.0,
              1.0,
            );
            _duckLevels[session.id] = start + (target.gain - start) * progress;
            if (progress == 1) {
              timer.cancel();
              _duckTimers.remove(session.id);
            }
            _scheduleAudio();
          },
        );
      }
    }
  }

  void _scheduleAudio() {
    if (_closed) return;
    _updatePhoneDucking();
    _audioPending = true;
    if (_audioWork != null) return;
    _audioWork = _reconcileAudio().whenComplete(() {
      _audioWork = null;
      if (_audioPending && !_closed) _scheduleAudio();
    });
  }

  Future<void> _reconcileAudio() async {
    while (_audioPending && !_closed) {
      _audioPending = false;
      final generation = _generation;
      await _synchronizeAudio(_authoritative ?? backend.current, generation);
      if (!_closed && generation == _generation) _scheduleGains();
    }
  }

  void _scheduleGains() {
    if (_closed) return;
    _gainsPending = true;
    if (_gainsRunning) return;
    _gainsRunning = true;
    _gainOperation = _reconcileGains().whenComplete(() {
      _gainsRunning = false;
      _gainOperation = null;
      if (_gainsPending && !_closed) _scheduleGains();
    });
  }

  /// Entertainment selection affects only media gain, never video focus or
  /// navigation, calls and system prompts. Null selects an external provider.
  Future<void> selectEntertainment(String? sessionId) async {
    if (_closed) throw StateError('Projection service is closed.');
    final target = current.sessions
        .where(
          (s) =>
              s.id == sessionId &&
              s.state != ProjectionSessionState.failed &&
              s.state != ProjectionSessionState.disconnected,
        )
        .firstOrNull;
    if (sessionId != null && target == null) {
      throw StateError('Projection media session disappeared.');
    }
    final decision = ++_entertainmentDecision;
    _entertainmentSelected = true;
    _entertainmentSession = sessionId;
    _scheduleAudio();
    _scheduleGains();
    while (_gainOperation != null) {
      final work = _gainOperation!;
      await work.timeout(const Duration(seconds: 3));
    }
    if (_closed ||
        decision != _entertainmentDecision ||
        (sessionId != null &&
            !current.sessions.any(
              (s) =>
                  s.id == sessionId &&
                  s.device.id == target!.device.id &&
                  s.state != ProjectionSessionState.failed &&
                  s.state != ProjectionSessionState.disconnected,
            ))) {
      throw StateError('Projection media selection changed.');
    }
    if (_gainFailure != null) {
      throw StateError('Phone media gain could not be applied.');
    }
  }

  Future<void> _reconcileGains() async {
    while (_gainsPending && !_closed) {
      _gainsPending = false;
      final generation = _generation;
      try {
        await _applyAudioGains(_authoritative ?? backend.current, generation);
        if (!_closed && generation == _generation) {
          _gainFailure = null;
          _publish();
        }
      } on Object catch (error, stack) {
        _failedAudio(ProjectionAudioFailure.gain, error, stack);
        // Self-generated audio events must not turn failure into a busy loop.
        if (generation == _generation) _gainsPending = false;
      }
    }
  }

  void _onBackendError(Object error, StackTrace stackTrace) {
    diagnostics.error(
      'projection.backend',
      'Projection backend stream failed.',
      error: error,
      stackTrace: stackTrace,
    );
  }

  Future<void> _releaseSource(String sourceId) async {
    // Unregister must still run if release fails, and other owners must proceed.
    Object? failure;
    StackTrace? failureStack;
    try {
      await _focusHandles[sourceId]?.release();
      _focusHandles.remove(sourceId);
    } on Object catch (error, stack) {
      failure = error;
      failureStack = stack;
    }
    try {
      await audio.unregisterSource(sourceId);
      _registeredAudioSources.remove(sourceId);
      _focusDuckingGains.remove(sourceId);
      _sourceActivity.remove(sourceId);
      _focusHandles.remove(sourceId);
    } on Object catch (error, stack) {
      failure ??= error;
      failureStack ??= stack;
    }
    if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
  }

  Future<void> _synchronizeAudio(
    ProjectionSnapshot snapshot,
    int generation,
  ) async {
    final streams = <String, ProjectionAudioStream>{
      for (final session in snapshot.sessions)
        for (final stream in session.audioStreams)
          _audioSourceId(stream): stream,
    };
    final phoneGains = <String, double>{};
    for (final session in snapshot.sessions) {
      final gain = _duckLevels[session.id] ?? 1.0;
      if (gain >= 1) continue;
      final stream = ProjectionAudioStream(
        id: 'phone-requested-duck',
        sessionId: session.id,
        role: ProjectionAudioRole.speech,
        active: true,
        hasFocus: true,
      );
      final id = _audioSourceId(stream);
      streams[id] = stream;
      phoneGains[id] = gain;
    }
    var failed = false;
    for (final sourceId in _registeredAudioSources.toList()) {
      if (streams.containsKey(sourceId)) continue;
      try {
        await _releaseSource(sourceId);
      } on Object catch (error, stack) {
        failed = true;
        _failedAudio(ProjectionAudioFailure.focus, error, stack);
      }
    }
    for (final entry in streams.entries) {
      if (_closed || generation != _generation) return;
      final sourceId = entry.key;
      final stream = entry.value;
      try {
        if (!_registeredAudioSources.contains(sourceId)) {
          await audio.registerSource(
            AudioSource(
              id: sourceId,
              role: audioRoleForProjection(stream.role),
              gain: phoneGains.containsKey(sourceId) ? 0 : 1,
            ),
          );
          _registeredAudioSources.add(sourceId);
        }
        if (_closed || generation != _generation) return;
        if (_sourceActivity[sourceId] != stream.active) {
          await audio.setSourceActive(sourceId, stream.active);
          _sourceActivity[sourceId] = stream.active;
        }
        if (_closed || generation != _generation) return;
        final wantsFocus =
            stream.active &&
            stream.hasFocus &&
            _ownsAudio(snapshot, stream.sessionId, stream.role);
        if (wantsFocus &&
            (!_focusHandles.containsKey(sourceId) ||
                (phoneGains.containsKey(sourceId) &&
                    _focusDuckingGains[sourceId] != phoneGains[sourceId]))) {
          final next = await audio.requestFocus(
            sourceId,
            duckingGain: phoneGains[sourceId],
          );
          final previous = _focusHandles[sourceId];
          _focusHandles[sourceId] = next;
          if (phoneGains[sourceId] case final gain?) {
            _focusDuckingGains[sourceId] = gain;
          }
          await previous?.release();
        } else if (!wantsFocus) {
          await _focusHandles[sourceId]?.release();
          _focusHandles.remove(sourceId);
        }
      } on Object catch (error, stack) {
        failed = true;
        _failedAudio(ProjectionAudioFailure.focus, error, stack);
      }
    }
    if (!failed && _focusFailed) {
      _focusFailed = false;
      _publish();
    }
  }

  bool _ownsAudio(
    ProjectionSnapshot snapshot,
    String sessionId,
    ProjectionAudioRole role,
  ) {
    if (role == ProjectionAudioRole.media && _entertainmentSelected) {
      return _entertainmentSession == sessionId;
    }
    final phones = snapshot.sessions.where(
      (s) =>
          s.standbySupported &&
          s.state != ProjectionSessionState.failed &&
          s.state != ProjectionSessionState.disconnected,
    );
    return phones.length < 2 || snapshot.activeSessionId == sessionId;
  }

  Future<void> _applyAudioGains(
    ProjectionSnapshot snapshot,
    int generation,
  ) async {
    final present = <String>{};
    for (final session in snapshot.sessions) {
      for (final stream in session.audioStreams) {
        if (_closed || generation != _generation) return;
        final id = _audioSourceId(stream);
        if (!stream.active) {
          _sentAudioGains.remove(id);
          continue;
        }
        present.add(id);
        final allowed = _ownsAudio(snapshot, session.id, stream.role);
        final gain = allowed
            ? (audio.current.effectiveSourceGains[id] ?? 0)
            : 0.0;
        if (_sentAudioGains[id] == gain) continue;
        // A deadline reports degradation without abandoning the underlying call:
        // abandoning and retrying would accumulate unbounded native requests.
        _gainDeadline = Timer(const Duration(seconds: 2), () {
          _failedAudio(
            ProjectionAudioFailure.timeout,
            TimeoutException('Native projection gain deadline'),
            StackTrace.current,
          );
        });
        try {
          await backend.setAudioGain(session.id, stream.id, gain);
        } finally {
          _gainDeadline?.cancel();
          _gainDeadline = null;
        }
        if (_closed || generation != _generation) {
          _sentAudioGains.remove(id);
          return;
        }
        _sentAudioGains[id] = gain;
      }
    }
    _sentAudioGains.removeWhere((key, _) => !present.contains(key));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final timer in _duckTimers.values) {
      timer.cancel();
    }
    _duckTimers.clear();
    await _backendSubscription?.cancel();
    await _audioSubscription?.cancel();
    _retry?.cancel();
    _gainDeadline?.cancel();
    await _audioWork;
    for (final sourceId in _registeredAudioSources.toList()) {
      try {
        await _releaseSource(sourceId);
      } on Object catch (error, stack) {
        diagnostics.error(
          'projection.audio',
          'Could not release projection audio owner.',
          error: error,
          stackTrace: stack,
        );
      }
    }
    try {
      // Backend owns cancellation of its outstanding native requests. Do not
      // wait for an uncooperative gain Future before releasing that owner.
      await backend.close();
    } finally {
      await _changes.close();
    }
  }

  static String _audioSourceId(ProjectionAudioStream stream) =>
      'projection.${_stablePart(stream.sessionId)}.${_stablePart(stream.id)}';

  static String _stablePart(String value) {
    final normalized = value.toLowerCase().replaceAll(
      RegExp('[^a-z0-9_-]'),
      '_',
    );
    return normalized.isEmpty ? 'stream' : normalized;
  }
}

AudioSourceRole audioRoleForProjection(ProjectionAudioRole role) =>
    switch (role) {
      ProjectionAudioRole.media => AudioSourceRole.media,
      ProjectionAudioRole.speech => AudioSourceRole.navigation,
      ProjectionAudioRole.system => AudioSourceRole.system,
      ProjectionAudioRole.communication => AudioSourceRole.communication,
    };
