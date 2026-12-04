import 'package:material_ui/material_ui.dart';

import '../../integrations/spotify/spotify_connect_source.dart';

import '../../core/media/media_session_service.dart';
import 'dashboard_media_strip.dart';
import '../../core/media/media_state.dart';
import '../../features/projection/projection_guidance.dart';
import 'dashboard_panel.dart';

/// One persistent surface: changing its height never changes projection layout.
class DashboardFloatingMedia extends StatefulWidget {
  const DashboardFloatingMedia({
    super.key,
    required this.collapsedHeight,
    required this.expandedHeight,
    required this.open,
    required this.onOpen,
    required this.onClose,
    required this.media,
    required this.scale,
    this.onDevices,
    this.spotify,
    this.guidance,
  });
  final double collapsedHeight, expandedHeight, scale;
  final bool open;
  final VoidCallback onOpen, onClose;
  final VoidCallback? onDevices;
  final ProjectionNavigation? guidance;
  final MediaSessionService? media;
  final SpotifyConnectSource? spotify;
  @override
  State<DashboardFloatingMedia> createState() => _DashboardFloatingMediaState();
}

class _DashboardFloatingMediaState extends State<DashboardFloatingMedia>
    with SingleTickerProviderStateMixin {
  late final _extent = AnimationController(
    vsync: this,
    value: widget.open ? 1 : 0,
  );
  final _scroll = ScrollController();
  bool _dragging = false;
  late double _settled = widget.open ? 1 : 0;
  double get _travel => widget.expandedHeight - widget.collapsedHeight;
  bool get _hasMiddleStop => _travel >= 360;

  void _animate(double stop) {
    _settled = stop;
    _extent.animateTo(
      stop,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (stop == 0 && _scroll.hasClients) _scroll.jumpTo(0);
  }

  void _snap(double stop) {
    _animate(stop);
    if (stop > 0 && !widget.open) {
      widget.onOpen();
    } else if (stop == 0 && widget.open) {
      widget.onClose();
    }
  }

  void _drag(double delta) {
    if (delta > 0 && _scroll.hasClients && _scroll.offset > 0) {
      final consumed = delta.clamp(0.0, _scroll.offset);
      _scroll.jumpTo(_scroll.offset - consumed);
      delta -= consumed;
    }
    if (delta == 0 || _travel <= 0) return;
    final before = _extent.value;
    _extent.value = (before - delta / _travel).clamp(0, 1);
    if (_extent.value > 0 && !widget.open) widget.onOpen();
    if (delta < 0 && _extent.value == 1 && _scroll.hasClients) {
      final consumed = (_extent.value - before) * _travel;
      _scroll.jumpTo(
        (_scroll.offset - delta - consumed).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
      );
    }
  }

  void _release(double velocity) {
    _dragging = false;
    // A drag that only scrolls the expanded player cannot dismiss it.
    if (_extent.value == 1 || _extent.value == 0) {
      _snap(_extent.value);
      return;
    }
    if (velocity.abs() >= 650) {
      _snap(velocity < 0 ? 1 : 0);
      return;
    }
    final stop = _hasMiddleStop
        ? (_extent.value * 2).round() / 2
        : _extent.value.roundToDouble();
    _snap(stop);
  }

  @override
  void didUpdateWidget(covariant DashboardFloatingMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open && !widget.open) {
      _dragging = false;
      _animate(0);
    } else if (!_dragging &&
        widget.open &&
        (_settled == 0 || _settled == .5 && !_hasMiddleStop)) {
      _animate(1);
    }
  }

  @override
  void dispose() {
    _extent.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _extent,
    builder: (context, _) {
      final height = widget.collapsedHeight + _extent.value * _travel;
      final blend = ((_extent.value - .1) / .36).clamp(0.0, 1.0);
      final colors = Theme.of(context).colorScheme;
      return SizedBox(
        key: const ValueKey('floating-media-surface'),
        height: height,
        child: PanelDragRegion(
          onStart: () {
            _dragging = true;
            _extent.stop();
          },
          onUpdate: _drag,
          onEnd: _release,
          onCancel: () {
            if (_dragging) {
              _dragging = false;
              _snap(_settled);
            }
          },
          child: Material(
            elevation: 4,
            color: colors.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: colors.outlineVariant, width: .5),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (blend < 1)
                  Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      height: widget.collapsedHeight,
                      child: IgnorePointer(
                        ignoring: blend >= .5,
                        child: Opacity(
                          opacity: 1 - blend,
                          child: DashboardGuidanceStrip(
                            guidance: widget.guidance,
                            child: DashboardMediaStrip(
                              media: widget.media,
                              scale: widget.scale,
                              onOpen: () => _snap(1),
                              dragEnabled: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (blend > 0)
                  IgnorePointer(
                    ignoring: blend < .5,
                    child: Opacity(
                      opacity: blend,
                      child: SingleChildScrollView(
                        controller: _scroll,
                        physics: const NeverScrollableScrollPhysics(),
                        child: Column(
                          children: [
                            if (widget.guidance case final guidance?)
                              SizedBox(
                                height: 62,
                                child: DashboardNavigationCard(guidance),
                              ),
                            DashboardMediaStrip(
                              media: widget.media,
                              scale: widget.scale,
                              expanded: true,
                              prioritizeControls:
                                  widget.expandedHeight -
                                      (widget.guidance == null ? 0 : 62) <
                                  480,
                              spotify: widget.spotify,
                              onDevices: widget.onDevices,
                              onDismiss: () => _snap(0),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (height >= 62)
                  Positioned(
                    top: 4,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.onSurfaceVariant.withValues(
                              alpha: .45,
                            ),
                            borderRadius: BorderRadius.circular(2),
                          ),
                          child: const SizedBox(width: 34, height: 3),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class DashboardGuidanceStrip extends StatelessWidget {
  const DashboardGuidanceStrip({
    required this.guidance,
    required this.child,
    super.key,
  });
  final ProjectionNavigation? guidance;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final guidance = this.guidance;
    if (guidance == null) return child;
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= 560) {
          return Row(
            children: [
              Expanded(flex: 2, child: DashboardNavigationCard(guidance)),
              Expanded(flex: 3, child: child),
            ],
          );
        }
        return Column(
          children: [
            SizedBox(
              height: box.maxHeight * .4,
              child: DashboardNavigationCard(guidance, singleLine: true),
            ),
            Expanded(child: child),
          ],
        );
      },
    );
  }
}
