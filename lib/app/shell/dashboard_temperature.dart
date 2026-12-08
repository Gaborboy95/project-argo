import 'dart:async';

import '../../core/haptics/haptics.dart';
import '../../core/climate/climate_service.dart';

import 'package:material_ui/material_ui.dart';

/// Temperature-owned horizontal gestures; vertical gestures belong to the panel.
class DashboardTemperature extends StatefulWidget {
  const DashboardTemperature({
    super.key,
    required this.side,
    required this.value,
    required this.onChange,
    required this.onTap,
    required this.scale,
    this.range,
    this.pending = false,
    this.failure,
    this.onImmediate,
    this.compact = false,
  });
  final String side;
  final double? value;
  final double scale;
  final ClimateTemperatureRange? range;
  final bool pending, compact;
  final String? failure;
  final ValueChanged<double>? onImmediate;
  final ValueChanged<double>? onChange;
  final VoidCallback? onTap;
  @override
  State<DashboardTemperature> createState() => _DashboardTemperatureState();
}

class _DashboardTemperatureState extends State<DashboardTemperature> {
  Timer? _hide;
  bool _adjusting = false;
  double _start = 0, _distance = 0;
  bool get _enabled => widget.range != null && widget.onChange != null;
  double get _value =>
      widget.value ?? (widget.range!.minC + widget.range!.maxC) / 2;
  void _change(double value, {bool immediate = false}) {
    if (!_enabled) return;
    final next = widget.range!.snap(value);
    if (next != widget.value) {
      Haptics.play(
        next == widget.range!.minC || next == widget.range!.maxC
            ? Pulse.limit
            : Pulse.step,
      );
      (immediate ? widget.onImmediate ?? widget.onChange : widget.onChange)
          ?.call(next);
    }
    _hide?.cancel();
    setState(() => _adjusting = true);
    _hide = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _adjusting = false);
    });
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final row = widget.compact
          ? c.maxHeight
          : (c.maxHeight - 6).clamp(0.0, double.infinity) / 3;
      final icon = (30 * widget.scale).clamp(0.0, row).toDouble();
      return Stack(
        children: [
          Column(
            children: [
              if (!widget.compact)
                SizedBox(
                  height: row,
                  width: double.infinity,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: '${widget.side} warmer',
                    onPressed: _enabled
                        ? () => _change(
                            _value + widget.range!.stepC,
                            immediate: true,
                          )
                        : null,
                    icon: Icon(Icons.arrow_drop_up, size: icon),
                  ),
                ),
              SizedBox(
                height: row,
                width: double.infinity,
                child: GestureDetector(
                  key: ValueKey('temperature-${widget.side}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  onHorizontalDragStart: !_enabled
                      ? null
                      : (_) {
                          _start = _value;
                          _distance = 0;
                        },
                  onHorizontalDragUpdate: !_enabled
                      ? null
                      : (e) {
                          _distance += e.delta.dx;
                          _change(_start + _distance / 32);
                        },
                  child: Semantics(
                    button: true,
                    enabled: _enabled || widget.onTap != null,
                    label:
                        '${widget.side} temperature${widget.pending ? ', pending' : ''}${widget.failure != null ? ', request failed' : ''}',
                    value: widget.value == null
                        ? 'Unknown'
                        : '${widget.value!.toStringAsFixed(1)} degrees',
                    onTap: widget.onTap,
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.compact)
                              Text(
                                widget.side,
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                            Text(
                              widget.value == null
                                  ? '--'
                                  : '${widget.value!.toStringAsFixed(1)}°',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize:
                                    ((widget.compact ? 24 : 36) * widget.scale)
                                        .clamp(0.0, row * .85),
                                fontWeight: FontWeight.w500,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!widget.compact)
                SizedBox(
                  height: row,
                  width: double.infinity,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: '${widget.side} cooler',
                    onPressed: _enabled
                        ? () => _change(
                            _value - widget.range!.stepC,
                            immediate: true,
                          )
                        : null,
                    icon: Icon(Icons.arrow_drop_down, size: icon),
                  ),
                ),
            ],
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 6,
            child: _adjusting && _enabled
                ? LayoutBuilder(
                    builder: (_, bar) => Stack(
                      children: [
                        Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Colors.blue, Colors.grey, Colors.red],
                            ),
                          ),
                        ),
                        Positioned(
                          left:
                              ((_value - widget.range!.minC) /
                                      (widget.range!.maxC -
                                          widget.range!.minC) *
                                      (bar.maxWidth - 4))
                                  .clamp(0, bar.maxWidth),
                          width: 4,
                          top: 0,
                          bottom: 0,
                          child: const ColoredBox(color: Colors.white),
                        ),
                        if (widget.pending)
                          const Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(minHeight: 2),
                          ),
                      ],
                    ),
                  )
                : widget.pending
                ? const LinearProgressIndicator(minHeight: 2)
                : widget.failure != null
                ? Tooltip(
                    message: widget.failure!,
                    child: Container(
                      height: 2,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  )
                : const SizedBox(),
          ),
        ],
      );
    },
  );
}

class ClimateTemperatureControl extends StatelessWidget {
  const ClimateTemperatureControl({
    super.key,
    required this.service,
    required this.zone,
    required this.side,
    required this.scale,
    this.onTap,
    this.compact = false,
  });
  final ClimateService? service;
  final String zone, side;
  final double scale;
  final VoidCallback? onTap;

  /// Compact docks use a single tap and horizontal adjustment target per zone.
  final bool compact;
  @override
  Widget build(BuildContext context) => StreamBuilder<ClimateSnapshot>(
    stream: service?.changes,
    initialData: service?.current ?? ClimateSnapshot(),
    builder: (context, snapshot) {
      final state = snapshot.requireData;
      final range = state.available ? state.capabilities?.zones[zone] : null;
      final value = state.temperatures[zone] ?? const ClimateValue<double>();
      return Column(
        children: [
          if (state.simulated)
            const Text(
              'SIMULATION',
              style: TextStyle(fontSize: 9, letterSpacing: 1),
            ),
          Expanded(
            child: DashboardTemperature(
              compact: compact || state.capabilities?.readOnly == true,
              side: side,
              value: value.displayed,
              range: state.canAdjust ? range : null,
              pending: value.pending,
              failure: value.failure,
              onChange: !state.canAdjust || range == null
                  ? null
                  : (v) => service!.requestTemperature(zone, v),
              onImmediate: !state.canAdjust || range == null
                  ? null
                  : (v) =>
                        service!.requestTemperature(zone, v, immediate: true),
              onTap: range == null ? null : onTap,
              scale: scale,
            ),
          ),
        ],
      );
    },
  );
}
