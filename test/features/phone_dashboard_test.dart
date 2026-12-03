import '../fixtures/phone_fixture.dart';

import 'package:argo/features/calls/calls_page.dart';
import 'package:argo/features/vehicle/vehicle_about.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'wheel recents use the active phone and choosing a number requires an explicit call',
    (tester) async {
      final service = PhoneFixture()
        ..book = {
          'kind': 'recent',
          'entries': [
            {
              'name': 'Test caller',
              'numbers': ['12345'],
            },
          ],
        };
      addTearDown(service.changes.close);
      Future<void> show(int request) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CallsPage(service: service, recentCallsRequest: request),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(0);
      expect(service.commands, isEmpty);
      await tester.tap(find.text('Contacts'));
      await tester.pumpAndSettle();
      expect(find.text('Test caller'), findsNothing);
      await show(1);
      expect(service.commands, [('callsPhonebook', 'recent:0')]);
      await tester.pump(const Duration(milliseconds: 16));
      final tile = find.ancestor(
        of: find.text('Test caller'),
        matching: find.byType(ListTile),
      );
      expect(tester.widget<ListTile>(tile).onTap, isNotNull);
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '12345',
      );
      expect(service.commands.length, 1);
      await tester.ensureVisible(find.text('Call'));
      await tester.tap(find.text('Call'));
      await tester.pumpAndSettle();
      expect(service.commands.last, ('callsDial', '12345'));
      service.connected = false;
      service.changes.add(service.connectivity);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recents'));
      await tester.pumpAndSettle();
      expect(find.text('Test caller'), findsNothing);
    },
  );
  testWidgets(
    'vehicle model opens service demo on long press and exposes sample module details',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: VehicleAbout(model: 'Bench sedan')),
        ),
      );
      await tester.tap(find.text('Bench sedan'));
      await tester.pumpAndSettle();
      expect(find.text('Service Mode'), findsNothing);
      await tester.longPress(find.text('Bench sedan'));
      await tester.pumpAndSettle();
      expect(find.text('Demo data'), findsOneWidget);
      await tester.ensureVisible(find.text('Infotainment'));
      await tester.tap(find.text('Infotainment'));
      await tester.pumpAndSettle();
      expect(find.textContaining('during a previous start'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('About this vehicle'), findsOneWidget);
    },
  );
}
