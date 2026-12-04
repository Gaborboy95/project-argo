import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'spotify_catalog.dart';
import 'spotify_resume.dart';

import '../../core/audio/audio_service.dart';
import '../../core/audio/audio_types.dart';
import '../../core/diagnostics/diagnostics_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';

class SpotifyPlaybackException implements Exception {
  const SpotifyPlaybackException(this.message);
  final String message;
}

/// Soloist renders PCM on the host. This client receives playback facts and
/// applies Argo's entertainment focus to the receiver's private PipeWire sink.
final class SpotifyConnectSource {
  SpotifyConnectSource._(
    this.media,
    this.audio,
    this.diagnostics,
    this.takeEntertainment,
    this._socketPath,
    this._setGain,
    this._catalog,
    this._resumeStore,
  );
  static const id = 'spotify.connect';
  final CachedMediaSessionService media;
  final AudioService audio;
  final DiagnosticsService diagnostics;
  final Future<void> Function() takeEntertainment;
  final String _socketPath;
  final SpotifyCatalog _catalog;
  SpotifyCatalog get catalog => _catalog;
  final SpotifyResumeStore? _resumeStore;
  Timer? _retryPosition;
  int _positionAttempts = 0;
  String? _pendingTrackStart;
  Timer? _checkpointTimer, _fadeTimer;
  SpotifyCheckpoint? _lastCheckpoint;
  Future<void> _writing = Future.value();
  bool _restoring = false, _manualControl = false;
  double _fade = 1;
  Map? _playbackSnapshot;
  String? _coverUrl, _coverPath;
  DateTime? _retryCoverAfter;
  final Future<void> Function(double) _setGain;
  late final MediaProvider _provider;
  late final StreamSubscription<Object?> _focus, _selection;
  HttpClient? _http;
  WebSocket? _ws;
  StreamSubscription<dynamic>? _events;
  Completer<void>? _ready, _reply;
  String? _pending;
  var _closed = false,
      _selected = false,
      _loggedIn = false,
      _deviceActive = false;
  var _epoch = 0, _revision = 0;
  MediaDetails _details = const MediaDetails();
  List<String> _commands = const [];
  double? _gain;
  Future<void> _controlTail = Future.value();
  Future<void> _gainTail = Future.value(), _retiring = Future.value();

  static Future<SpotifyConnectSource?> discover({
    required CachedMediaSessionService media,
    required AudioService audio,
    required DiagnosticsService diagnostics,
    required Future<void> Function() takeEntertainment,
    required String socketPath,
    Future<void> Function(double)? setGain,
    SpotifyCatalog? catalog,
    bool resumeOnStartup = false,
    File? resumeFile,
  }) async {
    if ((await FileStat.stat(socketPath)).type ==
        FileSystemEntityType.notFound) {
      return null;
    }
    final file = resumeFile ?? SpotifyResumeStore.defaultFile;
    final source = SpotifyConnectSource._(
      media,
      audio,
      diagnostics,
      takeEntertainment,
      socketPath,
      setGain ??
          (gain) async {
            final result = await Process.run('pactl', [
              'set-sink-volume',
              'argo_spotify_connect',
              gain.toStringAsFixed(5),
            ]);
            if (result.exitCode != 0) {
              throw StateError('Spotify audio route unavailable');
            }
          },
      catalog ?? SpotifyCatalog(),
      file == null ? null : SpotifyResumeStore(file),
    );
    try {
      source._lastCheckpoint = await source._resumeStore?.read();
    } on FileSystemException {
      diagnostics.warning(
        'spotify.connect',
        'Could not read Spotify playback position.',
      );
    }
    await audio.registerSource(
      AudioSource(id: id, role: AudioSourceRole.media),
    );
    source._provider = media.register(
      'spotify',
      select: (_) => source._activate(),
      execute: (_, command) => source._command(command),
    );
    source._focus = audio.changes.listen((_) => source._updateGain());
    source._selection = media.changes.listen((snapshot) {
      final selected = snapshot.activeSourceId == id;
      if (selected == source._selected) return;
      source._selected = selected;
      if (selected) {
        source._updateGain();
      } else {
        final deselected = source._ws;
        scheduleMicrotask(() {
          if (!source._selected && source._ws == deselected) {
            unawaited(source.stop());
          }
        });
      }
    });
    source._publish();
    if (resumeOnStartup) unawaited(source._resumeOnStartup());
    return source;
  }

