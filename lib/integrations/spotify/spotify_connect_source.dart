import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'spotify_catalog.dart';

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
  );
  static const id = 'spotify.connect';
  final CachedMediaSessionService media;
  final AudioService audio;
  final DiagnosticsService diagnostics;
  final Future<void> Function() takeEntertainment;
  final String _socketPath;
  final SpotifyCatalog _catalog;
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
  }) async {
    if ((await FileStat.stat(socketPath)).type ==
        FileSystemEntityType.notFound) {
      return null;
    }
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
    );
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

  void _send(String command, {String? uri}) {
    _ws!.add(jsonEncode({'type': 'command', 'command': command, 'uri': ?uri}));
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
    if (media.current.activeSourceId != id) await media.selectSource(id);
    final ws = _ws;
    await _serialize(() async {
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
      await _request('play', uri: playableUri);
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
    });
  }

  Future<void> _request(String action, {String? uri}) async {
    final reply = _reply = Completer<void>();
    _pending = action;
    try {
      _send(action, uri: uri);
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
      case 'track_changed' || 'playback_changed' || 'options_changed':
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
      playback: switch (event['status']) {
        'playing' => MediaPlaybackState.playing,
        'idle' => MediaPlaybackState.stopped,
        'paused' => MediaPlaybackState.paused,
        _ => MediaPlaybackState.unknown,
      },
    );
  }

  void _clearTrack() {
    _playbackSnapshot = null;
    _coverUrl = _coverPath = null;
    _retryCoverAfter = null;
    _details = const MediaDetails();
    _commands = const [];
  }

  void _updateGain() {
    final ws = _ws;
    if (ws == null || !_selected) return;
    final next = audio.current.effectiveSourceGains[id] ?? 0;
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
