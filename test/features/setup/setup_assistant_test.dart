import 'dart:async';

import 'package:argo/core/audio/audio_service.dart';
import 'package:argo/core/audio/in_memory_audio_backend.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/core/settings/app_setting_keys.dart';
import 'package:argo/core/settings/settings_service.dart';
import 'package:argo/features/setup/setup_assistant.dart';
import 'package:argo/features/setup/touch_check.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/camera/camera_test.dart' show MemoryCameraSettings;

void main() {
  testWidgets('touch test reaches all four viewport corners', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: TouchCheck()));
    for (var i = 0; i < 4; i++) {
      final target = find.byKey(ValueKey('touch-corner-$i'));
      final centre = tester.getCenter(target);
      expect(centre.dx, i.isEven ? lessThan(100) : greaterThan(700));
      expect(centre.dy, i < 2 ? lessThan(100) : greaterThan(500));
      await tester.tap(target);
      await tester.pump();
    }
    expect(find.text('4 of 4 confirmed'), findsOneWidget);
  });

  testWidgets(
    'setup persists progress, resumes and permits absent optional hardware',
    (tester) async {
      final settings = await SettingsService.load(
        schema: AppSettingKeys.createSchema(),
        store: MemoryCameraSettings(),
      );
      final audio = await DefaultAudioService.start(
        backend: InMemoryAudioBackend(),
        settings: settings,
        diagnostics: DiagnosticsService(),
      );
      Widget app() => MaterialApp(
        home: SetupAssistant(settings: settings, audio: audio),
      );
      await tester.pumpWidget(app());
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(settings.get(AppSettingKeys.setupStep), 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app());
      expect(find.text('Display & touch'), findsOneWidget);
      await tester.ensureVisible(find.text('Set up later'));
      await tester.tap(find.text('Set up later'));
      await tester.pumpAndSettle();
      expect(settings.get(AppSettingKeys.setupStep), 2);
      await tester.pumpWidget(const SizedBox());
      unawaited(audio.close());
      unawaited(settings.close());
      await tester.pump();
    },
  );
}
