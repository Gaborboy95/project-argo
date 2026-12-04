import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:veloce_lua_core/veloce_lua_core.dart';

import '../../core/audio/audio_service.dart';
import '../../core/connectivity/connectivity_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';
import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_types.dart';
import '../../core/settings/app_setting_keys.dart';
import '../../core/settings/settings_service.dart';

/// Cached read-only host facts. Events are public invalidations, never metadata.
final class ArgoHostStateBridge {
  ArgoHostStateBridge({this.diagnostics = false}) {
    _snapshot = _envelope(_empty());
    _semantic = jsonEncode(_empty());
  }
  final bool diagnostics;
  Timer? _logTimer;
  String? _pendingLog;
  static const readCapability = Capability('argo.host.read.v1');
  static const recentCallsCapability = Capability('argo.calls.recent.read.v1');
  static const topic = 'argo.host.state.changed.v1';
  static CapabilityCatalog get catalog => CapabilityCatalog([
    ...BuiltInCapabilities.all,
    readCapability,
    recentCallsCapability,
  ]);
  static CapabilityManager capabilityManager() => CapabilityManager(
    catalog: catalog,
    enabledCapabilities: [
      ...BuiltInCapabilities.safeDefaults,
      readCapability,
      recentCallsCapability,
    ],
  );
  static PluginLoader loader() => PluginLoader(
    manifestParser: PluginManifestParser(capabilityCatalog: catalog),
  );
  final String _epoch =
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
  int _revision = 0;
  late Map<String, Object?> _snapshot;
  String _semantic = '';
  PluginEventBus? _events;
  ProjectionService? _projection;
  MediaSessionService? _media;
  AudioService? _audio;
  ConnectivityService? _connectivity;
  SettingsService? _settings;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _notification;
  bool _closed = false;

  void register(PluginManager manager) {
    if (_events != null) throw StateError('Host API already registered');
    _events = manager.eventBus;
    if (diagnostics) {
      _subscriptions.add(
        manager.logManager.events.listen((event) {
          if (_closed ||
              event.level != PluginLogLevel.debug ||
              !manager.currentPlugins.any(
                (p) =>
                    p.manifest.id == event.pluginId &&
                    p.manifest.permissions.contains(readCapability),
              )) {
            return;
          }
          final message = event.message.length > 1024
              ? event.message.substring(0, 1024)
              : event.message;
          _pendingLog =
              '[Argo host observer ${event.pluginId}] ${jsonEncode(message)}';
          _logTimer ??= Timer(const Duration(seconds: 3), () {
            _logTimer = null;
            if (!_closed && _pendingLog != null) stdout.writeln(_pendingLog);
            _pendingLog = null;
          });
        }),
      );
    }
    // Extend the manager's own registry: retain its generation-aware checker.
    manager.apiRegistry.registerNamespace(
      PluginApiNamespace(
        name: 'argo_host',
        methods: {
          'recent_calls': PluginApiMethod(
            capability: recentCallsCapability,
            handler: (call) {
              call.requireArgumentCount(0);
              final snapshot = _connectivity?.connectivity;
              final calls = snapshot?.calls;
              if (snapshot?.daemonConnected != true ||
                  calls?['phase'] != 'connected') {
                return {'status': 'offline'};
              }
              final book = calls?['phonebook'];
              if (book is! Map || book['kind'] != 'recent') {
                return {'status': 'unloaded'};
              }
              if (book['busy'] == true) return {'status': 'loading'};
              if (book['failed'] == true) return {'status': 'unavailable'};
              final rows = book['entries'];
              return {
                'status': 'ready',
                'entries': [
                  if (rows is List)
                    for (final entry in rows.whereType<Map>().take(40))
                      if (entry['name'] case final String name)
                        name == 'Unnamed contact' &&
                                entry['numbers'] is List &&
                                (entry['numbers'] as List).firstOrNull is String
                            ? (entry['numbers'] as List).first as String
                            : name,
                ],
              };
            },
          ),
          'snapshot': PluginApiMethod(
            capability: readCapability,
            handler: (call) {
              call.requireArgumentCount(0);
              return _snapshot; // registry normalizes/copies structured values before returning
            },
          ),
        },
      ),
    );
  }

