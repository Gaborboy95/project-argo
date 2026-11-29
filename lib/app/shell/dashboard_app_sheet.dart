import 'package:material_ui/material_ui.dart';

import 'dashboard_panel.dart';

/// A host app has its own grab handle; a drag on a map or a child control
/// never becomes a shell navigation gesture.
class DashboardAppSheet extends StatefulWidget {
  const DashboardAppSheet({
    super.key,
    required this.label,
    required this.onClose,
    required this.child,
  });
  final String label;
  final VoidCallback onClose;
  final Widget child;
  @override
  State<DashboardAppSheet> createState() => _DashboardAppSheetState();
}

class _DashboardAppSheetState extends State<DashboardAppSheet>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(vsync: this);
  bool _closing = false;

  void _settle(bool dismiss) {
    if (_closing) return;
    final height = context.size?.height ?? 0;
    _closing = dismiss;
    _position
        .animateTo(
          dismiss ? height : 0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          if (mounted && dismiss) widget.onClose();
        });
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ClipRect(
      child: AnimatedBuilder(
        animation: _position,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, _position.value),
          child: child,
        ),
        child: Material(
          color: colors.surface,
          elevation: 6,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              PanelDragRegion(
                key: ValueKey('app-handle-${widget.label}'),
                onStart: () {
                  if (!_closing) _position.stop();
                },
                onUpdate: (delta) {
                  if (!_closing) {
                    _position.value = (_position.value + delta).clamp(
                      0,
                      context.size?.height ?? 0,
                    );
                  }
                },
                onEnd: (velocity) => _settle(
                  velocity > 600 || _position.value > 64 && velocity > -350,
                ),
                onCancel: () => _settle(false),
                child: SizedBox(
                  height: 48,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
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
              Expanded(child: widget.child),
            ],
          ),
        ),
      ),
    );
  }
}
