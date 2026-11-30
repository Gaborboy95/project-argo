import 'projection_recovery_panel.dart';
import '../shared/status_panel.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/projection/projection_models.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_types.dart';
import 'projection_input_scope.dart';
import 'projection_presentation_scope.dart';
import 'projection_view.dart';

/// The sole native projection surface owner. Offstage removes its layer/input
/// without disposing the native consumer during ordinary host navigation.
class ProjectionPage extends StatelessWidget {
  const ProjectionPage({
    super.key,
    required this.projection,
    this.onDevices,
    this.rendererTest = false,
    this.geometryDiagnostics = false,
    this.inputDiagnostics = false,
  });
  final ProjectionService projection;
  final VoidCallback? onDevices;
  final bool rendererTest, geometryDiagnostics, inputDiagnostics;

  @override
  Widget build(BuildContext context) => StreamBuilder<ProjectionSnapshot>(
    stream: projection.changes,
    builder: (context, _) {
      final snapshot = projection.current;
      final session = selectedProjectionSession(snapshot);
      final stream = mainProjectionStream(session);
      final presentation = ProjectionPresentationScope.of(context);
      final owns = ProjectionInputScope.activeOf(context);
      final usable =
          owns &&
          (rendererTest ||
              (projectionVideoUsable(session) &&
                  presentation?.waiting != true));
      return ColoredBox(
        color: usable ? Colors.black : Theme.of(context).colorScheme.surface,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: !usable,
              child: rendererTest
                  ? ProjectionView.rendererTest(
                      key: const ValueKey('renderer-test'),
                      geometryDiagnostics: geometryDiagnostics,
                    )
                  : stream == null
                  ? const SizedBox.expand()
                  : ProjectionView(
                      key: ValueKey((session!.id, stream.id)),
                      service: projection,
                      sessionId: session.id,
                      stream: stream,
                      inputEnabled: usable,
                      geometryDiagnostics: geometryDiagnostics,
                      inputDiagnostics: inputDiagnostics,
                    ),
            ),
            if (snapshot.audioFailure case final failure?)
              Positioned(
                top: 12,
                left: 24,
                right: 24,
                child: IgnorePointer(
                  child: Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(failure.message, textAlign: TextAlign.center),
                    ),
                  ),
                ),
              ),
            if (!usable)
              Positioned.fill(
                bottom: presentation?.bottomOverlayHeight ?? 0,
                child: _ProjectionStandby(
                  projection: projection,
                  snapshot: snapshot,
                  session: session,
                  error: presentation?.error,
                  onDevices: onDevices,
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _ProjectionStandby extends StatelessWidget {
  const _ProjectionStandby({
    required this.projection,
    required this.snapshot,
    required this.session,
    required this.error,
    required this.onDevices,
  });
  final ProjectionService projection;
  final ProjectionSnapshot snapshot;
  final ProjectionSession? session;
  final String? error;
  final VoidCallback? onDevices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final failure = snapshot.failure;
    final recovery = snapshot.switchRecovery;
    final status =
        error ??
        snapshot.failureMessage ??
        projectionConnectionStatus(
          snapshot,
          session ?? snapshot.sessions.firstOrNull,
        );
    final showCar =
        recovery == null &&
        failure == null &&
        error == null &&
        snapshot.failureMessage == null &&
        session == null;
    return LayoutBuilder(
      builder: (context, bounds) {
        final sideBySide =
            showCar &&
            bounds.maxWidth >= 640 &&
            bounds.maxWidth > bounds.maxHeight * 1.25;
        final showArt = showCar && bounds.maxHeight >= (sideBySide ? 170 : 280);
        final phone = session?.device.displayName;
        final details = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: sideBySide
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            if (recovery != null)
              ProjectionRecoveryPanel(service: projection, decision: recovery),
            if (failure != null)
              ArgoStatusPanel(
                status: ArgoStatus.failed,
                summary: failure.summary,
                failure: failure,
              ),
            if (phone != null && phone.isNotEmpty) ...[
              Text(
                phone,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
            ],
            if (status != failure?.summary)
              Text(
                status,
                textAlign: sideBySide ? TextAlign.start : TextAlign.center,
                style:
                    (showCar
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.titleMedium)
                        ?.copyWith(fontWeight: FontWeight.w600),
              ),
            if (onDevices != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                key: const ValueKey('home-open-devices'),
                onPressed: onDevices,
                icon: const Icon(Icons.devices_outlined, size: 20),
                label: const Text('Devices'),
              ),
            ],
          ],
        );
        final art = Image.asset(
          'assets/dashboard/sedan.webp',
          excludeFromSemantics: true,
          fit: BoxFit.contain,
          height: (bounds.maxHeight * .46).clamp(80.0, 275.0),
          width: 490,
        );
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (bounds.maxHeight - 48).clamp(0, double.infinity),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: sideBySide && showArt
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Spacer(),
                          Expanded(flex: 6, child: details),
                          const SizedBox(width: 18),
                          Expanded(flex: 9, child: art),
                          const Spacer(),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showArt) ...[art, const SizedBox(height: 24)],
                          details,
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

ProjectionSession? selectedProjectionSession(ProjectionSnapshot snapshot) {
  bool live(ProjectionSession s) =>
      s.state != ProjectionSessionState.failed &&
      s.state != ProjectionSessionState.disconnected;
  final active = snapshot.activeSession;
  if (active != null && live(active)) return active;
  return snapshot.sessions.where(live).firstOrNull;
}

ProjectionVideoStream? mainProjectionStream(ProjectionSession? session) =>
    session?.videoStreams
        .where((s) => s.role == ProjectionVideoRole.main)
        .firstOrNull;

bool projectionVideoUsable(ProjectionSession? session) {
  final stream = mainProjectionStream(session);
  return session?.state == ProjectionSessionState.streaming &&
      stream != null &&
      stream.visible &&
      stream.focused;
}

String projectionConnectionStatus(
  ProjectionSnapshot snapshot,
  ProjectionSession? session,
) => switch (session?.state) {
  ProjectionSessionState.connecting => 'Connecting…',
  ProjectionSessionState.ready => 'Connected — waiting for video…',
  ProjectionSessionState.streaming => 'Waiting for projection video…',
  ProjectionSessionState.suspended =>
    'Projection suspended — select Home to resume',
  ProjectionSessionState.failed =>
    session?.failureMessage ?? 'Projection failed',
  ProjectionSessionState.disconnected => 'Device disconnected',
  null when !snapshot.backendAvailable => 'Projection is disabled',
  null when snapshot.devices.isEmpty => 'Connect Android Auto or CarPlay',
  null => 'Device discovered — waiting for connection…',
};
