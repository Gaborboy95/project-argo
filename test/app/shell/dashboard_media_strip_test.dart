import 'package:argo/app/shell/dashboard_media_strip.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'track swipes follow the active phone capabilities and expire with its session',
    (tester) async {
      final media = CachedMediaSessionService();
      final provider = media.register('phone');
      final commands = <String>[];
      media.execute = (_, command) async => commands.add(command);
      void publish(String session, List<String> commands, int revision) {
        provider.publish(revision, [
          MediaSourceState(
            id: 'phone',
            deviceId: 'device',
            sessionId: session,
            kind: MediaSourceKind.carPlay,
            details: const MediaDetails(
              title: 'Track',
              application: 'Music',
              durationMs: 120000,
              positionMs: 30000,
            ),
            commands: commands,
            revision: revision,
            updatedAtMs: revision,
          ),
        ]);
        media.reflectSelection('phone');
      }

      publish('first', ['next', 'previous'], 1);
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                height: 96,
                child: DashboardMediaStrip(
                  media: media,
                  scale: 1,
                  onOpen: () => opens++,
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Music'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .25,
      );
      expect(
        find.bySemanticsLabel('Playback position 0:30 of 2:00'),
        findsOneWidget,
      );
      final title = find.text('Track');
      await tester.tap(title);
      await tester.pump();
      expect(opens, 1);
      await tester.drag(title, const Offset(-80, 2));
      await tester.pumpAndSettle();
      await tester.drag(title, const Offset(80, 0));
      await tester.pumpAndSettle();
      await tester.drag(title, const Offset(-27, 0));
      await tester.pumpAndSettle();
      final cancel = await tester.startGesture(tester.getCenter(title));
      await cancel.moveBy(const Offset(-74, 0));
      await tester.pump();
      await cancel.cancel();
      await tester.pumpAndSettle();
      expect(commands, ['next', 'previous']);
      publish('first', ['next'], 2);
      await tester.pump();
      await tester.drag(title, const Offset(90, 1));
      await tester.pumpAndSettle();
      final stale = await tester.startGesture(tester.getCenter(title));
      await stale.moveBy(const Offset(-74, 0));
      await tester.pump();
      publish('replacement', ['next'], 3);
      await tester.pump();
      await stale.up();
      await tester.pumpAndSettle();
      expect(commands, ['next', 'previous']);
      expect(opens, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      provider.close();
      await tester.runAsync(media.close);
    },
    semanticsEnabled: true,
  );

  testWidgets(
    'compact hardware play-pause remains a toggle until fresh phone state arrives',
    (tester) async {
      final media = CachedMediaSessionService();
      final provider = media.register('phone');
      provider.publish(1, [
        const MediaSourceState(
          id: 'phone',
          deviceId: 'phone',
          sessionId: 'session',
          kind: MediaSourceKind.androidAuto,
          details: MediaDetails(
            title: 'Track',
            playback: MediaPlaybackState.playing,
          ),
          commands: ['playPause'],
          revision: 1,
          updatedAtMs: 1,
        ),
      ]);
      final commands = <String>[];
      media.execute = (_, command) async => commands.add(command);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                height: 96,
                child: DashboardMediaStrip(media: media, scale: 1),
              ),
            ),
          ),
        ),
      );
      expect(find.byTooltip('pause'), findsNothing);
      expect(find.byTooltip('play'), findsNothing);
      await tester.tap(find.byTooltip('Play/pause'));
      await tester.pumpAndSettle();
      expect(commands, ['playPause']);
      expect(
        media.current.activeSource!.details.playback,
        MediaPlaybackState.playing,
      );
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      provider.publish(2, [
        const MediaSourceState(
          id: 'phone',
          deviceId: 'phone',
          sessionId: 'session',
          kind: MediaSourceKind.androidAuto,
          details: MediaDetails(
            title: 'Track',
            playback: MediaPlaybackState.unknown,
          ),
          commands: ['playPause'],
          revision: 2,
          updatedAtMs: 2,
        ),
      ]);
      await tester.pump();
      expect(find.byTooltip('Play/pause'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      expect(commands, ['playPause']);
      await tester.pumpWidget(const SizedBox());
      provider.close();
      await tester.runAsync(media.close);
    },
  );

  testWidgets(
    'compact player keeps readable metadata and full transport targets across dashboard sizes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final media = CachedMediaSessionService();
      final provider = media.register('phone');
      provider.publish(1, [
        const MediaSourceState(
          id: 'phone',
          deviceId: 'phone',
          sessionId: 'session',
          kind: MediaSourceKind.androidAuto,
          details: MediaDetails(
            title: 'Midnight City',
            artist: 'M83',
            playback: MediaPlaybackState.playing,
          ),
          commands: ['previous', 'pause', 'next'],
          revision: 1,
          updatedAtMs: 1,
        ),
      ]);
      final commands = <String>[];
      media.execute = (_, command) async => commands.add(command);
      var opens = 0;
      for (final size in [
        const Size(1140, 96),
        const Size(570, 96),
        const Size(304, 96),
        const Size(280, 86),
        const Size(304, 58.8),
      ]) {
        tester.view.physicalSize = Size(size.width + 40, 600);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: DashboardMediaStrip(
                    media: media,
                    scale: 1.15,
                    onOpen: () => opens++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Midnight City'), findsOneWidget);
        expect(find.text('M83'), findsOneWidget);
        final panel = tester.getRect(find.byType(DashboardMediaStrip));
        for (final command in ['previous', 'pause', 'next', 'Expand media']) {
          final control = tester.getRect(find.byTooltip(command));
          expect(control.width, greaterThanOrEqualTo(48));
          expect(control.height, greaterThanOrEqualTo(48));
          expect(control.left, greaterThanOrEqualTo(panel.left));
          expect(control.right, lessThanOrEqualTo(panel.right));
          await tester.tap(find.byTooltip(command));
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
      }
      expect(commands, [
        'previous',
        'pause',
        'next',
        'previous',
        'pause',
        'next',
        'previous',
        'pause',
        'next',
        'previous',
        'pause',
        'next',
        'previous',
        'pause',
        'next',
      ]);
      expect(opens, 5);
      await tester.pumpWidget(const SizedBox());
      provider.close();
      await tester.runAsync(media.close);
    },
  );

  testWidgets(
    'expanded media keeps transport controls within a narrow portrait panel',
    (tester) async {
      final media = CachedMediaSessionService();
      final provider = media.register('phone');
      provider.publish(1, [
        const MediaSourceState(
          id: 'phone',
          deviceId: 'device',
          sessionId: 'session',
          kind: MediaSourceKind.androidAuto,
          details: MediaDetails(title: 'Track', artist: 'Artist'),
          commands: ['previous', 'play', 'next'],
          revision: 1,
          updatedAtMs: 1,
        ),
      ]);
      final commands = <String>[];
      media.execute = (_, command) async => commands.add(command);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                height: 240,
                child: SingleChildScrollView(
                  child: DashboardMediaStrip(
                    media: media,
                    scale: 1.3,
                    expanded: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final panel = tester.getRect(find.byType(DashboardMediaStrip));
      for (final command in ['previous', 'play', 'next']) {
        final control = tester.getRect(find.byTooltip(command));
        expect(control.left, greaterThanOrEqualTo(panel.left));
        expect(control.right, lessThanOrEqualTo(panel.right));
        expect(find.byTooltip(command).hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip(command));
        await tester.pump();
      }
      expect(commands, ['previous', 'play', 'next']);
      await tester.pumpWidget(const SizedBox());
      provider.close();
      await tester.runAsync(media.close);
    },
  );

  testWidgets(
    'strip targets selected provider, omits unsupported commands and fits accessible text',
    (tester) async {
      final media = CachedMediaSessionService();
      final commands = <String>[];
      var opens = 0;
      media.execute = (source, command) async =>
          commands.add('${source.id}:$command');
      final provider = media.register('bluetooth');
      provider.publish(1, [
        const MediaSourceState(
          id: 'bt:phone',
          kind: MediaSourceKind.bluetooth,
          deviceId: 'opaque-device',
          sessionId: 'connection',
          details: MediaDetails(
            title: 'Track',
            artist: 'Artist',
            playback: MediaPlaybackState.playing,
          ),
          commands: ['pause'],
          revision: 1,
          updatedAtMs: 1,
        ),
      ]);
      media.reflectSelection('bt:phone');
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 480,
                  height: 48,
                  child: DashboardMediaStrip(
                    media: media,
                    scale: 1.3,
                    onOpen: () => opens++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('Track', findRichText: true), findsOneWidget);
      expect(find.textContaining('Artist', findRichText: true), findsOneWidget);
      expect(find.byTooltip('previous'), findsNothing);
      expect(find.byTooltip('play'), findsNothing);
      expect(find.byTooltip('next'), findsNothing);
      await tester.tap(find.byTooltip('pause'));
      await tester.pumpAndSettle();
      expect(commands, ['bt:phone:pause']);
      await tester.fling(find.byTooltip('pause'), const Offset(0, -80), 700);
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(commands, ['bt:phone:pause']);
      provider.close();
      await tester.pumpAndSettle();
      expect(find.byTooltip('pause'), findsNothing);
      expect(
        find.textContaining('No media selected', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(media.close);
    },
  );
}
