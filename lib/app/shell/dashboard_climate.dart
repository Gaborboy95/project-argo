import 'package:material_ui/material_ui.dart';

import '../../core/climate/climate_service.dart';
import 'dashboard_temperature.dart';

class DashboardClimate extends StatelessWidget {
  const DashboardClimate({
    super.key,
    required this.onDismiss,
    this.service,
    this.compact = false,
  });
  final VoidCallback onDismiss;
  final ClimateService? service;
  final bool compact;

  @override
  Widget build(BuildContext context) => StreamBuilder<ClimateSnapshot>(
    stream: service?.changes,
    initialData: service?.current ?? ClimateSnapshot(),
    builder: (context, snapshot) {
      final state = snapshot.requireData;
      final caps = state.capabilities;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final fan = state.fan.displayed;
      final zones = [
        for (final zone in const [
          ('front_left', 'Left', 'Front left'),
          ('front_right', 'Right', 'Front right'),
          ('rear_left', 'Rear left', 'Rear left'),
          ('rear_right', 'Rear right', 'Rear right'),
        ])
          if (caps?.zones.containsKey(zone.$1) == true) zone,
      ];
      Widget control(
        String label,
        IconData icon,
        ClimateValue<bool> value,
        ValueChanged<bool> change,
      ) {
        final selected = value.displayed == true;
        final enabled = state.canAdjust && !value.pending;
        final color = selected ? colors.onPrimary : colors.onSurface;
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Semantics(
              selected: selected,
              enabled: enabled,
              button: true,
              value: value.pending
                  ? 'Pending'
                  : value.displayed == null
                  ? 'Unknown'
                  : selected
                  ? 'On'
                  : 'Off',
              child: Material(
                color: selected ? colors.primary : colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: enabled ? () => change(!selected) : null,
                  child: SizedBox(
                    height: compact ? 56 : 76,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (value.pending)
                              SizedBox.square(
                                dimension: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: color,
                                ),
                              )
                            else
                              Icon(icon, color: color, size: 25),
                            const SizedBox(height: 4),
                            Text(
                              value.displayed == null ? '$label —' : label,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: color,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      Widget mode(ClimateMode mode, String title, IconData icon) => control(
        title,
        icon,
        state.modes[mode]!,
        (enabled) => service!.requestMode(mode, enabled),
      );
      final switches = [
        if (caps?.acSupported == true)
          control('A/C', Icons.ac_unit, state.ac, (v) => service!.requestAc(v)),
        if (state.modes.containsKey(ClimateMode.auto))
          mode(ClimateMode.auto, 'AUTO', Icons.auto_mode),
        if (state.modes.containsKey(ClimateMode.sync))
          mode(ClimateMode.sync, 'SYNC', Icons.sync),
      ];
      final vents = [
        if (state.modes.containsKey(ClimateMode.upper))
          mode(ClimateMode.upper, 'Upper', Icons.north),
        if (state.modes.containsKey(ClimateMode.face))
          mode(ClimateMode.face, 'Face', Icons.face),
        if (state.modes.containsKey(ClimateMode.feet))
          mode(ClimateMode.feet, 'Feet', Icons.south),
      ];
      return Padding(
        padding: EdgeInsets.all(compact ? 12 : 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    state.simulated
                        ? 'Climate • simulation'
                        : caps?.readOnly == true
                        ? 'Climate • Read only'
                        : 'Climate',
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                IconButton(
                  tooltip: 'Close climate',
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (!state.available) const Text('Vehicle climate unavailable'),
            if (state.simulated && !compact)
              const Text('Simulated feedback — no vehicle actuation'),
            if (zones.isNotEmpty) ...[
              SizedBox(height: compact ? 4 : 16),
              LayoutBuilder(
                builder: (context, bounds) {
                  final columns = bounds.maxWidth < 540 && zones.length > 2
                      ? 2
                      : zones.length;
                  return Wrap(
                    runSpacing: 8,
                    children: [
                      for (final zone in zones)
                        SizedBox(
                          width: bounds.maxWidth / columns,
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            padding: EdgeInsets.symmetric(
                              vertical: compact ? 2 : 8,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Column(
                              children: [
                                if (caps?.readOnly != true &&
                                    (!compact || zones.length > 2))
                                  Text(
                                    zone.$3,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                SizedBox(
                                  height: caps?.readOnly == true
                                      ? 80
                                      : compact
                                      ? 132
                                      : 162,
                                  child: ClimateTemperatureControl(
                                    service: service,
                                    zone: zone.$1,
                                    side: zone.$2,
                                    scale: 1.18,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
            if (state.simulated && compact)
              const Text('Simulated feedback — no vehicle actuation'),
            if (switches.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(children: switches),
            ],
            if (caps?.fan case final range?) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  const SizedBox(width: 8),
                  const Icon(Icons.air),
                  const SizedBox(width: 8),
                  const Text('Fan'),
                  if (caps?.readOnly != true)
                    IconButton(
                      tooltip: 'Lower fan',
                      icon: const Icon(Icons.remove),
                      onPressed:
                          state.canAdjust && fan != null && fan > range.min
                          ? () => service!.requestFanLevel(
                              range.snap(fan - range.step),
                            )
                          : null,
                    ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: LinearProgressIndicator(
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(8),
                        value: fan == null
                            ? 0
                            : (fan - range.min) / (range.max - range.min),
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ),
                  ),
                  Text(
                    fan == null
                        ? '--'
                        : '${fan.toStringAsFixed(fan % 1 == 0 ? 0 : 1)}${state.fan.pending ? ' …' : ''}',
                  ),
                  if (caps?.readOnly != true)
                    IconButton(
                      tooltip: 'Raise fan',
                      icon: const Icon(Icons.add),
                      onPressed:
                          state.canAdjust && (fan == null || fan < range.max)
                          ? () => service!.requestFanLevel(
                              range.snap((fan ?? range.min) + range.step),
                            )
                          : null,
                    ),
                ],
              ),
            ],
            if (vents.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Air distribution', style: theme.textTheme.titleMedium),
              const SizedBox(height: 10),
              Row(children: vents),
            ],
            for (final failure in {
              state.fan.failure,
              state.ac.failure,
              for (final v in state.modes.values) v.failure,
            }.whereType<String>())
              Text(failure, style: TextStyle(color: colors.error)),
          ],
        ),
      );
    },
  );
}
