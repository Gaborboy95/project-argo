import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../integrations/spotify/spotify_connect_source.dart';

import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';
import '../../features/media/media_artwork.dart';
import '../../features/media/widgets/media_track_gestures.dart';
import '../../features/media/widgets/media_transport_controls.dart';
import '../../features/media/widgets/now_playing_panel.dart';
import 'dashboard_panel.dart';

class DashboardMediaStrip extends StatefulWidget {
  const DashboardMediaStrip({
    super.key,
    required this.media,
    required this.scale,
    this.expanded = false,
    this.dragEnabled = true,
    this.onOpen,
    this.onDismiss,
    this.onDevices,
    this.spotify,
  });
  final MediaSessionService? media;
  final SpotifyConnectSource? spotify;
  final double scale;
  final bool expanded, dragEnabled;
  final VoidCallback? onOpen, onDismiss, onDevices;
  @override
  State<DashboardMediaStrip> createState() => _DashboardMediaStripState();
}

class _DashboardMediaStripState extends State<DashboardMediaStrip> {
  bool _busy = false;
  double _drag = 0;
  Future<void> _command(MediaSourceState source, String command) async {
    final active = widget.media?.current.activeSource;
    if (_busy ||
        active == null ||
        active.id != source.id ||
        active.sessionId != source.sessionId ||
        active.deviceId != source.deviceId ||
        !active.commands.contains(command)) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.media!.command(source.id, command);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Playback command unavailable.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _controls(
    MediaSourceState? source,
    double extent, {
    bool unavailable = false,
  }) => MediaTransportControls(
    source: source,
    busy: _busy || unavailable,
    extent: extent,
    onCommand: (command) => _command(source!, command),
  );

  Widget _titles(MediaDetails? details, double font, String? sourceLabel) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (sourceLabel != null)
            Text(
              sourceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                fontSize: font * .6,
                height: 1.2,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          Text(
            details == null
                ? 'No media selected'
                : details.title?.trim().isNotEmpty == true
                ? details.title!
                : 'Track details unavailable',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: font,
              fontWeight: FontWeight.w600,
              height: 1.1,
            ),
          ),
          if (details?.artist != null)
            Text(
              details!.artist!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: font * .78,
                height: 1.1,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      );

  Widget _track(
    MediaSourceState? source, {
    required double art,
    required double font,
    required bool available,
    bool showSource = false,
  }) {
    final canSkip = source != null && available && !_busy;
    final application = source?.details.application?.trim();
    final sourceLabel = source != null && showSource
        ? (application?.isNotEmpty == true
              ? application
              : mediaKindLabel(source.kind))
        : null;
    return MediaTrackGestures(
      key: ValueKey((source?.id, source?.sessionId, source?.deviceId)),
      onOpen: widget.onOpen,
      onNext: canSkip && source.commands.contains('next')
          ? () => _command(source, 'next')
          : null,
      onPrevious: canSkip && source.commands.contains('previous')
          ? () => _command(source, 'previous')
          : null,
      child: Row(
        children: [
          if (art > 0) ...[
            MediaArtwork(path: source?.details.artworkPath, size: art),
            const SizedBox(width: 12),
          ],
          Expanded(child: _titles(source?.details, font, sourceLabel)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<Object?>(
    stream: widget.media?.changes,
    builder: (context, status) {
      final snapshot = widget.media?.current;
      final source = snapshot?.activeSource;
      if (widget.expanded) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: NowPlayingPanel(
            media: widget.media,
            spotify: widget.spotify,
            scale: widget.scale,
            onClose: widget.onDismiss,
            onDevices: widget.onDevices,
            prioritizeControls: true,
          ),
        );
      }
      final compact = LayoutBuilder(
        builder: (context, c) {
          final textScale = MediaQuery.textScalerOf(context).scale(1);
          final hasTransport =
              mediaPrimaryCommand(source) != null ||
              source?.commands.any((c) => c == 'next' || c == 'previous') ==
                  true;
          if (hasTransport && c.maxWidth < 480 && c.maxHeight >= 76) {
            final metadataHeight = c.maxHeight - 56;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Column(
                children: [
                  Expanded(
                    child: _track(
                      source,
                      art: math.min(48, metadataHeight),
                      font: math.min(
                        22 * widget.scale,
                        metadataHeight / (2.2 * textScale),
                      ),
                      available: !status.hasError,
                    ),
                  ),
                  SizedBox(
                    height: 48,
                    child: Row(
                      children: [
                        Expanded(
                          child: Center(
                            child: _controls(
                              source,
                              48,
                              unavailable: status.hasError,
                            ),
                          ),
                        ),
                        _expandControl(),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }
          final verticalPadding = c.maxHeight >= 80 ? 8.0 : 4.0;
          final height = math.max(0.0, c.maxHeight - 2 * verticalPadding);
          final art = c.maxWidth < 400 && c.maxHeight < 76
              ? 0.0
              : math.min(height, 72 * widget.scale);
          final gap = art > 0 ? 12.0 : 0.0;
          final extent = math.min(
            math.min(height, 64 * widget.scale),
            math.max(0.0, (c.maxWidth - 24 - art - gap - 48 - 48) / 3),
          );
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: verticalPadding,
            ),
            child: Row(
              children: [
                Expanded(
                  child: _track(
                    source,
                    art: art,
                    font: math.min(
                      22 * widget.scale,
                      height / (2.2 * textScale),
                    ),
                    available: !status.hasError,
                    showSource: height >= 2.9 * 22 * widget.scale * textScale,
                  ),
                ),
                if (hasTransport)
                  _controls(source, extent, unavailable: status.hasError),
                _expandControl(),
              ],
            ),
          );
        },
      );
      final duration = source?.details.durationMs;
      final position = source?.details.positionMs;
      final player = Stack(
        fit: StackFit.expand,
        children: [
          compact,
          if (duration != null && duration > 0 && position != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: LinearProgressIndicator(
                  value: (position / duration).clamp(0, 1),
                  minHeight: 2,
                  semanticsLabel:
                      'Playback position ${mediaTime(position)} of ${mediaTime(duration)}',
                ),
              ),
            ),
        ],
      );
      if (!widget.dragEnabled) return player;
      return PanelDragRegion(
        onStart: () => _drag = 0,
        onUpdate: (delta) => _drag += delta,
        onEnd: (velocity) {
          if (_drag < -32 || velocity < -500) widget.onOpen?.call();
        },
        child: player,
      );
    },
  );
  Widget _expandControl() => SizedBox(
    width: 48,
    height: double.infinity,
    child: IconButton(
      tooltip: 'Expand media',
      onPressed: widget.onOpen,
      icon: const Icon(Icons.keyboard_arrow_up),
      iconSize: 32,
      padding: EdgeInsets.zero,
    ),
  );
}
