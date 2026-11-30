import 'package:argo/app/shell/dashboard_app_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('portrait sheet resizes from its handle while its page scrolls', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var closed = 0;
    Widget build(double split) => MaterialApp(
      home: DashboardAppSheet(
        label: 'Settings',
        splitFraction: split,
        onClose: () => closed++,
        child: ListView.builder(
          controller: scroll,
          itemCount: 30,
          itemBuilder: (_, i) => ListTile(title: Text('Setting $i')),
        ),
      ),
    );
    await tester.pumpWidget(build(.3));
    final handle = find.byKey(const ValueKey('app-handle-Settings'));
    expect(tester.getTopLeft(handle).dy, 240);

    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(tester.getTopLeft(handle).dy, 240);

    final drag = await tester.startGesture(tester.getCenter(handle));
    await drag.moveBy(const Offset(0, -70));
    await tester.pump();
    expect(tester.getTopLeft(handle).dy, lessThan(240));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(handle).dy, 240);

    await tester.tap(find.byTooltip('Expand Settings'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(handle).dy, 0);
    expect(scroll.offset, greaterThan(0));
    await tester.tap(find.byTooltip('Show split view'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(handle).dy, 240);

    tester.view.physicalSize = const Size(800, 600);
    await tester.pumpWidget(build(.12));
    expect(tester.getTopLeft(handle).dy, 72);
    await tester.pumpWidget(build(0));
    expect(tester.getTopLeft(handle).dy, 0);
    expect(find.byTooltip('Expand Settings'), findsNothing);
    await tester.fling(handle, const Offset(0, 100), 800);
    await tester.pumpAndSettle();
    expect(closed, 1);
  });
}
