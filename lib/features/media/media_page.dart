import 'package:material_ui/material_ui.dart';

import '../../integrations/spotify/spotify_connect_source.dart';

import '../../core/connectivity/connectivity_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';
import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_types.dart';
import '../shared/argo_components.dart';
import '../projection/projection_guidance.dart';
import 'widgets/now_playing_panel.dart';

/// Playback lives here; device connections are owned by the Devices hub.
class MediaPage extends StatelessWidget {
  const MediaPage({
    super.key,
    required this.projection,
    this.media,
    this.spotify,
    this.connectivity,
    this.onDevices,
  });

  final ProjectionService projection;
  final MediaSessionService? media;
  final SpotifyConnectSource? spotify;
  final ConnectivityService? connectivity;
  final VoidCallback? onDevices;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => StreamBuilder<ProjectionSnapshot>(
      key: ObjectKey(projection),
      stream: projection.changes,
      initialData: projection.current,
      builder: (context, snapshot) => SingleChildScrollView(
        key: const ValueKey('media-page-scroll'),
        padding: EdgeInsets.all(
          constraints.maxWidth < 600 || constraints.maxHeight < 440 ? 12 : 24,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(24),
              child: Padding(
                padding: EdgeInsets.all(
                  constraints.maxWidth < 400 || constraints.maxHeight < 440
                      ? 16
                      : 24,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (activeNavigation(
                          snapshot.hasError ||
                                  snapshot.connectionState ==
                                      ConnectionState.done
                              ? null
                              : snapshot.data,
                        )
                        case (final protocol, final guidance))
                      _NavigationDirections(protocol, guidance),
                    NowPlayingPanel(
                      media: media,
                      spotify: spotify,
                      projectionSnapshot: snapshot.data,
                      onDevices: onDevices,
                      prioritizeControls: constraints.maxHeight < 440,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _NavigationDirections extends StatelessWidget {
  const _NavigationDirections(this.protocol, this.guidance);
  final ProjectionProtocol protocol;
  final ProjectionNavigation guidance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final step = navigationStep(guidance);
    final destination = [
      if (guidance.destination case final name?) 'To $name',
      if (guidance.eta case final eta?) 'ETA $eta',
    ];
    return ArgoSection(
      title: switch (protocol) {
        ProjectionProtocol.androidAuto => 'Android Auto navigation',
        ProjectionProtocol.carPlay => 'CarPlay navigation',
      },
      children: [
        if (guidance.rerouting)
          Text('Rerouting…', style: theme.titleMedium)
        else ...[
          if (step.isNotEmpty) Text(step, style: theme.titleMedium),
          if (guidance.road case final road?) Text(road),
          if (guidance.lanes.isNotEmpty) NavigationLanes(guidance.lanes),
          if (destination.isNotEmpty) Text(destination.join(' · ')),
        ],
      ],
    );
  }
}
