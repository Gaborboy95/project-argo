typedef ClimateZoneId = String;

class ClimateRange {
  ClimateRange(this.min, this.max, this.step) {
    if (!min.isFinite ||
        !max.isFinite ||
        !step.isFinite ||
        min >= max ||
        !(max - min).isFinite ||
        !((max - min) / step).isFinite ||
        step <= 0 ||
        step > max - min) {
      throw ArgumentError('Invalid climate range');
    }
  }
  final double min, max, step;
  bool contains(double value) =>
      value.isFinite &&
      value >= min &&
      value <= max &&
      (((value - min) / step) - ((value - min) / step).round()).abs() < 1e-6;
  double snap(double value) =>
      min +
      ((value - min) / step).round().clamp(
            0,
            ((max - min) / step + 1e-9).floor(),
          ) *
          step;
}

class ClimateTemperatureRange extends ClimateRange {
  ClimateTemperatureRange(super.minC, super.maxC, super.stepC);
  double get minC => min;
  double get maxC => max;
  double get stepC => step;
}

enum ClimateMode {
  auto,
  sync,
  upper,
  face,
  feet;

  String get signal => 'climate.$name.enabled';
}

class ClimateCapabilities {
  ClimateCapabilities({
    required Map<ClimateZoneId, ClimateTemperatureRange> zones,
    this.fan,
    this.acSupported = false,
    Set<ClimateMode> modes = const {},
    this.readOnly = false,
  }) : modes = Set.unmodifiable(modes),
       zones = Map.unmodifiable(zones) {
    if (zones.length > 8 ||
        zones.keys.any(
          (id) => !RegExp(r'^[a-z][a-z0-9_]{0,31}$').hasMatch(id),
        )) {
      throw ArgumentError('Invalid climate zone IDs');
    }
  }
  final Map<ClimateZoneId, ClimateTemperatureRange> zones;
  final ClimateRange? fan;
  final bool acSupported;
  final Set<ClimateMode> modes;
  final bool readOnly;
  bool get usable =>
      zones.isNotEmpty || fan != null || acSupported || modes.isNotEmpty;

  static ClimateCapabilities parse(Object? value, {bool readOnly = false}) {
    if (value is! Map<String, Object?>) {
      throw const FormatException('climate must be an object');
    }
    ClimateTemperatureRange range(
      Object? raw,
      String min,
      String max,
      String step,
    ) {
      if (raw is! Map<String, Object?> ||
          raw[min] is! num ||
          raw[max] is! num ||
          raw[step] is! num) {
        throw const FormatException(
          'Climate range requires numeric min/max/step',
        );
      }
      return ClimateTemperatureRange(
        (raw[min] as num).toDouble(),
        (raw[max] as num).toDouble(),
        (raw[step] as num).toDouble(),
      );
    }

    final zones = value['zones'] ?? <String, Object?>{};
    final features = value['features'] ?? <Object?>[];
    if (zones is! Map<String, Object?> ||
        features is! List ||
        features.any(
          (v) => v != 'ac' && !ClimateMode.values.any((mode) => mode.name == v),
        ) ||
        features.toSet().length != features.length) {
      throw const FormatException('Invalid climate zones/features');
    }
    return ClimateCapabilities(
      zones: {
        for (final e in zones.entries)
          e.key: range(e.value, 'minC', 'maxC', 'stepC'),
      },
      fan: value.containsKey('fan')
          ? range(value['fan'], 'min', 'max', 'step')
          : null,
      readOnly: readOnly,
      acSupported: features.contains('ac'),
      modes: {
        for (final mode in ClimateMode.values)
          if (features.contains(mode.name)) mode,
      },
    );
  }

  static ClimateCapabilities simulation() => ClimateCapabilities(
    zones: {
      for (final zone in ['front_left', 'front_right'])
        zone: ClimateTemperatureRange(18, 26, .5),
    },
    fan: ClimateRange(0, 5, 1),
    acSupported: true,
  );
}

class ClimateValue<T> {
  const ClimateValue({
    this.confirmed,
    this.requested,
    this.pending = false,
    this.failure,
  });
  final T? confirmed, requested;
  final bool pending;
  final String? failure;
  T? get displayed => pending ? requested : confirmed;
}

class ClimateSnapshot {
  ClimateSnapshot({
    this.capabilities,
    this.available = false,
    this.simulated = false,
    Map<ClimateZoneId, ClimateValue<double>> temperatures = const {},
    this.fan = const ClimateValue(),
    this.ac = const ClimateValue(),
    Map<ClimateMode, ClimateValue<bool>> modes = const {},
  }) : modes = Map.unmodifiable(modes),
       temperatures = Map.unmodifiable(temperatures);
  final ClimateCapabilities? capabilities;
  final bool available, simulated;
  bool get canAdjust => available && capabilities?.readOnly == false;
  final Map<ClimateZoneId, ClimateValue<double>> temperatures;
  final ClimateValue<double> fan;
  final ClimateValue<bool> ac;
  final Map<ClimateMode, ClimateValue<bool>> modes;
}
