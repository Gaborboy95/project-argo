import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/media/media_state.dart';
export '../../core/projection/projection_models.dart' show activeNavigation;

String navigationStep(ProjectionNavigation guidance) {
  final meters = guidance.distanceMeters;
  return [
    if (meters != null && meters >= 0)
      if (meters < 1000)
        '$meters m'
      else
        '${(meters / 1000).toStringAsFixed(meters % 1000 == 0 ? 0 : 1)} km',
    ?guidance.instruction,
  ].join(' · ');
}

class NavigationLanes extends StatelessWidget {
  const NavigationLanes(this.lanes, {super.key});
  final List<ProjectionLane> lanes;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final recommended = [
      for (var index = 0; index < lanes.length; index++)
        if (lanes[index].arrows.any((arrow) => arrow.recommended)) index + 1,
    ];
    return Semantics(
      label: recommended.isEmpty
          ? 'Lane directions'
          : 'Recommended lanes from the left: ${recommended.join(', ')}',
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          textDirection: TextDirection.ltr,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final lane in lanes)
              Container(
                margin: const EdgeInsetsDirectional.only(end: 3),
                height: 21,
                constraints: const BoxConstraints(minWidth: 18),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      width: lane.arrows.any((a) => a.recommended) ? 2 : 1,
                      color: lane.arrows.any((a) => a.recommended)
                          ? colors.primary
                          : colors.outlineVariant,
                    ),
                  ),
                ),
                child: Row(
                  textDirection: TextDirection.ltr,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final arrow in lane.arrows)
                      Transform.rotate(
                        angle: arrow.angle.abs() == 180
                            ? 0
                            : arrow.angle * math.pi / 180,
                        child: Icon(
                          switch (arrow.angle) {
                            -180 => Icons.u_turn_left,
                            180 => Icons.u_turn_right,
                            _ => Icons.arrow_upward,
                          },
                          size: 16,
                          color: arrow.recommended
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Fits inside the existing media safe area without resizing the phone surface.
class DashboardNavigationCard extends StatelessWidget {
  const DashboardNavigationCard(
    this.guidance, {
    super.key,
    this.singleLine = false,
  });
  final ProjectionNavigation guidance;
  final bool singleLine;

  @override
  Widget build(BuildContext context) {
    final step = navigationStep(guidance);
    final title = guidance.rerouting
        ? 'Rerouting…'
        : step.isNotEmpty
        ? step
        : guidance.road ?? guidance.destination ?? '';
    final subtitle = [
      if (guidance.road != title) ?guidance.road,
      if (guidance.eta case final eta?) 'ETA $eta',
    ].join(' · ');
    final lanes = !guidance.rerouting && guidance.lanes.isNotEmpty
        ? NavigationLanes(guidance.lanes)
        : null;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: LayoutBuilder(
          builder: (context, box) {
            final headline = Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            );
            if (singleLine || box.maxHeight < 52) {
              return Row(
                children: [
                  if (title.isNotEmpty) Expanded(child: headline),
                  if (lanes != null)
                    Flexible(child: lanes)
                  else if (!guidance.rerouting && subtitle.isNotEmpty)
                    Flexible(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              );
            }
            return FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: SizedBox(
                width: box.maxWidth,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title.isNotEmpty) headline,
                    if (!guidance.rerouting && subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ?lanes,
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
