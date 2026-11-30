import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// A horizontal swipe on the artwork or title skips one track. Transport
/// buttons remain the keyboard and screen-reader alternative.
class MediaTrackGestures extends StatefulWidget {
  const MediaTrackGestures({
    super.key,
    required this.child,
    this.onOpen,
    this.onNext,
    this.onPrevious,
  });

  final Widget child;
  final VoidCallback? onOpen, onNext, onPrevious;

  @override
  State<MediaTrackGestures> createState() => _MediaTrackGesturesState();
}

class _MediaTrackGesturesState extends State<MediaTrackGestures> {
  double _distance = 0;
  bool get _canSwipe => widget.onNext != null || widget.onPrevious != null;
  VoidCallback? get _skipTrack =>
      _distance < 0 ? widget.onNext : widget.onPrevious;

  @override
  void didUpdateWidget(covariant MediaTrackGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canSwipe) _distance = 0;
  }

  void _reset() {
    if (_distance != 0) setState(() => _distance = 0);
  }

  void _finish(DragEndDetails event) {
    final velocity = event.primaryVelocity ?? 0;
    final flick =
        _distance.abs() >= 24 &&
        velocity.abs() >= 600 &&
        velocity.sign == _distance.sign;
    final skip = _distance.abs() >= 48 || flick;
    final action = _skipTrack;
    _reset();
    if (skip) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final offset = _skipTrack == null || MediaQuery.disableAnimationsOf(context)
        ? 0.0
        : (_distance * .2).clamp(-18.0, 18.0);
    return Listener(
      // Flutter can deliver onEnd for an accepted drag whose pointer was canceled.
      onPointerCancel: (_) => _reset(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onTap: widget.onOpen,
        onHorizontalDragUpdate: _canSwipe
            ? (event) => setState(() => _distance += event.delta.dx)
            : null,
        onHorizontalDragCancel: _canSwipe ? _reset : null,
        onHorizontalDragEnd: _canSwipe ? _finish : null,
        child: ClipRect(
          child: Transform.translate(
            offset: Offset(offset, 0),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
