import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/haptics.dart';
import '../../../core/media/media_state.dart';

/// The icon describes the requested action; playback state is never changed
/// optimistically. Unknown state uses a true toggle only when one is supported.
String? mediaPrimaryCommand(MediaSourceState? source) {
  if (source == null) return null;
  final commands = source.commands;
  final playing = source.details.playback == MediaPlaybackState.playing;
  final known = const {
    MediaPlaybackState.playing,
    MediaPlaybackState.paused,
    MediaPlaybackState.stopped,
  }.contains(source.details.playback);
  if (commands.contains('playPause')) return 'playPause';
  if (playing && commands.contains('pause')) return 'pause';
  if (known && !playing && commands.contains('play')) return 'play';
  for (final toggle in ['toggle']) {
    if (commands.contains(toggle)) return toggle;
  }
  if (commands.contains('play')) return 'play';
  if (commands.contains('pause')) return 'pause';
  return null;
}

class MediaTransportControls extends StatelessWidget {
  const MediaTransportControls({
    super.key,
    required this.source,
    required this.onCommand,
    this.busy = false,
    this.extent = 64,
    this.filledPrimary = false,
    this.showSeek = false,
  });

  final MediaSourceState? source;
  final ValueChanged<String> onCommand;
  final bool busy, filledPrimary, showSeek;
  final double extent;

  @override
  Widget build(BuildContext context) {
    final primary = mediaPrimaryCommand(source);
    final playing = source?.details.playback == MediaPlaybackState.playing;
    final known = const {
      MediaPlaybackState.playing,
      MediaPlaybackState.paused,
      MediaPlaybackState.stopped,
    }.contains(source?.details.playback);
    final primaryIcon = primary == 'pause'
        ? Icons.pause_rounded
        : primary == 'play'
        ? Icons.play_arrow_rounded
        : !known
        ? null
        : playing
        ? Icons.pause_rounded
        : Icons.play_arrow_rounded;
    final commands = source?.commands ?? const <String>[];
    final seek = showSeek && source?.kind == MediaSourceKind.androidAuto;
    final controls = [
      for (final entry in [
        ('previous', Icons.skip_previous_rounded),
        if (seek && commands.contains('rewind'))
          ('rewind', Icons.fast_rewind_rounded),
        (primary, primaryIcon),
        if (seek && commands.contains('fastForward'))
          ('fastForward', Icons.fast_forward_rounded),
        ('next', Icons.skip_next_rounded),
      ])
        SizedBox(
          width: extent,
          height: extent,
          child: entry.$1 != null && commands.contains(entry.$1)
              ? _button(entry.$1!, entry.$2, entry.$1 == primary)
              : null,
        ),
    ];
    return showSeek
        ? Wrap(alignment: WrapAlignment.center, children: controls)
        : Row(mainAxisSize: MainAxisSize.min, children: controls);
  }

  Widget _button(String command, IconData? icon, bool primary) {
    final tooltip = switch (command) {
      'toggle' || 'playPause' => 'Play/pause',
      'fastForward' => 'Fast forward',
      'rewind' => 'Rewind',
      _ => command,
    };
    final child = icon == null
        ? SizedBox(
            width: extent * .64,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.play_arrow_rounded, size: extent * .30),
                Icon(Icons.pause_rounded, size: extent * .30),
              ],
            ),
          )
        : Icon(icon, size: extent * (primary ? .60 : .52));
    return filledPrimary && primary
        ? IconButton.filled(
            tooltip: tooltip,
            onPressed: busy
                ? null
                : Haptics.wrap(() => onCommand(command), Pulse.transport),
            icon: child,
          )
        : IconButton(
            padding: EdgeInsets.zero,
            tooltip: tooltip,
            onPressed: busy
                ? null
                : Haptics.wrap(() => onCommand(command), Pulse.transport),
            icon: child,
          );
  }
}
