import 'package:material_ui/material_ui.dart';

import '../../core/climate/climate_service.dart';
import '../../core/haptics/haptics.dart';
import 'climate_airflow.dart';
import 'climate_fan.dart';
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
        final color = selected ? colors.onPrimary : colors.onSurfaceVariant;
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
                  onTap: enabled
                      ? () {
                          Haptics.play(selected ? Pulse.disable : Pulse.enable);
                          change(!selected);
                        }
                      : null,
                  child: SizedBox(
                    height: compact ? 48 : 58,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (value.pending)
                              SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: color,
                                ),
                              )
                            else
                              Icon(icon, color: color, size: 22),
                            const SizedBox(width: 8),
                            Text(
                              value.displayed == null ? '$label —' : label,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: color,
                                fontWeight: FontWeight.w600,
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
          mode(ClimateMode.upper, 'Upper', Icons.vertical_align_top),
        if (state.modes.containsKey(ClimateMode.face))
          mode(ClimateMode.face, 'Face', Icons.air),
        if (state.modes.containsKey(ClimateMode.feet))
          mode(ClimateMode.feet, 'Feet', Icons.south_east),
      ];
      final zonesFirst = compact || vents.isEmpty;
      final temperatureControls = <Widget>[
        if (zones.isNotEmpty) ...[
          SizedBox(height: compact ? 4 : 10),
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
                          vertical: compact ? 2 : 6,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Column(
                          children: [
                            if (!compact || zones.length > 2)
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
                                  : 148,
                              child: ClimateTemperatureControl(
                                service: service,
                                zone: zone.$1,
                                side: zone.$2,
                                scale: 1.12,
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
      ];
      return Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 12 : 24,
          10,
          compact ? 12 : 24,
          compact ? 14 : 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 50,
                height: 5,
                decoration: BoxDecoration(
                  color: colors.outlineVariant,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    state.simulated
                        ? 'Climate • simulation'
                        : caps?.readOnly == true
                        ? 'Climate • Read only'
                        : 'Climate',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close climate',
                  onPressed: Haptics.wrap(onDismiss, Pulse.panel),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (!state.available) const Text('Vehicle climate unavailable'),
            if (zonesFirst) ...temperatureControls,
            if (state.simulated)
              const Text('Simulated feedback — no vehicle actuation'),
            if (switches.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(children: switches),
            ],
            if (vents.isNotEmpty) ...[
              SizedBox(height: compact ? 8 : 14),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      colors.surfaceContainerLow,
                      Color.alphaBlend(
                        colors.primary.withValues(alpha: .07),
                        colors.surfaceContainerLow,
                      ),
                    ],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: LayoutBuilder(
                    builder: (context, bounds) {
                      final illustration = RepaintBoundary(
                        child: CustomPaint(
                          painter: ClimateAirflow(state, colors),
                          child: SizedBox(
                            height: compact ? 108 : 168,
                            width: double.infinity,
                          ),
                        ),
                      );
                      if (bounds.maxWidth < 460) {
                        return Column(
                          children: [
                            if (!compact) illustration,
                            Row(children: vents),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: illustration),
                          SizedBox(
                            width: 156,
                            height: compact ? 152 : 188,
                            child: Column(
                              children: [
                                for (final vent in vents)
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 3,
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [vent],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
            if (caps?.fan case final range?) ...[
              const SizedBox(height: 8),
              ClimateFan(
                range: range,
                value: state.fan,
                readOnly: caps!.readOnly,
                onChanged: state.canAdjust ? service!.requestFanLevel : null,
              ),
            ],
            if (!zonesFirst) ...temperatureControls,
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