  void _publish() {
    if (_closed) return;
    _provider.publish(++_revision, [
      MediaSourceState(
        id: id,
        kind: MediaSourceKind.spotifyConnect,
        deviceId: id,
        sessionId: '$id/$_epoch',
        displayName: 'Argo',
        revision: _revision,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        details: _details,
        commands: _loggedIn && _deviceActive ? _commands : const [],
      ),
    ]);
  }

  Future<void> _activate() async {
    await _retiring;
    if (_closed) throw StateError('Spotify source closed');
    if (_ws != null) return;
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    _http = http;
    http.connectionFactory = (_, _, _) => Socket.startConnect(
      InternetAddress(_socketPath, type: InternetAddressType.unix),
      0,
    );
    try {
      final ws = await WebSocket.connect(
        'ws://localhost/',
        customClient: http,
      ).timeout(const Duration(seconds: 16));
      if (_closed || _http != http) {
        await ws.close();
        throw StateError('Spotify source closed');
      }
      _ws = ws;
      final ready = _ready = Completer<void>();
      _events = ws.listen(
        (msg) => _event(msg),
        onDone: () => _lost(ws),
        onError: (Object _) => _lost(ws),
      );
      await ready.future.timeout(const Duration(seconds: 4));
      if (_restoring &&
          media.current.activeSourceId != null &&
          media.current.activeSourceId != id) {
        throw const SpotifyPlaybackException('Another media source is active.');
      }
      await takeEntertainment();
      if (_closed || _ws != ws) throw StateError('Spotify receiver stopped');
      await audio.setSourceActive(id, true);
      if (_closed || _ws != ws) throw StateError('Spotify receiver stopped');
    } on Object {
      await stop();
      rethrow;
    }
  }

  void _lost(WebSocket ws) {
    if (_ws != ws) return;
    diagnostics.warning('spotify.connect', 'Spotify receiver disconnected.');
    unawaited(stop());
  }

  void _send(String command, {String? uri, int? positionMs}) {
    _ws!.add(
      jsonEncode({
        'type': 'command',
        'command': command,
        'uri': ?uri,
        'position_ms': ?positionMs,
      }),
    );
  }

  static String _playableUri(String input) {
    var value = input.trim();
    final link = Uri.tryParse(value);
    if (link?.scheme == 'https' && link?.host == 'open.spotify.com') {
      final path = link!.pathSegments.where((p) => p.isNotEmpty).toList();
      if (path.length == 3 && path.first.startsWith('intl-')) path.removeAt(0);
      if (path.length == 2) value = 'spotify:${path.first}:${path.last}';
    }
    if (!RegExp(r'^spotify:(track|album|playlist|episode):[A-Za-z0-9]{22}$')
        .hasMatch(value)) {
      throw const SpotifyPlaybackException(
        'Enter a Spotify link or URI for a track, album, playlist or episode.',
      );
    }
    return value;
  }

  /// Browsing the catalog never takes audio focus. An explicit play request
  /// selects the local source and restores its Connect session if necessary.
  Future<void> play({String? uri}) async {
    final playableUri = uri == null ? null : _playableUri(uri);
    _manualControl = true;
    if (media.current.activeSourceId != id) await media.selectSource(id);
    final ws = _ws;
    await _serialize(() async {
      await _ensurePlaybackDevice(ws);
      await _request('play', uri: playableUri);
      _fadeIn();
    });
  }

