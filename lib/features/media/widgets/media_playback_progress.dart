import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/media/media_state.dart';

String mediaTime(int milliseconds) {
  final seconds = math.max(0, milliseconds ~/ 1000);
  final minutes = seconds ~/ 60;
  if (minutes >= 60) {
    return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
  return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
}

class MediaPlaybackProgress extends StatefulWidget {
  const MediaPlaybackProgress({
    required this.details,
    this.compact = false,
    this.clock = DateTime.now,
    super.key,
  });

  final MediaDetails details;
  final bool compact;
  final DateTime Function() clock;

  @override
  State<MediaPlaybackProgress> createState() => _MediaPlaybackProgressState();
}

class _MediaPlaybackProgressState extends State<MediaPlaybackProgress> {
  Timer? _timer;
  bool _visible = false;

  bool get _advancing {
    final d = widget.details;
    return d.playback == MediaPlaybackState.playing &&
        d.positionMs != null &&
        d.positionTimestampMs != null &&
        d.playbackRate.isFinite &&
        d.playbackRate > 0;
  }

  int? get _position {
    final d = widget.details;
    if (d.positionMs == null) return null;
    var position = d.positionMs!;
    if (_advancing) {
      final elapsed =
          widget.clock().millisecondsSinceEpoch - d.positionTimestampMs!;
      position += (math.max(0, elapsed) * d.playbackRate).floor();
    }
    final duration = d.durationMs;
    return math.max(
      0,
      duration != null && duration > 0
          ? math.min(duration, position)
          : position,
    );
  }

  void _updateTimer() {
    final duration = widget.details.durationMs;
    if (_visible &&
        _advancing &&
        (duration == null || duration <= 0 || _position! < duration)) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() {});
        _updateTimer();
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _updateTimer();
  }

  @override
  void didUpdateWidget(MediaPlaybackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final position = _position;
    final duration = widget.details.durationMs;
    final hasDuration = duration != null && duration > 0;
    final bar = hasDuration && position != null
        ? LinearProgressIndicator(
            key: const ValueKey('media-reported-progress'),
            semanticsLabel:
                'Playback position ${mediaTime(position)} of ${mediaTime(duration)}',
            value: (position / duration).clamp(0, 1),
            minHeight: widget.compact ? 2 : 4,
            borderRadius: widget.compact ? null : BorderRadius.circular(2),
          )
        : null;
    if (widget.compact) return bar ?? const SizedBox.shrink();
    if (position == null && !hasDuration) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (bar != null) ...[bar, const SizedBox(height: 8)],
        Row(
          children: [
            Expanded(child: Text(position == null ? '—' : mediaTime(position))),
            if (hasDuration) Text(mediaTime(duration)),
          ],
        ),
      ],
    );
  }
}
