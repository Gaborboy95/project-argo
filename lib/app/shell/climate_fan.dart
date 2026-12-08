import 'package:material_ui/material_ui.dart';

import '../../core/climate/climate_service.dart';
import '../../core/haptics/haptics.dart';

/// Preview each detent locally. A completed gesture sends one vehicle request.
class ClimateFan extends StatefulWidget {
  const ClimateFan({
    super.key,
    required this.range,
    required this.value,
    required this.onChanged,
    required this.readOnly,
  });
  final ClimateRange range;
  final ClimateValue<double> value;
  final ValueChanged<double>? onChanged;
  final bool readOnly;
  @override
  State<ClimateFan> createState() => _ClimateFanState();
}

class _ClimateFanState extends State<ClimateFan> {
  double? _preview;
  ClimateRange get range => widget.range;
  double get _last => range.snap(range.max);
  double? get _level => _preview ?? widget.value.displayed;
  int get _steps => ((_last - range.min) / range.step).round();

  @override
  void didUpdateWidget(ClimateFan oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onChanged == null || oldWidget.range != range) _preview = null;
  }

  void _select(double target, {bool drag = false}) {
    if (widget.onChanged == null) return;
    final value = range.snap(target);
    if (_level != value) {
      Haptics.play(
        value == range.min || value == _last ? Pulse.limit : Pulse.step,
      );
    }
    if (drag) {
      setState(() => _preview = value);
    } else if (value != widget.value.displayed) {
      widget.onChanged!(value);
    }
  }

  void _finish({bool cancel = false}) {
    final level = _preview;
    if (level == null) return;
    setState(() => _preview = null);
    if (!cancel && level != widget.value.displayed) {
      widget.onChanged?.call(level);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final level = _level;
    final label = level == null
        ? '--'
        : level.toStringAsFixed(level % 1 == 0 ? 0 : 1);
    final enabled = widget.onChanged != null && !widget.readOnly;
    final lower = enabled && level != null && level > range.min
        ? () => _select(level - range.step)
        : null;
    final raise = enabled && (level == null || level < _last)
        ? () => _select((level ?? range.min) + range.step)
        : null;
    return Row(
      children: [
        SizedBox(
          width: 56,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              children: [
                Text(
                  'Fan',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
                Text(
                  label,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (widget.value.pending)
                  const SizedBox(
                    width: 28,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          ),
        ),
        if (!widget.readOnly)
          IconButton(
            tooltip: 'Lower fan',
            onPressed: lower,
            icon: const Icon(Icons.remove),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final width = (bounds.maxWidth - 28).clamp(1.0, double.infinity);
              final rtl = Directionality.of(context) == TextDirection.rtl;
              double target(Offset p) {
                final fraction = ((p.dx - 14) / width).clamp(0.0, 1.0);
                return range.min +
                    (rtl ? 1 - fraction : fraction) * (_last - range.min);
              }

              return Semantics(
                label: 'Fan speed',
                value: level == null ? 'Unknown' : label,
                increasedValue: raise == null
                    ? null
                    : range.snap((level ?? range.min) + range.step).toString(),
                decreasedValue: lower == null
                    ? null
                    : range.snap(level! - range.step).toString(),
                slider: true,
                enabled: enabled,
                onIncrease: raise,
                onDecrease: lower,
                // Flutter can finish an accepted drag with onEnd on cancel.
                child: Listener(
                  onPointerCancel: (_) => _finish(cancel: true),
                  child: GestureDetector(
                    key: const ValueKey('climate-fan-track'),
                    behavior: HitTestBehavior.opaque,
                    onTapUp: enabled
                        ? (e) => _select(target(e.localPosition))
                        : null,
                    onHorizontalDragStart: enabled
                        ? (e) => _select(target(e.localPosition), drag: true)
                        : null,
                    onHorizontalDragUpdate: enabled
                        ? (e) => _select(target(e.localPosition), drag: true)
                        : null,
                    onHorizontalDragEnd: enabled ? (_) => _finish() : null,
                    onHorizontalDragCancel: enabled
                        ? () => _finish(cancel: true)
                        : null,
                    child: SizedBox(
                      height: 64,
                      child: CustomPaint(
                        painter: _FanTrack(
                          fraction: level == null
                              ? null
                              : ((level - range.min) / (_last - range.min))
                                    .clamp(0.0, 1.0),
                          steps: _steps,
                          rtl: rtl,
                          active: _preview != null,
                          colors: colors,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (!widget.readOnly)
          IconButton(
            tooltip: 'Raise fan',
            onPressed: raise,
            icon: const Icon(Icons.add),
          ),
      ],
    );
  }
}

class _FanTrack extends CustomPainter {
  _FanTrack({
    required this.fraction,
    required this.steps,
    required this.rtl,
    required this.active,
    required this.colors,
  });
  final double? fraction;
  final int steps;
  final bool rtl, active;
  final ColorScheme colors;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 28) return;
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final span = size.width - 28;
    final x = 14 + (fraction ?? 0) * span;
    final y = size.height / 2;
    final pen = Paint()
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round
      ..color = colors.outlineVariant;
    canvas.drawLine(Offset(14, y), Offset(14 + span, y), pen);
    if (fraction != null && x > 14) {
      canvas.drawLine(Offset(14, y), Offset(x, y), pen..color = colors.primary);
    }
    final stride = (steps * 7 / span).ceil().clamp(1, steps);
    for (int i = 0; i <= steps; i += stride) {
      final at = 14 + span * i / steps;
      pen.color = at < x ? colors.onPrimary : colors.onSurfaceVariant;
      canvas.drawCircle(Offset(at, y), 2.1, pen);
      canvas.drawLine(
        Offset(at, y + 13),
        Offset(at, y + 17),
        pen
          ..strokeWidth = 1.6
          ..color = colors.outline,
      );
    }
    if (fraction == null) return;
    final center = Offset(x, y);
    if (active) {
      canvas.drawCircle(
        center,
        23,
        pen..color = colors.primary.withValues(alpha: .16),
      );
    }
    canvas.drawCircle(center, 14, pen..color = colors.primary);
    canvas.drawCircle(center, 10, pen..color = colors.onPrimary);
  }

  @override
  bool shouldRepaint(_FanTrack old) =>
      old.fraction != fraction ||
      old.steps != steps ||
      old.rtl != rtl ||
      old.active != active ||
      old.colors != colors;
}