  Future<void> _ensurePlaybackDevice(WebSocket? ws) async {
    _requireSelected(ws);
    await _waitUntil(
      ws!,
      () => _loggedIn,
      'Open Spotify once and choose Argo in the device list to link this receiver.',
    );
    if (!_deviceActive) {
      await _request('activate');
      await _waitUntil(
        ws,
        () => _deviceActive,
        'Argo could not become the active Spotify device. Try again.',
      );
    }
    _requireSelected(ws);
    if (!_loggedIn || !_deviceActive) {
      throw const SpotifyPlaybackException(
        'The Spotify playback session changed. Try again.',
      );
    }
  }

  Future<void> _resumeOnStartup() async {
    try {
      final saved = _lastCheckpoint;
      if (saved == null ||
          !saved.playing ||
          _closed ||
          _manualControl ||
          _http != null ||
          media.current.activeSourceId != null ||
          !audio.current.backendAvailable) {
        return;
      }
      _restoring = true;
      _fade = 0;
      await media.selectSource(id);
      final ws = _ws;
      await _serialize(() async {
        await _gainTail;
        if (!_restoring || _manualControl) return;
        _requireSelected(ws);
        await _ensurePlaybackDevice(ws);
        if (!_restoring || _manualControl) return;
        _send('get_state');
        await _waitUntil(
          ws!,
          () => _playbackSnapshot != null,
          'Spotify playback state unavailable.',
        );
        if (!_restoring || _manualControl) return;
        final sameItem = _details.trackId == saved.uri;
        if (!sameItem || _details.playback != MediaPlaybackState.playing) {
          await _request('play', uri: sameItem ? null : saved.uri);
        }
        _send('get_state');
        await _waitUntil(
          ws,
          () =>
              _details.trackId == saved.uri &&
              _details.playback == MediaPlaybackState.playing,
          'Spotify could not restore the last item.',
        );
        if (!_restoring || _manualControl) return;
        bool atSavedPosition() {
          final current = spotifyPosition(
            _playbackSnapshot,
            _details.durationMs,
          );
          return current != null && (current - saved.positionMs).abs() <= 1500;
        }

        if (!atSavedPosition()) {
          final actions = _playbackSnapshot?['available_actions'];
          if (actions is! Map || !actions.containsKey('seek')) {
            throw const SpotifyPlaybackException(
              'Spotify cannot seek in this item.',
            );
          }
          await _request('seek', positionMs: saved.positionMs);
          _send('get_state');
          await _waitUntil(
            ws,
            atSavedPosition,
            'Spotify could not restore the saved position.',
          );
        }
        if (!_restoring || _manualControl) return;
        if (!audio.current.backendAvailable) {
          throw const SpotifyPlaybackException('Audio output unavailable.');
        }
        _restoring = false;
        _remember();
        _fadeIn();
      });
    } on Object {
      if (_restoring && !_manualControl) {
        diagnostics.warning(
          'spotify.connect',
          'Spotify startup resume unavailable.',
        );
        await stop();
      }
    } finally {
      _restoring = false;
    }
  }

