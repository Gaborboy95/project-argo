import 'package:argo/app/shell/dashboard_climate.dart';
import 'package:argo/app/shell/dashboard_temperature.dart';
import 'package:argo/core/climate/climate_service.dart';
import 'package:argo/core/diagnostics/diagnostics_service.dart';
import 'package:argo/integrations/veloce/veloce_vehicle_data_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';

void main() {
  testWidgets(
    'passive climate follows feedback, ignores edits and expires stale values',
    (tester) async {
      final data = VehicleDataBus();
      final requests = <Object>[];
      final service = VehicleClimateService(
        capabilities: ClimateCapabilities(
          zones: {'front_left': ClimateTemperatureRange(18, 28, .5)},
          readOnly: true,
        ),
        vehicle: VeloceVehicleDataService(data),
        diagnostics: DiagnosticsService(),
        authorize: (_) async => true,
        publish: (request) async {
          requests.add(request);
        },
      )..invalidate(available: true);
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClimateTemperatureControl(
              service: service,
              zone: 'front_left',
              side: 'Left',
              scale: 1,
              onTap: () => opened = true,
            ),
          ),
        ),
      );
      for (final value in [24.0, 23.5, 23.0, 24.0]) {
        data.publish(
          'climate.front_left.target_temperature_c',
          value,
          sourcePluginId: 'observer',
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('${value.toStringAsFixed(1)}°'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('temperature-Left')));
      expect(opened, isTrue);
      await tester.drag(
        find.byKey(const ValueKey('temperature-Left')),
        const Offset(80, 0),
      );
      service.requestTemperature('front_left', 26, immediate: true);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, isEmpty);
      expect(find.text('24.0°'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('--'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await service.close();
    },
  );

  testWidgets(
    'compact temperatures open climate and fit pending or failed large text',
    (tester) async {
      final service = VehicleClimateService(
        capabilities: ClimateCapabilities.simulation(),
        diagnostics: DiagnosticsService(),
        authorize: (_) async => true,
        publish: (_) async {},
      );
      service.invalidate(available: true);
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SizedBox(
                width: 96,
                height: 64,
                child: ClimateTemperatureControl(
                  service: service,
                  zone: 'front_left',
                  side: 'Left',
                  scale: 1.3,
                  compact: true,
                  onTap: () => opens++,
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byTooltip('Left warmer'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('temperature-Left')));
      expect(opens, 1);
      service.requestTemperature('front_left', 23, immediate: true);
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byKey(const ValueKey('temperature-Left')),
        const Offset(96, 0),
      );
      await tester.pump();
      expect(opens, 1);
      expect(
        service.current.temperatures['front_left']!.displayed,
        greaterThan(23),
      );
      service.invalidate();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('temperature-Left')));
      expect(opens, 1);
      await tester.pumpWidget(const SizedBox());
      await service.close();
    },
  );

  testWidgets(
    'unknown, pending, confirmed and failed temperatures never invent feedback',
    (tester) async {
      final data = VehicleDataBus(), diagnostics = DiagnosticsService();
      final service = VehicleClimateService(
        capabilities: ClimateCapabilities.simulation(),
        vehicle: VeloceVehicleDataService(data),
        diagnostics: diagnostics,
        authorize: (_) async => true,
        publish: (_) async {},
      );
      service.invalidate(available: true);
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 180,
              width: 200,
              child: ClimateTemperatureControl(
                service: service,
                zone: 'front_left',
                side: 'Left',
                scale: 1,
                onTap: () => opened = true,
              ),
            ),
          ),
        ),
      );
      expect(find.text('--'), findsOneWidget);
      expect(find.text('SIMULATION'), findsNothing);
      await tester.tap(find.byTooltip('Left warmer'));
      await tester.pump();
      expect(find.text('22.5°'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(service.current.temperatures['front_left']!.confirmed, isNull);
      data.publish(
        'climate.front_left.target_temperature_c',
        22.5,
        sourcePluginId: 'selected',
      );
      await tester.pump();
      await tester.pump();
      expect(service.current.temperatures['front_left']!.confirmed, 22.5);
      await tester.tap(find.byTooltip('Left warmer'));
      await tester.pump();
      expect(find.text('23.0°'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('22.5°'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      service.invalidate();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('temperature-Left')));
      expect(opened, isFalse);
      expect(find.text('--'), findsOneWidget);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DashboardClimate(onDismiss: () {})),
        ),
      );
      expect(find.text('Vehicle climate unavailable'), findsOneWidget);
      expect(find.text('Fan'), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(tester.takeException(), isNull);
      await service.close();
      await data.close();
    },
  );
}
