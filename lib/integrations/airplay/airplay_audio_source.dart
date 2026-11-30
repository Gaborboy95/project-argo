import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/audio/audio_service.dart';
import '../../core/audio/audio_types.dart';
import '../../core/diagnostics/diagnostics_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';

/// The native receiver owns its listening socket and PCM pipe. This adapter
/// exchanges only readiness, playback state and the entertainment focus gain.
final class AirPlayAudioSource {
  static const id = 'airplay.music';
  final CachedMediaSessionService media;
  final AudioService audio;
  final DiagnosticsService diagnostics;
  final Future<void> Function() takeEntertainment;
  final String executable;
  final Map<String, String> environment;
  late final MediaProvider _provider;
  late final StreamSubscription<Object?> _selection, _focus;
  Process? _child;
  Future<void> _retiring = Future.value();
  var _revision = 0, _closed = false, _selected = false;
  MediaPlaybackState _playback = MediaPlaybackState.stopped;
  double? _sentGain;

  AirPlayAudioSource._(
    this.media,
    this.audio,
    this.diagnostics,
    this.takeEntertainment,
    this.executable,
    this.environment,
  );

  static Future<AirPlayAudioSource?> discover({
    required CachedMediaSessionService media,
    required AudioService audio,
    required DiagnosticsService diagnostics,
    required Map<String, String> environment,
    required Future<void> Function() takeEntertainment,
  }) async {
    final bundle = environment['ARGO_WIRELESS_BUNDLE'];
    final bin = bundle != null && Directory(bundle).isAbsolute
        ? '$bundle/bin'
        : File(Platform.resolvedExecutable).parent.path;
    final executable =
        environment['ARGO_AIRPLAY_AUDIO_HELPER'] ?? '$bin/argo-airplay-audio';
    if (!File(executable).isAbsolute || !await File(executable).exists()) {
      return null;
    }
    final probe = await Process.start(executable, [
      '--probe',
    ], environment: environment);
    unawaited(probe.stdout.drain<void>());
    unawaited(probe.stderr.drain<void>());
    try {
      if (await probe.exitCode.timeout(const Duration(seconds: 6)) != 0) {
        return null;
      }
    } on TimeoutException {
      probe.kill(ProcessSignal.sigkill);
      await probe.exitCode;
      return null;
    }
    final source = AirPlayAudioSource._(
      media,
      audio,
      diagnostics,
      takeEntertainment,
      executable,
      environment,
    );
    await audio.registerSource(
      AudioSource(id: id, role: AudioSourceRole.media),
    );
    source._provider = media.register(
      'airplay',
      select: (_) => source._activate(),
    );
    source._focus = audio.changes.listen((_) => source._gain());
    source._selection = media.changes.listen((snapshot) {
      final selected = snapshot.activeSourceId == id;
      if (selected == source._selected) return;
      source._selected = selected;
      source._gain();
      if (!selected) unawaited(source.stop());
    });
    source._publish();
    return source;
  }

  void _publish() {
    if (_closed) return;
    _provider.publish(++_revision, [
      MediaSourceState(
        id: id,
        kind: MediaSourceKind.airPlay,
        deviceId: id,
        sessionId: id,
        displayName: 'Argo Music',
        revision: _revision,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        details: MediaDetails(playback: _playback),
      ),
    ]);
  }

  Future<void> _activate() async {
    await _retiring;
    if (_closed) throw StateError('AirPlay source closed.');
    if (_child != null) return;
    final child = await Process.start(executable, [], environment: environment);
    if (_closed) {
      child.kill(ProcessSignal.sigkill);
      await child.exitCode;
      throw StateError('AirPlay source closed.');
    }
    final ready = Completer<void>();
    _child = child;
    _sentGain = null;
    // Native diagnostics go to stderr, independently of the status protocol.
    unawaited(child.stderr.drain<void>());
    unawaited(child.stdin.done.catchError((Object _) {}));
    child.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (event) {
        if (_closed || !identical(child, _child)) return;
        if (event == 'ready' && !ready.isCompleted) ready.complete();
        if (event == 'playing' || event == 'idle') {
          _playback = event == 'playing'
              ? MediaPlaybackState.playing
              : MediaPlaybackState.stopped;
          _publish();
        }
      },
    );
    unawaited(
      child.exitCode.then((code) async {
        if (!ready.isCompleted) {
          ready.completeError(StateError('AirPlay receiver exited ($code)'));
        }
        if (!identical(_child, child)) return;
        diagnostics.warning(
          'airplay.audio',
          'AirPlay receiver stopped ($code).',
        );
        await stop();
      }),
    );
    try {
      await ready.future.timeout(const Duration(seconds: 12));
      await takeEntertainment();
      if (_closed || !identical(_child, child)) {
        throw StateError('AirPlay receiver stopped.');
      }
      await audio.setSourceActive(id, true);
      if (_closed || !identical(_child, child)) {
        throw StateError('AirPlay receiver stopped.');
      }
      _gain();
    } on Object {
      await stop();
      rethrow;
    }
  }

  void _gain() {
    final child = _child;
    final gain = _selected
        ? audio.current.effectiveSourceGains[id] ?? 0.0
        : 0.0;
    if (child == null || _sentGain == gain) return;
    _sentGain = gain;
    try {
      child.stdin.writeln(gain);
    } on StateError {
      // The exit listener owns cleanup of a receiver that has just gone away.
    }
  }

  Future<void> stop() {
    final child = _child;
    if (child == null) return _retiring;
    _child = null;
    if (!_closed && media.current.activeSourceId == id) {
      media.reflectSelection(null);
    }
    _retiring = () async {
      try {
        await child.stdin.close();
      } on IOException {
        // Already exited.
      }
      try {
        await child.exitCode.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        child.kill();
        await child.exitCode.timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            child.kill(ProcessSignal.sigkill);
            return child.exitCode;
          },
        );
      }
      await audio.setSourceActive(id, false);
      _playback = MediaPlaybackState.stopped;
      _publish();
    }();
    return _retiring;
  }

  Future<void> close() async {
    _closed = true;
    await _selection.cancel();
    await _focus.cancel();
    await stop();
    _provider.close();
    await audio.unregisterSource(id);
  }
}