  void attach(
    ProjectionService projection,
    MediaSessionService media, {
    AudioService? audio,
    ConnectivityService? connectivity,
    SettingsService? settings,
  }) {
    if (_closed || _projection != null) {
      throw StateError('Host provider already attached/closed');
    }
    _projection = projection;
    _media = media;
    _audio = audio;
    _connectivity = connectivity;
    _settings = settings;
    if (settings != null) {
      _subscriptions.add(
        settings.changes
            .where(
              (change) =>
                  change.keyId == AppSettingKeys.showCameraInReverse.id ||
                  change.keyId == AppSettingKeys.androidAutoMapAppearance.id,
            )
            .listen((_) => _refresh()),
      );
    }
    if (connectivity != null) {
      _subscriptions.add(
        connectivity.connectivityChanges.listen((_) => _refresh()),
      );
    }
    if (audio != null) {
      _subscriptions.add(audio.changes.listen((_) => _refresh()));
    }
    _subscriptions.add(projection.changes.listen((_) => _refresh()));
    _subscriptions.add(media.changes.listen((_) => _refresh()));
    _refresh(); // subscribe before current read; covers already-running sessions
  }

  static Map<String, Object?> _empty() => {
    'available': false,
    'settings': <String, Object?>{},
    'audio': {'available': false, 'masterVolume': null, 'muted': null},
    'projection': {'activeSessionId': null, 'sessions': <Object?>[]},
    'media': {'activeSourceId': null, 'sources': <Object?>[]},
    'phones': <Object?>[],
    'navigation': null,
    'calls': _calls(null),
  };
  Map<String, Object?> _envelope(Map<String, Object?> value) => {
    'schemaVersion': 1,
    'epoch': _epoch,
    'revision': _revision,
    'updatedAtMs': DateTime.now().toUtc().millisecondsSinceEpoch,
    ...value,
  };
  static Map<String, Object?> _calls(ConnectivitySnapshot? snapshot) {
    final calls = snapshot?.daemonConnected == true ? snapshot?.calls : null;
    final connected = calls?['phase'] == 'connected';
    final deviceId = calls?['device'];
    final device = connected && deviceId is String
        ? snapshot?.devices
              .where((d) => d.id == connectivityDeviceReference(deviceId))
              .firstOrNull
        : null;
    final entries = calls?['calls'];
    return {
      'connected': connected,
      'deviceName': device?.name,
      'states': [
        if (connected && entries is List)
          for (final entry in entries.whereType<Map>())
            if (entry['state'] case final String state) state,
      ],
    };
  }

