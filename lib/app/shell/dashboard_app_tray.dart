import 'package:material_ui/material_ui.dart';

import '../../core/haptics/haptics.dart';
import '../navigation/app_module.dart';

/// Only drags that originate in the app tray or favorites can edit the dock.
class DashboardAppDrag {
  const DashboardAppDrag(this.id, {this.fromDock = false});
  final String id;
  final bool fromDock;
}

class DashboardAppGlyph extends StatelessWidget {
  const DashboardAppGlyph(this.module, this.size, {super.key});
  final AppModule module;
  final double size;
  @override
  Widget build(BuildContext context) {
    final color = switch (module.id) {
      'calls' => const Color(0xff278356),
      'media' => const Color(0xffac3d53),
      'home' => const Color(0xff306993),
      'parking' => const Color(0xff3051a0),
      'vehicle' => const Color(0xff37586e),
      'camera' => const Color(0xff5d6974),
      'settings' => const Color(0xff454a50),
      _ => Theme.of(context).colorScheme.secondaryContainer,
    };
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(color, Colors.white, .12)!, color],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: .18)),
        borderRadius: BorderRadius.circular(size * .23),
      ),
      child: Icon(
        module.icon,
        size: size * .64,
        color: ThemeData.estimateBrightnessForColor(color) == Brightness.dark
            ? Colors.white
            : Colors.black87,
      ),
    );
  }
}

class DraggableAppIcon extends StatelessWidget {
  const DraggableAppIcon({
    required this.module,
    required this.child,
    required this.onStart,
    this.fromDock = false,
    super.key,
  });
  final AppModule module;
  final Widget child;
  final VoidCallback onStart;
  final bool fromDock;

  @override
  Widget build(BuildContext context) => LongPressDraggable<DashboardAppDrag>(
    data: DashboardAppDrag(module.id, fromDock: fromDock),
    maxSimultaneousDrags: 1,
    onDragStarted: onStart,
    feedback: Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(14),
      child: DashboardAppGlyph(module, 60),
    ),
    childWhenDragging: Opacity(opacity: .35, child: child),
    child: child,
  );
}

class DashboardAppTray extends StatelessWidget {
  const DashboardAppTray({
    super.key,
    required this.modules,
    required this.favorites,
    required this.editing,
    required this.onEdit,
    required this.onClose,
    required this.onOpen,
    required this.onToggleFavorite,
    required this.shortcuts,
    required this.scale,
  });
  final List<AppModule> modules;
  final List<String> favorites;
  final bool editing;
  final double scale;
  final ValueChanged<bool> onEdit;
  final VoidCallback onClose;
  final ValueChanged<String> onOpen, onToggleFavorite;
  final List<Widget> shortcuts;
  static bool canPin(String id) => id != 'home' && id != 'settings';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final columns = (box.maxWidth / (100 * scale)).floor().clamp(2, 7);
        final width = (box.maxWidth - 32) / columns;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outline,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text('Apps', style: theme.textTheme.titleLarge),
                  ),
                  TextButton(
                    onPressed: Haptics.wrap(() => onEdit(!editing)),
                    child: Text(editing ? 'Done' : 'Edit dock'),
                  ),
                  IconButton(
                    tooltip: 'Close apps',
                    onPressed: Haptics.wrap(onClose, Pulse.panel),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              if (editing)
                DragTarget<DashboardAppDrag>(
                  onWillAcceptWithDetails: (d) =>
                      d.data.fromDock && favorites.contains(d.data.id),
                  onAcceptWithDetails: (d) => onToggleFavorite(d.data.id),
                  builder: (context, hovering, _) => Container(
                    key: const ValueKey('unpin-drop-zone'),
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minHeight: 48),
                    decoration: BoxDecoration(
                      color: hovering.isEmpty
                          ? theme.colorScheme.surfaceContainerHighest
                          : theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Drag here to remove from dock',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              Wrap(
                children: [
                  for (final module in modules)
                    SizedBox(width: width, child: _tile(context, module)),
                ],
              ),
              if (shortcuts.isNotEmpty && !editing) ...[
                const Divider(),
                Wrap(spacing: 8, runSpacing: 4, children: shortcuts),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _tile(BuildContext context, AppModule module) {
    final theme = Theme.of(context);
    final pinned = favorites.contains(module.id);
    final editable = canPin(module.id);
    final active = !editing || editable;
    final action = editing
        ? '${pinned ? "Unpin" : "Pin"} ${module.label}'
        : module.label;
    final tile = Semantics(
      button: true,
      enabled: active,
      label: action,
      child: InkWell(
        key: ValueKey('tray-${module.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: active
            ? Haptics.wrap(
                () => editing ? onToggleFavorite(module.id) : onOpen(module.id),
              )
            : null,
        child: Opacity(
          opacity: active ? 1 : .5,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    DashboardAppGlyph(module, 48 * scale),
                    if (editing && editable)
                      Positioned(
                        right: -4,
                        top: -4,
                        child: Material(
                          color: theme.colorScheme.surface,
                          shape: const CircleBorder(),
                          child: Icon(
                            pinned
                                ? Icons.remove_circle
                                : Icons.add_circle_outline,
                            size: 20,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  module.label,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelLarge,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return editable
        ? DraggableAppIcon(
            module: module,
            onStart: () => onEdit(true),
            child: tile,
          )
        : tile;
  }
}
