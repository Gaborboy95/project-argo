import '../vehicle/vehicle_data_service.dart';
import '../vehicle/vehicle_signal.dart';
import '../vehicle/vehicle_signals.dart';

/// Units used by the Android Auto sensor channel. Missing samples stay null.
typedef ProjectionVehicleTelemetry = ({
  bool? nightMode,
  int? speedMmPerSecond,
  int? rpmMilli,
  int? temperatureMilliCelsius,
});

abstract final class ProjectionVehicleSensors {
  static final _speedMps = _number('vehicle.speed.mps');
  static final _speedKmh = _number('vehicle.speed_kmh');
  static final _outside = _number('climate.outside_temperature_c');

  static VehicleSignal<double> _number(String key) => VehicleSignal(
    key: key,
    decode: (value) {
      if (value is num && value.isFinite) return value.toDouble();
      throw FormatException('Invalid vehicle measurement for $key');
    },
  );

  static ProjectionVehicleTelemetry read(
    VehicleDataService? data, {
    String mapAppearance = 'vehicle',
    DateTime? at,
  }) {
    final now = at ?? DateTime.now();
    T? fresh<T>(VehicleSignal<T> signal) {
      try {
        final point = data?.current(signal);
        if (point == null) return null;
        final age = now.difference(point.timestamp);
        if (age.isNegative || age > const Duration(seconds: 3)) return null;
        return point.value;
      } on FormatException {
        return null;
      }
    }

    double? sample(VehicleSignal<double> signal, double min, double max) {
      final value = fresh(signal);
      return value != null && value.isFinite && value >= min && value <= max
          ? value
          : null;
    }

    final speed = sample(_speedMps, 0, 200);
    final kmh = speed == null ? sample(_speedKmh, 0, 720) : null;
    final rpm = sample(VehicleSignals.engineRpm, 0, 30000);
    final temperature = sample(_outside, -100, 150);
    return (
      nightMode: switch (mapAppearance) {
        'vehicle' => fresh(VehicleSignals.nightMode),
        'day' => false,
        'night' => true,
        _ => null,
      },
      speedMmPerSecond: speed != null
          ? (speed * 1000).round()
          : kmh == null
          ? null
          : (kmh * 1000 / 3.6).round(),
      rpmMilli: rpm == null ? null : (rpm * 1000).round(),
      temperatureMilliCelsius: temperature == null
          ? null
          : (temperature * 1000).round(),
    );
  }
}
