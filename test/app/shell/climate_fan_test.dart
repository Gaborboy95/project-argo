import 'package:argo/app/shell/climate_fan.dart';
import 'package:argo/core/climate/climate_service.dart';
import 'package:argo/core/haptics/haptics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final track = find.byKey(const ValueKey('climate-fan-track'));
  late List<double> requests;
  late List<Pulse> pulses;
  setUp(() {
    requests = [];
    pulses = [];
    Haptics.output = pulses.add;
  });
  tearDown(() => Haptics.output = null);
  Widget panel({
    bool readOnly = false,
    double? current = 2,
    ClimateRange? range,
  }) => MaterialApp(
    home: Scaffold(
      body: ClimateFan(
        range: range ?? ClimateRange(0, 8, 1),
        value: ClimateValue(confirmed: current),
        readOnly: readOnly,
        onChanged: readOnly ? null : requests.add,
      ),
    ),
  );

  testWidgets('detents preview locally, send once and respect the end stop', (
    tester,
  ) async {
    await tester.pumpWidget(panel());
    final rect = tester.getRect(track);
    Offset point(double step) =>
        Offset(rect.left + 14 + (rect.width - 28) * step / 8, rect.center.dy);
    final gesture = await tester.startGesture(point(2));
    await gesture.moveTo(point(4));
    await tester.pump();
    expect(find.text('4'), findsOneWidget);
    final count = pulses.length;
    expect(count, greaterThan(0));
    await gesture.moveTo(point(4.2));
    expect(pulses, hasLength(count));
    await gesture.moveTo(point(8));
    await tester.pump();
    expect(requests, isEmpty);
    expect(pulses.last, Pulse.limit);
    await gesture.up();
    expect(requests, [8.0]);
    await tester.tapAt(point(2));
    expect(requests, [8.0]);
  });
  testWidgets('cancel and read-only interactions send no vehicle command', (
    tester,
  ) async {
    await tester.pumpWidget(panel());
    final g = await tester.startGesture(tester.getCenter(track));
    await g.moveBy(const Offset(85, 0));
    await g.cancel();
    await tester.pump();
    expect(find.text('2'), findsOneWidget);
    pulses.clear();
    await tester.pumpWidget(panel(readOnly: true));
    await tester.tap(track);
    await tester.drag(track, const Offset(85, 0));
    expect(find.byTooltip('Raise fan'), findsNothing);
    expect(pulses, isEmpty);
    expect(requests, isEmpty);
  });
  testWidgets('unknown feedback and non-unit detents use the profile', (
    tester,
  ) async {
    await tester.pumpWidget(panel(current: null, range: ClimateRange(1, 7, 2)));
    expect(find.text('--'), findsOneWidget);
    await tester.tapAt(tester.getRect(track).centerRight - const Offset(5, 0));
    await tester.tap(find.byTooltip('Raise fan'));
    expect(requests, [7.0, 3.0]);
    expect(pulses, [Pulse.limit, Pulse.step]);
  });
}
