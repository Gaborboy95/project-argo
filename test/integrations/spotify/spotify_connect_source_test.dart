import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argo/core/audio/audio_service.dart';
import 'package:argo/core/audio/audio_types.dart';
import 'package:argo/core/audio/in_memory_audio_backend.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/settings/settings_store.dart';
import 'package:argo/integrations/spotify/spotify_connect_source.dart';
import 'package:argo/integrations/spotify/spotify_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

class _Catalog extends SpotifyCatalog {
  final requests = <String, Completer<String?>>{};
  @override
  Future<String?> artwork(String url) =>
      requests.putIfAbsent(url, Completer<String?>.new).future;
}

class _Store implements SettingsStore {
  @override
  Future<SettingsDocument> read() async => SettingsDocument();
  @override
  Future<void> write(SettingsDocument value) async {}
}

Future<void> until(bool Function() check) async {
  for (var i = 0; i < 100; i++) {
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Expected state did not arrive');
}

void main() {
  test(
    'optional local receiver, capability changes, gain and teardown',
    () async {
      final dir = await Directory.systemTemp.createTemp('spotify-');
      final address = InternetAddress(
        '${dir.path}/sock',
        type: InternetAddressType.unix,
      );
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: _Store(),
      );
      final audio = await DefaultAudioService.start(
        backend: InMemoryAudioBackend(),
        settings: settings,
        diagnostics: DiagnosticsService(),
      );
      final media = CachedMediaSessionService();
      WebSocket? remote;
      HttpServer? http;
      SpotifyConnectSource? source;
      final gains = <double>[];
      var selections = 0;
      final catalog = _Catalog();
      Future<SpotifyConnectSource?> discover() => SpotifyConnectSource.discover(
        media: media,
        audio: audio,
        diagnostics: DiagnosticsService(),
        socketPath: address.address,
        resumeFile: File('${dir.path}/resume.json'),
        catalog: catalog,
        takeEntertainment: () async {
          selections++;
        },
        setGain: (v) async {
          gains.add(v);
        },
      );
      addTearDown(() async {
        await source?.close();
        await remote?.close();
        await http?.close(force: true);
        await media.close();
        await audio.close();
        await settings.close();
        await dir.delete(recursive: true);
      });
      expect(await discover(), isNull);
      http = await HttpServer.bind(address, 0);
      final commands = <String>[];
      final playRequests = <String?>[];
      var deliverActivation = true;
      final gone = Completer<void>();
      final state = {
        'type': 'playback_state',
        'is_active': true,
        'status': 'playing',
        'item': {
          'uri': 'spotify:track:abc',
          'decorations': {
            'identity': {'name': 'Song'},
            'visual_identity': {
              'cover': [
                {'size': 'large', 'url': 'cover-large'},
                {'size': 'default', 'url': 'first'},
              ],
            },
            'creators': [
              {
                'entity': {
                  'decorations': {
                    'identity': {'name': 'Artist'},
                  },
                },
              },
            ],
            'playback': {'duration_ms': 8000},
          },
        },
        'position': {'position_ms': 1000},
        'available_actions': {'pause': {}, 'skip_next': {}},
      };
      http.listen((request) async {
        remote = await WebSocketTransformer.upgrade(request);
        remote!.add(
          jsonEncode({
            'type': 'auth_state',
            'logged_in': false,
            'is_active': false,
          }),
        );
        remote!.listen(
          (raw) {
            final request = jsonDecode(raw as String) as Map;
            final cmd = request['command'] as String;
            if (cmd == 'play') playRequests.add(request['uri'] as String?);
            commands.add(cmd);
            if (cmd == 'get_state') {
              remote!.add(jsonEncode(state));
            } else {
              remote!.add(
                jsonEncode({'type': 'command_result', 'command': cmd}),
              );
              if (cmd == 'activate' && deliverActivation) {
                remote!.add(
                  jsonEncode({'type': 'device_changed', 'is_active': true}),
                );
              }
            }
          },
          onDone: () {
            if (!gone.isCompleted) gone.complete();
          },
        );
      });
      source = await discover();
      const id = SpotifyConnectSource.id;
      expect(source, isNotNull);
      expect(remote, isNull);
      await media.selectSource(id);
      expect(selections, 1);
      expect(media.current.activeSource!.commands, isEmpty);
      await until(() => gains.contains(1.0));
      remote!.add(
        jsonEncode({
          'type': 'auth_state',
          'logged_in': true,
          'is_active': true,
        }),
      );
      remote!.add(
        jsonEncode({
          ...state,
          'position': {'position_ms': -3385693, 'speed': 1},
        }),
      );
      await until(() => media.current.activeSource?.details.title == 'Song');
      expect(media.current.activeSource!.details.positionMs, isNull);
      remote!.add(
        jsonEncode({
          'type': 'position_sync',
          'position': {'position_ms': 1000, 'speed': 1},
        }),
      );
      await until(() => media.current.activeSource?.details.positionMs == 1000);
      expect(
        media.current.activeSource!.details.positionTimestampMs,
        isNotNull,
      );
      expect(media.current.activeSource!.details.artist, 'Artist');
      expect(media.current.activeSource!.commands, ['pause', 'next']);
      expect(catalog.requests.keys, ['first']);
      final item = state['item'] as Map;
      final decorations = item['decorations'] as Map;
      decorations.remove('visual_identity');
      decorations['parent'] = {
        'entity': {
          'decorations': {
            'visual_identity': {
              'cover': [
                {'size': 'default', 'url': 'second'},
              ],
            },
          },
        },
      };
      remote!.add(jsonEncode(state));
      await until(() => catalog.requests.containsKey('second'));
      catalog.requests['second']!.complete('/current.img');
      await until(
        () => media.current.activeSource?.details.artworkPath == '/current.img',
      );
      catalog.requests['first']!.complete('/old.img');
      await Future<void>.delayed(Duration.zero);
      expect(media.current.activeSource!.details.artworkPath, '/current.img');
      decorations.remove('parent');
      remote!.add(jsonEncode(state));
      await until(
        () => media.current.activeSource?.details.artworkPath == null,
      );
      await media.command(id, 'next');
      expect(commands.last, 'skip_next');
      await expectLater(media.command(id, 'previous'), throwsUnsupportedError);
      await audio.registerSource(
        AudioSource(id: 'call', role: AudioSourceRole.communication),
      );
      await audio.setSourceActive('call', true);
      final call = await audio.requestFocus('call');
      await until(() => gains.contains(0.15));
      await call.release();
      remote!.add(jsonEncode({'type': 'device_changed', 'is_active': false}));
      await until(() => media.current.activeSource?.details.title == null);
      expect(media.current.activeSource!.commands, isEmpty);
      const playlist = 'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M';
      await source!.play(
        uri: 'https://open.spotify.com/intl-hu/playlist/37i9dQZF1DXcBWIGoYBM5M?si=example',
      );
      expect(commands.where((cmd) => cmd == 'activate'), hasLength(1));
      expect(playRequests, [playlist]);
      await source.play();
      expect(commands.where((cmd) => cmd == 'activate'), hasLength(1));
      expect(playRequests, [playlist, null]);
      await expectLater(
        source.play(uri: 'spotify:artist:invalid'),
        throwsA(isA<SpotifyPlaybackException>()),
      );
      deliverActivation = false;
      remote!.add(jsonEncode({'type': 'device_changed', 'is_active': false}));
      await until(() => media.current.activeSource?.details.title == null);
      final cancelled = expectLater(
        source.play(uri: playlist),
        throwsA(isA<SpotifyPlaybackException>()),
      );
      await until(() => commands.where((cmd) => cmd == 'activate').length == 2);
      media.reflectSelection(null);
      await cancelled;
      expect(playRequests, [playlist, null]);
      await source.stop();
      await gone.future.timeout(const Duration(seconds: 3));
      expect(media.current.activeSourceId, isNull);
      expect(gains.last, 0);
      // A button press from a different selected source may see a temporary
      // logged-out snapshot before Soloist restores its remembered account.
      final previous = remote;
      deliverActivation = true;
      final coldPlay = source.play(uri: playlist);
      await until(
        () => remote != previous && media.current.activeSourceId == id,
      );
      remote!.add(
        jsonEncode({
          'type': 'auth_state',
          'logged_in': true,
          'is_active': false,
        }),
      );
      await coldPlay;
      expect(selections, 2);
      expect(playRequests.last, playlist);
    },
  );
  test('startup restores the car track and seek while muted, ramps with focus, and leaves paused sessions quiet', () async {
    final dir = await Directory.systemTemp.createTemp('spotify-startup-');
    final file = File('${dir.path}/checkpoint.json');
    const savedUri = 'spotify:track:0123456789ABCDEFGHIJKL';
    const otherUri = 'spotify:track:abcdefghijklmnopqrstuv';
    await file.writeAsString(
      jsonEncode({'uri': savedUri, 'positionMs': 20000, 'playing': true}),
    );
    final settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: _Store(),
    );
    final audio = await DefaultAudioService.start(
      backend: InMemoryAudioBackend(),
      settings: settings,
      diagnostics: DiagnosticsService(),
    );
    final media = CachedMediaSessionService();
    final address = InternetAddress(
      '${dir.path}/sock',
      type: InternetAddressType.unix,
    );
    final server = await HttpServer.bind(address, 0);
    final gains = <double>[];
    final commands = <Map>[];
    final gainsAtControl = <double>[];
    int connections = 0;
    bool declineSeek = false, holdPlay = false;
    WebSocket? remote;
    String uri = otherUri, status = 'paused';
    int ms = 1000;
    void publish() => remote!.add(
      jsonEncode({
        'type': 'playback_state',
        'status': status,
        'is_active': true,
        'item': {
          'uri': uri,
          'decorations': {
            'playback': {'duration_ms': 100000},
          },
        },
        'position': {
          'position_ms': ms,
          'timestamp_ms': DateTime.now().millisecondsSinceEpoch,
          'speed': status == 'playing' ? 1 : 0,
        },
        'available_actions': {'pause': {}, 'seek': {}, 'play': {}},
      }),
    );
    server.listen((request) async {
      connections++;
      remote = await WebSocketTransformer.upgrade(request);
      remote!.add(
        jsonEncode({
          'type': 'auth_state',
          'logged_in': true,
          'is_active': true,
        }),
      );
      publish();
      remote!.listen((raw) {
        final cmd = jsonDecode(raw as String) as Map;
        commands.add(cmd);
        if (cmd['command'] == 'get_state') {
          publish();
          return;
        }
        gainsAtControl.add(gains.last);
        if (cmd['command'] == 'seek' && declineSeek) {
          remote!.add(
            jsonEncode({'type': 'error', 'message': 'seek declined'}),
          );
          return;
        }
        if (cmd['command'] == 'play' && holdPlay) return;
        if (cmd['command'] == 'play') {
          uri = cmd['uri'] as String? ?? uri;
          status = 'playing';
        }
        if (cmd['command'] == 'seek') ms = cmd['position_ms'] as int;
        remote!.add(
          jsonEncode({'type': 'command_result', 'command': cmd['command']}),
        );
        publish();
      });
    });
    Future<SpotifyConnectSource?> discover(bool resume) =>
        SpotifyConnectSource.discover(
          media: media,
          audio: audio,
          diagnostics: DiagnosticsService(),
          takeEntertainment: () async {},
          socketPath: address.address,
          setGain: (v) async {
            gains.add(v);
          },
          resumeFile: file,
          resumeOnStartup: resume,
        );
    SpotifyConnectSource? source;
    addTearDown(() async {
      await source?.close();
      await remote?.close();
      await server.close(force: true);
      await media.close();
      await audio.close();
      await settings.close();
      await dir.delete(recursive: true);
    });
    source = await discover(false);
    expect(connections, 0);
    await source!.close();
    source = await discover(true);
    await until(() => gains.any((v) => v > 0));
    expect(
      commands.where((c) => c['command'] == 'play').single['uri'],
      savedUri,
    );
    expect(
      commands.where((c) => c['command'] == 'seek').single['position_ms'],
      20000,
    );
    expect(gainsAtControl, [0, 0]);
    expect(gains.first, 0);
    expect(gains.last, lessThan(1.0));
    await audio.registerSource(
      AudioSource(id: 'call', role: AudioSourceRole.communication),
    );
    await audio.setSourceActive('call', true);
    final focus = await audio.requestFocus('call');
    final ducked = gains.length;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(gains.skip(ducked), isNotEmpty);
    expect(gains.skip(ducked).every((g) => g <= 0.15), isTrue);
    await focus.release();
    // A receiver seek, pause and artwork/state refresh must keep their actual
    // timeline anchor. Bad millisecond readings must not replace it with zero.
    ms = 41000;
    status = 'paused';
    publish();
    await until(() => media.current.activeSource?.details.positionMs == 41000);
    remote!.add(
      jsonEncode({
        'type': 'position_sync',
        'position': {'position_ms': 49000, 'speed': 0},
      }),
    );
    await until(() => media.current.activeSource?.details.positionMs == 49000);
    remote!.add(
      jsonEncode({
        'type': 'position_sync',
        'position': {'position_ms': -3300000, 'speed': 0},
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(media.current.activeSource!.details.positionMs, 49000);
    expect(media.current.activeSource!.details.playbackRate, 0);
    await source!.close();
    final saved = jsonDecode(await file.readAsString());
    expect(saved, {'uri': savedUri, 'positionMs': 49000, 'playing': false});
    expect((await file.stat()).mode & 0x3f, 0);
    source = await discover(true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(connections, 1);
    await source!.close();
    await file.writeAsString(
      jsonEncode({'uri': savedUri, 'positionMs': 20000, 'playing': true}),
    );
    declineSeek = true;
    uri = savedUri;
    status = 'paused';
    ms = 1000;
    commands.clear();
    gains.clear();
    source = await discover(true);
    await until(
      () =>
          commands.any((c) => c['command'] == 'seek') &&
          media.current.activeSourceId == null,
    );
    expect(commands.where((c) => c['command'] == 'play').single['uri'], isNull);
    expect(gains.every((v) => v == 0), isTrue);
    expect(jsonDecode(await file.readAsString())['positionMs'], 20000);
    await source!.close();
    holdPlay = true;
    declineSeek = false;
    status = 'paused';
    commands.clear();
    source = await discover(true);
    await until(() => commands.any((c) => c['command'] == 'play'));
    media.reflectSelection(null);
    await source!.stop();
    expect(commands.where((c) => c['command'] == 'seek'), isEmpty);
    expect(gains.every((v) => v == 0), isTrue);
  });
}
