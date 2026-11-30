import 'package:argo/app/shell/dashboard_floating_media.dart';
import 'package:argo/core/media/media_session_service.dart';
import 'package:argo/core/media/media_state.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'dashboard guidance shares the media safe area at both widths and clears with the route',
    (tester) async {
      final guidance = ProjectionNavigation(
        instruction: 'Take the exit',
        distanceMeters: 400,
        lanes: [
          ProjectionLane([(angle: 0, recommended: false)]),
          ProjectionLane([(angle: 45, recommended: true)]),
        ],
      );
      Future<void> mount(double width, ProjectionNavigation? route) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: width,
                  child: DashboardFloatingMedia(
                    collapsedHeight: 84,
                    expandedHeight: 420,
                    open: false,
                    onOpen: () {},
                    onClose: () {},
                    media: null,
                    scale: 1,
                    guidance: route,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      for (final width in [700.0, 360.0]) {
        await mount(width, guidance);
        expect(find.text('400 m · Take the exit'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Recommended lanes from the left: 2'),
          findsOneWidget,
        );
        expect(
          tester
              .getSize(find.byKey(const ValueKey('floating-media-surface')))
              .height,
          84,
        );
        expect(tester.takeException(), isNull);
      }
      await mount(360, null);
      expect(find.textContaining('Take the exit'), findsNothing);
      expect(
        find.bySemanticsLabel('Recommended lanes from the left: 2'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'a tall player rests halfway and restores its settled height on drag cancel',
    (tester) async {
      var open = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Align(
                alignment: Alignment.bottomCenter,
                child: DashboardFloatingMedia(
                  collapsedHeight: 80,
                  expandedHeight: 560,
                  open: open,
                  onOpen: () => setState(() => open = true),
                  onClose: () => setState(() => open = false),
                  media: null,
                  scale: 1,
                ),
              ),
            ),
          ),
        ),
      );
      final surface = find.byKey(const ValueKey('floating-media-surface'));
      final drag = await tester.startGesture(tester.getCenter(surface));
      await drag.moveBy(const Offset(0, -210));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 320);
      expect(open, isTrue);
      final cancel = await tester.startGesture(tester.getCenter(surface));
      await cancel.moveBy(const Offset(0, 174));
      await tester.pump();
      await cancel.cancel();
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 320);
      await tester.fling(surface, const Offset(0, -85), 950);
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 560);
      await tester.tap(find.byTooltip('Close media'));
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 80);
      expect(open, isFalse);
    },
  );
  testWidgets(
    'the same floating surface follows the finger before release and preserves tolerant controls',
    (tester) async {
      final media = CachedMediaSessionService();
      final provider = media.register('test');
      provider.publish(1, [
        const MediaSourceState(
          id: 'phone',
          deviceId: 'device',
          sessionId: 'session',
          kind: MediaSourceKind.androidAuto,
          details: MediaDetails(
            title: 'Music',
            playback: MediaPlaybackState.playing,
          ),
          commands: ['pause'],
          revision: 1,
          updatedAtMs: 1,
        ),
      ]);
      var commands = 0;
      media.execute = (_, _) async {
        commands++;
      };
      var open = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 700,
                  child: DashboardFloatingMedia(
                    collapsedHeight: 80,
                    expandedHeight: 400,
                    open: open,
                    onOpen: () => setState(() => open = true),
                    onClose: () => setState(() => open = false),
                    media: media,
                    scale: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final surface = find.byKey(const ValueKey('floating-media-surface'));
      final element = tester.element(surface);
      expect(tester.getSize(surface).height, 80);
      final tap = await tester.startGesture(
        tester.getCenter(find.byTooltip('pause')),
      );
      await tap.moveBy(const Offset(3, 5));
      await tap.up();
      await tester.pumpAndSettle();
      expect(commands, 1);
      final drag = await tester.startGesture(
        tester.getCenter(find.byTooltip('pause')),
      );
      await drag.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(tester.getSize(surface).height, greaterThan(80));
      expect(tester.getSize(surface).height, lessThan(400));
      expect(tester.element(surface), same(element));
      expect(commands, 1);
      await drag.moveBy(const Offset(0, -280));
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 400);
      expect(open, isTrue);
      expect(commands, 1);
      await tester.fling(find.byTooltip('pause'), const Offset(0, 150), 900);
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).height, 80);
      expect(tester.element(surface), same(element));
      expect(open, isFalse);
      expect(commands, 1);
      await tester.pumpWidget(const SizedBox());
      provider.close();
      await tester.runAsync(media.close);
    },
  );
}
