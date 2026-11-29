import 'package:material_ui/material_ui.dart';

import '../../core/connectivity/connectivity_service.dart';
import '../../core/media/media_session_service.dart';
import '../../core/media/media_state.dart';
import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_types.dart';
import '../shared/argo_components.dart';
import 'widgets/now_playing_panel.dart';

/// Playback lives here; device connections are owned by the Devices hub.
class MediaPage extends StatelessWidget {
  const MediaPage({
    super.key,
    required this.projection,
    this.media,
    this.connectivity,
    this.onDevices,
  });

  final ProjectionService projection;
  final MediaSessionService? media;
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
                    if (_navigation(snapshot) case (
                      final protocol,
                      final guidance,
                    ))
                      _NavigationDirections(protocol, guidance),
                    NowPlayingPanel(
                      media: media,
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

  (ProjectionProtocol, ProjectionNavigation)? _navigation(
    AsyncSnapshot<ProjectionSnapshot> update,
  ) {
    final snapshot = update.data;
    final session = snapshot?.activeSession;
    if (update.connectionState == ConnectionState.done ||
        update.hasError ||
        snapshot?.backendAvailable != true ||
        snapshot?.switchRecovery != null ||
        session == null) {
      return null;
    }
    final guidance = session.metadata?.navigation;
    if (guidance == null ||
        session.state == ProjectionSessionState.connecting ||
        session.state == ProjectionSessionState.failed ||
        session.state == ProjectionSessionState.disconnected) {
      return null;
    }
    return (session.device.protocol, guidance);
  }
}

class _NavigationDirections extends StatelessWidget {
  const _NavigationDirections(this.protocol, this.guidance);
  final ProjectionProtocol protocol;
  final ProjectionNavigation guidance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final meters = guidance.distanceMeters;
    final step = [
      if (meters != null && meters >= 0)
        if (meters < 1000)
          '$meters m'
        else
          '${(meters / 1000).toStringAsFixed(meters % 1000 == 0 ? 0 : 1)} km',
      ?guidance.instruction,
    ];
    final destination = [
      if (guidance.destination case final name?) 'To $name',
      if (guidance.eta case final eta?) 'ETA $eta',
    ];
    if (!guidance.rerouting &&
        step.isEmpty &&
        guidance.road == null &&
        destination.isEmpty) {
      return const SizedBox.shrink();
    }
    return ArgoSection(
      title: switch (protocol) {
        ProjectionProtocol.androidAuto => 'Android Auto navigation',
        ProjectionProtocol.carPlay => 'CarPlay navigation',
      },
      children: [
        if (guidance.rerouting)
          Text('Rerouting…', style: theme.titleMedium)
        else ...[
          if (step.isNotEmpty) Text(step.join(' · '), style: theme.titleMedium),
          if (guidance.road case final road?) Text(road),
          if (destination.isNotEmpty) Text(destination.join(' · ')),
        ],
      ],
    );
  }
}