  void _fadeIn() {
    if (_fade == 1 || _fadeTimer != null) return;
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      _fade = (timer.tick / 20).clamp(0.0, 1.0);
      _updateGain();
      if (_fade == 1) {
        timer.cancel();
        _fadeTimer = null;
      }
    });
  }

  Future<void> _serialize(Future<void> Function() task) {
    final next = _controlTail.then((_) => task());
    _controlTail = next.catchError((Object _) {});
    return next;
  }

  void _requireSelected(WebSocket? ws) {
    if (_closed ||
        ws == null ||
        _ws != ws ||
        media.current.activeSourceId != id) {
      throw const SpotifyPlaybackException(
        'Spotify is no longer the selected source.',
      );
    }
  }

  Future<void> _waitUntil(
    WebSocket ws,
    bool Function() ready,
    String message,
  ) async {
    _requireSelected(ws);
    if (ready()) return;
    final changed = Completer<void>();
    final watch = media.changes.listen((_) {
      if (!changed.isCompleted &&
          (ready() || _ws != ws || media.current.activeSourceId != id)) {
        changed.complete();
      }
    });
    try {
      await changed.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => throw SpotifyPlaybackException(message),
      );
      _requireSelected(ws);
    } finally {
      await watch.cancel();
    }
  }

  static const _actions = {
    'play': 'play',
    'pause': 'pause',
    'next': 'skip_next',
    'previous': 'skip_prev',
  };
  Future<void> _command(String command) {
    _manualControl = true;
    final ws = _ws;
    return _serialize(() async {
      _requireSelected(ws);
      final action = _actions[command];
      if (action == null ||
          !_commands.contains(command) ||
          !_deviceActive ||
          !_loggedIn ||
          _ws == null) {
        throw StateError('Spotify control unavailable');
      }
      await _request(action);
      _fadeIn();
    });
  }

  Future<void> _request(String action, {String? uri, int? positionMs}) async {
    final reply = _reply = Completer<void>();
    _pending = action;
    try {
      _send(action, uri: uri, positionMs: positionMs);
      await reply.future.timeout(const Duration(seconds: 4));
    } on TimeoutException {
      // A late reply has no request ID and must not acknowledge the next press.
      await stop();
      rethrow;
    } finally {
      _pending = null;
      _reply = null;
    }
  }

  void _event(dynamic message) {
    if (message is! String || _ws == null) return;
    final dynamic event;
    try {
      event = jsonDecode(message);
    } on FormatException {
      return;
    }
    if (event is! Map) return;
    switch (event['type']) {
      case 'auth_state':
        _loggedIn = event['logged_in'] == true;
        _deviceActive = _loggedIn && event['is_active'] == true;
        if (_ready?.isCompleted == false) _ready!.complete();
        if (!_deviceActive) _clearTrack();
      case 'device_changed':
        _deviceActive = _loggedIn && event['is_active'] == true;
        if (!_deviceActive) {
          _clearTrack();
        } else {
          _send('get_state');
        }
      case 'playback_state':
        _deviceActive = _loggedIn && event['is_active'] == true;
        if (!_deviceActive) {
          _clearTrack();
          break;
        }
        _normalizePosition(event, event['position']);
        _playbackSnapshot = event;
        final url = _cover(event['item']);
        if (url != _coverUrl ||
            _retryCoverAfter?.isBefore(DateTime.now()) == true) {
          _coverUrl = url;
          _coverPath = null;
          _retryCoverAfter = null;
          if (url != null) unawaited(_resolveCover(url, _epoch));
        }
        _details = _readDetails(event, _coverPath);
        final actions = event['available_actions'];
        _commands = [
          if (actions is Map)
            for (final a in _actions.entries)
              if (actions.containsKey(a.value)) a.key,
        ];
        _remember();
        _recoverPosition();
      case 'position_sync':
        if (_playbackSnapshot case final state? when event['position'] is Map) {
          _normalizePosition(state, event['position']);
          _details = _readDetails(state, _coverPath);
          _remember();
          _recoverPosition();
        }
      case 'track_changed':
        final next = event['item'];
        if (_details.trackId != null &&
            next is Map &&
            next['uri'] != _details.trackId) {
          _pendingTrackStart = next['uri'] as String?;
        }
        if (_loggedIn && _deviceActive) _send('get_state');
        return;
      case 'playback_changed' || 'options_changed':
        if (_loggedIn && _deviceActive) _send('get_state');
        return;
      case 'command_result':
        if (_pending == event['command'] && _reply?.isCompleted == false) {
          _reply!.complete();
        }
        return;
      case 'error':
        if (_reply?.isCompleted == false) {
          _reply!.completeError(
            StateError('Spotify declined the playback command'),
          );
        }
        return;
      default:
        return;
    }
    _publish();
  }

  // Keep the receiver's position in one local timebase. Re-publishing metadata
  // or artwork must not reset the clock between genuine playback updates.
  void _normalizePosition(Map state, dynamic incoming) {
    final uri = switch (state['item']) {
      {'uri': String uri} => uri,
      _ => null,
    };
    final duration = switch (state['item']) {
      {'decorations': {'playback': {'duration_ms': int ms}}} => ms,
      _ => null,
    };
    final same = uri != null && uri == _details.trackId;
    if (!same) {
      _retryPosition?.cancel();
      _retryPosition = null;
      _positionAttempts = 0;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final playing = state['status'] == 'playing';
    final rate = !playing
        ? 0.0
        : switch (incoming) {
            {'speed': num speed} when speed >= 0 => speed.toDouble(),
            _ => 1.0,
          };
    final sample = {'position': incoming, 'status': state['status']};
    var ms = spotifyPosition(sample, duration, now: now);
    if (ms != null) {
      _retryPosition?.cancel();
      _retryPosition = null;
      _positionAttempts = 0;
    } else if (same) {
      ms = spotifyPosition(_playbackSnapshot, duration, now: now);
    } else if (uri != null && uri == _pendingTrackStart && playing) {
      ms = 0;
    }
    if (uri == _pendingTrackStart) _pendingTrackStart = null;
    state['position'] = ms == null
        ? null
        : {'position_ms': ms, 'timestamp_ms': now, 'speed': rate};
  }

  void _recoverPosition() {
    if (_details.trackId == null ||
        _details.positionMs != null ||
        _retryPosition != null ||
        _positionAttempts >= 3) {
      return;
    }
    _positionAttempts++;
    _retryPosition = Timer(Duration(seconds: _positionAttempts * 2), () {
      _retryPosition = null;
      if (_loggedIn && _deviceActive) _send('get_state');
    });
  }

  static String? _cover(dynamic item) {
    if (item is! Map || item['decorations'] is! Map) return null;
    final decorations = item['decorations'] as Map;
    final cover = decorations['visual_identity'];
    final images = cover is Map ? cover['cover'] : null;
    if (images is List) {
      final choices = <String, String>{
        for (final image in images)
          if (image case {'url': final String url, 'size': final String size})
            if (url.isNotEmpty) size: url,
      };
      for (final size in ['default', 'large', 'small', 'xlarge']) {
        if (choices[size] case final url?) return url;
      }
    }
    final parent = decorations['parent'];
    return parent is Map ? _cover(parent['entity']) : null;
  }

  Future<void> _resolveCover(String url, int epoch) async {
    final path = await _catalog.artwork(url);
    final state = _playbackSnapshot;
    if (_closed || _epoch != epoch || _coverUrl != url || state == null) return;
    if (path == null) {
      _retryCoverAfter = DateTime.now().add(const Duration(seconds: 30));
      return;
    }
    _coverPath = path;
    _details = _readDetails(state, path);
    _publish();
  }

  static MediaDetails _readDetails(Map event, String? artworkPath) {
    final item = event['item'];
    final d = item is Map ? item['decorations'] : null;
    final decorations = d is Map ? d : const {};
    String? nameOf(dynamic entity) => switch (entity) {
      {'decorations': {'identity': {'name': String value}}} => value,
      _ => null,
    };
    final artist = [
      if (decorations['creators'] case final List creators)
        for (final entry in creators)
          if (entry is Map && nameOf(entry['entity']) != null)
            nameOf(entry['entity'])!,
    ].join(', ');
    return MediaDetails(
      title: nameOf(item),
      artworkPath: artworkPath,
      artist: artist.isEmpty ? null : artist,
      album: switch (decorations['parent']) {
        {'entity': final entity} => nameOf(entity),
        _ => null,
      },
      trackId: switch (item) {
        {'uri': String uri} => uri,
        _ => null,
      },
      durationMs: switch (decorations['playback']) {
        {'duration_ms': int ms} => ms,
        _ => null,
      },
      positionMs: switch (event['position']) {
        {'position_ms': int ms} => ms,
        _ => null,
      },
      positionTimestampMs: switch (event['position']) {
        {'timestamp_ms': int ms} => ms,
        _ => null,
      },
      playbackRate: switch (event['position']) {
        {'speed': num speed} => speed.toDouble(),
        _ => 1,
      },
      playback: switch (event['status']) {
        'playing' => MediaPlaybackState.playing,
        'idle' => MediaPlaybackState.stopped,
        'paused' => MediaPlaybackState.paused,
        _ => MediaPlaybackState.unknown,
      },
    );
  }

  void _remember({bool finalSample = false}) {
    final store = _resumeStore;
    if (store == null || _restoring) return;
    final playing = _details.playback == MediaPlaybackState.playing;
    final stopped = _details.playback == MediaPlaybackState.stopped;
    if (!playing &&
        _details.playback != MediaPlaybackState.paused &&
        !stopped) {
      return;
    }
    final previous = _lastCheckpoint;
    final uri = _details.trackId ?? (stopped ? previous?.uri : null);
    final ms = spotifyPosition(_playbackSnapshot, _details.durationMs);
    if (!SpotifyResumeStore.canRemember(uri)) return;
    if (playing && !finalSample) {
      _checkpointTimer ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) => _remember(),
      );
    } else {
      _checkpointTimer?.cancel();
      _checkpointTimer = null;
    }
    // A bad reading may retain the last verified position for this item. An
    // unknown position on a different item must retire the stale checkpoint.
    final position = ms ?? (previous?.uri == uri ? previous?.positionMs : null);
    final saved = position == null
        ? null
        : (uri: uri!, positionMs: position, playing: playing);
    if (previous == saved) return;
    if (!finalSample &&
        playing &&
        previous != null &&
        saved != null &&
        previous.playing &&
        previous.uri == saved.uri &&
        (previous.positionMs - saved.positionMs).abs() < 5000) {
      return;
    }
    _lastCheckpoint = saved;
    _writing = _writing
        .then((_) async {
          if (_lastCheckpoint == saved) await store.write(saved);
        })
        .catchError((Object error) {
          if (_lastCheckpoint == saved) _lastCheckpoint = null;
          diagnostics.warning(
            'spotify.connect',
            'Could not save Spotify playback position.',
            error: error,
          );
        });
  }

  void _clearTrack() {
    _checkpointTimer?.cancel();
    _checkpointTimer = null;
    _retryPosition?.cancel();
    _retryPosition = null;
    _positionAttempts = 0;
    _pendingTrackStart = null;
    _playbackSnapshot = null;
    _coverUrl = _coverPath = null;
    _retryCoverAfter = null;
    _details = const MediaDetails();
    _commands = const [];
  }

  void _updateGain() {
    final ws = _ws;
    if (ws == null || !_selected) return;
    final next = (audio.current.effectiveSourceGains[id] ?? 0) * _fade;
    if (next == _gain) return;
    _gain = next;
    _gainTail = _gainTail
        .then((_) async {
          if (_ws == ws && _gain == next) await _setGain(next);
        })
        .catchError((Object error) {
          diagnostics.warning(
            'spotify.connect',
            'Spotify focus gain failed.',
            error: error,
          );
          if (_ws == ws) unawaited(stop());
        });
  }

  Future<void> stop() {
    _manualControl = true;
    _remember(finalSample: true);
    _restoring = false;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _fade = 1;
    if (_http == null) return _retiring;
    final http = _http!, ws = _ws, events = _events;
    _http = null;
    _ws = null;
    _events = null;
    _gain = null;
    if (_ready?.isCompleted == false) {
      _ready!.completeError(StateError('Spotify receiver stopped'));
    }
    if (_reply?.isCompleted == false) {
      _reply!.completeError(StateError('Spotify receiver stopped'));
    }
    _ready = null;
    _loggedIn = false;
    _deviceActive = false;
    _epoch++;
    _clearTrack();
    if (media.current.activeSourceId == id) media.reflectSelection(null);
    _publish();
    _retiring = () async {
      try {
        await _gainTail;
        if (ws != null) {
          try {
            await _setGain(0);
          } on Object {
            /* The host may already have exited. */
          }
          await ws.close().timeout(
            const Duration(seconds: 2),
            onTimeout: () => null,
          );
        }
      } finally {
        http.close(force: true);
        await events?.cancel();
        await audio.setSourceActive(id, false);
        await _writing;
      }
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