  void _refresh() {
    if (_closed) return;
    final p = _projection!.current, m = _media!.current;
    final live = p.backendAvailable
        ? p.sessions
              .where(
                (s) =>
                    s.state != ProjectionSessionState.failed &&
                    s.state != ProjectionSessionState.disconnected,
              )
              .toList()
        : <ProjectionSession>[];
    // Never expose cached metadata for a removed/replaced projection session,
    // even if its separate media notification has not reached this listener yet.
    final sources = m.sources
        .where(
          (source) =>
              source.kind == MediaSourceKind.bluetooth ||
              source.kind == MediaSourceKind.local ||
              source.kind == MediaSourceKind.airPlay ||
              source.kind == MediaSourceKind.spotifyConnect ||
              live.any(
                (session) =>
                    session.id == source.sessionId &&
                    session.device.id == source.deviceId,
              ),
        )
        .toList();
    final selected = sources.any((source) => source.id == m.activeSourceId)
        ? m.activeSourceId
        : null;
    final guidance = activeNavigation(p)?.$2;
    final settings = _settings;
    final audio = _audio?.current;
    final audioAvailable = audio?.backendAvailable == true;
    final value = <String, Object?>{
      'settings': <String, Object?>{
        if (settings != null) ...{
          'showCameraInReverse': settings.get(
            AppSettingKeys.showCameraInReverse,
          ),
          'androidAutoMapAppearance': settings.get(
            AppSettingKeys.androidAutoMapAppearance,
          ),
        },
      },
      'audio': {
        'available': audioAvailable,
        'masterVolume': audioAvailable && audio!.capabilities.masterVolume
            ? audio.masterVolume
            : null,
        'muted': audioAvailable && audio!.capabilities.mute
            ? audio.muted
            : null,
      },
      'available': p.backendAvailable || sources.isNotEmpty,
      'projection': {
        'activeSessionId': live.any((s) => s.id == p.activeSessionId)
            ? p.activeSessionId
            : null,
        'sessions': [
          for (final s in live)
            {
              'sessionId': s.id,
              'deviceId': s.device.id,
              'protocol': s.device.protocol.name,
              'transport': s.device.transport.name,
              'state': s.state.name,
              'deviceName':
                  s.metadata?.phone.displayName ?? s.device.displayName,
              'manufacturer': s.metadata?.phone.manufacturer,
              'model': s.metadata?.phone.model,
            },
        ],
      },
      'media': {
        'activeSourceId': selected,
        'sources': [
          for (final source in sources)
            {
              'sourceId': source.id,
              'sourceKind': source.kind.name,
              'commands': source.commands,
              'displayName': source.displayName,
              'sessionId': source.sessionId,
              'deviceId': source.deviceId,
              'revision': source.revision,
              'updatedAtMs': source.updatedAtMs,
              ...mediaFields(source.details),
            },
        ],
      },
      'navigation': guidance == null
          ? null
          : {
              'instruction': guidance.instruction,
              'road': guidance.road,
              'distanceMeters': guidance.distanceMeters,
              'maneuverType': guidance.maneuverType,
              'roundaboutExit': guidance.roundaboutExit,
              'remainingDistanceMeters': guidance.remainingDistanceMeters,
              'remainingTimeSeconds': guidance.remainingTimeSeconds,
              'destination': guidance.destination,
              'eta': guidance.eta,
              'rerouting': guidance.rerouting,
              'lanes': [
                for (final lane in guidance.lanes)
                  [
                    for (final arrow in lane.arrows)
                      {'angle': arrow.angle, 'recommended': arrow.recommended},
                  ],
              ],
            },
      'calls': _calls(_connectivity?.connectivity),
      'phones': [
        for (final s in live)
          {
            'sessionId': s.id,
            'deviceId': s.device.id,
            'batteryPercent': s.metadata?.phone.batteryPercent,
            'criticalBattery': s.metadata?.phone.criticalBattery,
            'charging': s.metadata?.phone.charging,
            'externalPower': s.metadata?.phone.externalPower,
            'revision': s.metadata?.revision,
            'updatedAtMs': (s.metadata?.updatedAtMs ?? 0) == 0
                ? null
                : s.metadata?.updatedAtMs,
          },
      ],
    };
    final semantic = jsonEncode(value);
    if (semantic == _semantic) return;
    _semantic = semantic;
    _revision++;
    _snapshot = _envelope(value);
    // Cached reads update immediately; one timer coalesces invalidations at 4 Hz.
    _notification ??= Timer(const Duration(milliseconds: 250), () {
      _notification = null;
      if (!_closed) _events?.publish(topic, const <String, Object?>{});
    });
  }

  static Map<String, Object?> mediaFields(MediaDetails d) => {
    'title': d.title,
    'artist': d.artist,
    'album': d.album,
    'hasArtwork': d.artworkPath != null,
    'application': d.application,
    'playbackState': d.playback.name,
    'positionMs': d.positionMs,
    'durationMs': d.durationMs,
    'playlist': d.playlist,
    'shuffle': d.shuffle,
    'repeat': d.repeat,
    'repeatOne': d.repeatOne,
    'rating': d.rating,
    'albumArtist': d.albumArtist,
    'genre': d.genre,
    'applicationId': d.applicationId,
    'trackId': d.trackId,
  };
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _notification?.cancel();
    _logTimer?.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _revision++;
    _snapshot = _envelope(_empty());
  }
}
