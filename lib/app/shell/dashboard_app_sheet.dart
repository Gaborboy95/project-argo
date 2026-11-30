import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'dashboard_panel.dart';
import '../../features/shared/argo_components.dart';

enum _SheetStop { full, split, closed }

/// Local app sheets can be dragged by their handle and opted-in background areas.
class DashboardAppSheet extends StatefulWidget {
  const DashboardAppSheet({
    super.key,
    required this.label,
    required this.splitFraction,
    required this.onClose,
    required this.child,
  }) : assert(splitFraction >= 0 && splitFraction < 1);

  final String label;
  final double splitFraction;
  final VoidCallback onClose;
  final Widget child;

  @override
  State<DashboardAppSheet> createState() => _DashboardAppSheetState();
}

class _DashboardAppSheetState extends State<DashboardAppSheet>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController(
    vsync: this,
    value: widget.splitFraction,
  );
  late _SheetStop _stop = widget.splitFraction > 0
      ? _SheetStop.split
      : _SheetStop.full;
  double? _dragStart;

  @override
  void didUpdateWidget(DashboardAppSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.splitFraction != oldWidget.splitFraction &&
        _stop != _SheetStop.closed) {
      _dragStart = null;
      if (widget.splitFraction == 0) _stop = _SheetStop.full;
      _position.value = _stop == _SheetStop.split ? widget.splitFraction : 0;
    }
  }

  void _settle(_SheetStop target) {
    if (_stop == _SheetStop.closed) return;
    setState(() => _stop = target);
    final position = switch (target) {
      _SheetStop.full => 0.0,
      _SheetStop.split => widget.splitFraction,
      _SheetStop.closed => 1.0,
    };
    _position
        .animateTo(
          position,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        )
        .then((_) {
          if (mounted && target == _SheetStop.closed) widget.onClose();
        });
  }

  void _end(double velocity, double height, {required bool background}) {
    final start = _dragStart;
    _dragStart = null;
    if (start == null) return;
    final travel = (_position.value - start) * height;
    final splitHeight = widget.splitFraction * height;
    final threshold = splitHeight > 0 ? (splitHeight / 2).clamp(24, 64) : 64;
    final direction = velocity.abs() > 600
        ? velocity.sign
        : travel.abs() >= threshold
        ? travel.sign
        : 0;
    if (direction > 0) {
      final returnToSplit =
          !background &&
          _stop == _SheetStop.full &&
          splitHeight > 0 &&
          _position.value * height < splitHeight + 64;
      _settle(returnToSplit ? _SheetStop.split : _SheetStop.closed);
    } else {
      _settle(direction < 0 ? _SheetStop.full : _stop);
    }
  }

  Widget _region(Widget child, {Key? key, bool background = false}) =>
      PanelDragRegion(
        key: key,
        onStart: () {
          if (_stop == _SheetStop.closed) return;
          _position.stop();
          _dragStart = _position.value;
        },
        onUpdate: (delta) {
          final height = context.size?.height ?? 0;
          if (_dragStart != null && height > 0) {
            _position.value += delta / height;
          }
        },
        onEnd: (velocity) =>
            _end(velocity, context.size!.height, background: background),
        onCancel: () {
          if (_dragStart == null) return;
          _dragStart = null;
          _settle(_stop);
        },
        child: child,
      );

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: _position,
        builder: (context, child) {
          final inset = _position.value * box.maxHeight;
          // Below its split position the whole sheet slides away. Its content
          // keeps a usable height, even on the last frame before dismissal.
          final contentTop = math.min(
            inset,
            widget.splitFraction * box.maxHeight,
          );
          return Stack(
            children: [
              Positioned(
                top: inset,
                left: 0,
                right: 0,
                height: box.maxHeight - contentTop,
                child: child!,
              ),
            ],
          );
        },
        child: Material(
          color: colors.surface,
          elevation: 6,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              _region(
                key: ValueKey('app-handle-${widget.label}'),
                SizedBox(
                  height: 48,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (widget.splitFraction > 0)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: IconButton(
                            tooltip: _stop == _SheetStop.split
                                ? 'Expand ${widget.label}'
                                : 'Show split view',
                            onPressed: () => _settle(
                              _stop == _SheetStop.split
                                  ? _SheetStop.full
                                  : _SheetStop.split,
                            ),
                            icon: Icon(
                              _stop == _SheetStop.split
                                  ? Icons.open_in_full
                                  : Icons.close_fullscreen,
                              size: 20,
                            ),
                          ),
                        ),
                      Container(
                        width: 46,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colors.outline,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: IconButton(
                          tooltip: 'Close ${widget.label}',
                          icon: const Icon(Icons.close),
                          onPressed: widget.onClose,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: SheetDragBackground(
                  region: _region(const SizedBox.expand(), background: true),
                  child: widget.child,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
