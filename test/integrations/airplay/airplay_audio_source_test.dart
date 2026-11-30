import 'dart:io';

import 'package:argo/core/audio/audio_service.dart';
import 'package:argo/core/audio/audio_types.dart';
import 'package:argo/core/audio/in_memory_audio_backend.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/core/settings/settings_store.dart';
import 'package:argo/integrations/airplay/airplay_audio_source.dart';
import 'package:flutter_test/flutter_test.dart';

class _SettingsStore implements SettingsStore {
  @override
  Future<SettingsDocument> read() async => SettingsDocument();
  @override
  Future<void> write(SettingsDocument value) async {}
}

void main() {
  late Directory dir;
  late File receiver, log;
  late CachedMediaSessionService media;
  late DefaultAudioService audio;
  late SettingsService settings;
  AirPlayAudioSource? source;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('argo-airplay-');
    log = File('${dir.path}/events');
    receiver = File('${dir.path}/receiver');
    await receiver.writeAsString(r'''#!/bin/sh
if [ "$1" = "--probe" ]; then exit "${PROBE_EXIT:-0}"; fi
echo start >> "$EVENTS"
if [ -f "$EVENTS.fail" ]; then exit 1; fi
echo ready
echo playing
while IFS= read -r gain; do echo "$gain" >> "$EVENTS"; done
echo stopped >> "$EVENTS"
''');
    await Process.run('chmod', ['700', receiver.path]);
    media = CachedMediaSessionService();
    settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: _SettingsStore(),
    );
    audio = await DefaultAudioService.start(
      backend: InMemoryAudioBackend(),
      settings: settings,
      diagnostics: DiagnosticsService(),
    );
  });

  Future<AirPlayAudioSource?> discover({int probeExit = 0}) =>
      AirPlayAudioSource.discover(
        media: media,
        audio: audio,
        diagnostics: DiagnosticsService(),
        environment: {
          'ARGO_AIRPLAY_AUDIO_HELPER': receiver.path,
          'EVENTS': log.path,
          'PROBE_EXIT': '$probeExit',
        },
        takeEntertainment: () async {},
      );

  tearDown(() async {
    await source?.close();
    source = null;
    await media.close();
    await audio.close();
    await settings.close();
    await dir.delete(recursive: true);
  });

  test(
    'an incompatible receiver is omitted and discovery opens no session',
    () async {
      source = await discover(probeExit: 1);
      expect(source, isNull);
      expect(media.current.sources, isEmpty);
      expect(log.existsSync(), isFalse);
    },
  );

  test('explicit selection starts the receiver and sends call and navigation gains', () async {
    source = await discover();
    expect(source, isNotNull);
    const id = AirPlayAudioSource.id;
    expect(media.current.activeSourceId, isNull);
    expect(log.existsSync(), isFalse);
    await media.selectSource(id);
    expect(media.current.activeSourceId, id);
    for (final role in [
      AudioSourceRole.navigation,
      AudioSourceRole.communication,
    ]) {
      await audio.registerSource(AudioSource(id: role.name, role: role));
      await audio.setSourceActive(role.name, true);
    }
    final nav = await audio.requestFocus(AudioSourceRole.navigation.name);
    final call = await audio.requestFocus(AudioSourceRole.communication.name);
    await nav.release();
    await call.release();
    await source!.stop();
    expect(media.current.activeSourceId, isNull);
    expect(
      media.current.sources.single.details.playback,
      MediaPlaybackState.stopped,
    );
    final events = await log.readAsLines();
    expect(events.first, 'start');
    expect(events.last, 'stopped');
    expect(
      events.where((e) => double.tryParse(e) != null).map(double.parse),
      containsAllInOrder([1.0, 0.35, closeTo(0.0525, 0.000001), 0.15, 1.0]),
    );
  });

  test(
    'a failed start can be retried, external selection releases the receiver',
    () async {
      final failure = await File('${log.path}.fail').create();
      source = await discover();
      await expectLater(
        media.selectSource(AirPlayAudioSource.id),
        throwsStateError,
      );
      expect(media.current.activeSourceId, isNull);
      await failure.delete();
      await media.selectSource(AirPlayAudioSource.id);
      media.reflectSelection(null);
      await source!.stop();
      expect(
        (await log.readAsLines()).where((e) => e == 'start'),
        hasLength(2),
      );
      expect((await log.readAsLines()).last, 'stopped');
    },
  );
}
