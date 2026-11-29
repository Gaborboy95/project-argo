import '../../core/camera/camera_service.dart';
import '../../core/climate/climate_service.dart';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/audio/audio_service.dart';
import '../navigation/app_module.dart';
import '../../core/settings/app_setting_keys.dart';
import 'dashboard_app_tray.dart';
import 'dashboard_volume.dart';
import 'dashboard_temperature.dart';

class DashboardDock extends StatelessWidget {
  const DashboardDock({
    super.key,
    required this.scale,
    required this.home,
    required this.mediaVisible,
    required this.onHome,
    required this.onMedia,
    required this.onApps,
    required this.onSettings,
    required this.onClimate,
    this.climate,
    this.camera,
    required this.favorites,
    required this.recent,
    required this.editing,
    required this.activeModule,
    required this.onOpenApp,
    required this.onEdit,
    required this.onPin,
    required this.onRemove,
    required this.onOpenTray,
    required this.audio,
    required this.onVolume,
  });
  final double scale;
  final CameraService? camera;
  final List<AppModule> favorites, recent;
  final bool editing;
  final String activeModule;
  final ValueChanged<String> onOpenApp, onRemove;
  final VoidCallback onEdit, onOpenTray;
  final void Function(String id, String? at) onPin;
  final ClimateService? climate;
  final bool home, mediaVisible;
  final VoidCallback onHome, onMedia, onApps, onSettings;
  final ValueChanged<String> onClimate;
  final AudioService? audio;
  final ValueChanged<double?> onVolume;
  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    child: LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 740 * scale && c.maxHeight >= 128) {
          return Column(
            key: const ValueKey('compact-dashboard-dock'),
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: _temperature('Left', 'front_left', compact: true),
                    ),
                    SizedBox(width: 80 * scale, child: _volume()),
                    Expanded(
                      child: _temperature(
                        'Right',
                        'front_right',
                        compact: true,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 60,
                child: Row(
                  children: [
                    Expanded(
                      child: _button(
                        'Settings',
                        Icons.directions_car_outlined,
                        onSettings,
                      ),
                    ),
                    Expanded(flex: 4, child: _navigation()),
                  ],
                ),
              ),
            ],
          );
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: math.max(c.maxWidth, 740 * scale),
            height: c.maxHeight,
            child: Row(
              children: [
                SizedBox(width: 20 * scale),
                _button('Settings', Icons.directions_car_outlined, onSettings),
                Expanded(child: _temperature('Left', 'front_left')),
                const VerticalDivider(width: 1, indent: 22, endIndent: 22),
                SizedBox(width: 320 * scale, child: _navigation()),
                const VerticalDivider(width: 1, indent: 22, endIndent: 22),
                Expanded(child: _temperature('Right', 'front_right')),
                SizedBox(
                  width: 80 * scale,
                  height: double.infinity,
                  child: _volume(),
                ),
                SizedBox(width: 20 * scale),
              ],
            ),
          ),
        );
      },
    ),
  );
  Widget _volume() =>
      DashboardVolume(audio: audio, scale: scale * 1.25, onIndicator: onVolume);
  Widget _navigation() => LayoutBuilder(
    builder: (context, constraints) {
      final colors = Theme.of(context).colorScheme;
      final room = constraints.maxWidth;
      final recents = recent
          .take(room >= (favorites.length + 5) * 48 ? 2 : 1)
          .toList();
      final add = editing && favorites.length < AppSettingKeys.maxDockFavorites;
      final slots = 3 + favorites.length + (add ? 1 : 0) + recents.length;
      final extent = ((room - (recents.isEmpty ? 0 : 8)) / slots).clamp(
        48.0,
        80 * scale,
      );
      Widget slot(Widget child) =>
          SizedBox(width: extent, height: double.infinity, child: child);
      Widget target(String? at, Widget child) => DragTarget<DashboardAppDrag>(
        key: ValueKey('dock-drop-${at ?? "end"}'),
        onWillAcceptWithDetails: (d) =>
            d.data.id != at &&
            (at != null ||
                favorites.length < AppSettingKeys.maxDockFavorites ||
                favorites.any((m) => m.id == d.data.id)),
        onAcceptWithDetails: (d) => onPin(d.data.id, at),
        builder: (context, hovering, _) => DecoratedBox(
          decoration: BoxDecoration(
            color: hovering.isNotEmpty
                ? colors.secondaryContainer
                : Colors.transparent,
            border: editing ? Border.all(color: colors.outlineVariant) : null,
            borderRadius: BorderRadius.circular(10),
          ),
          child: child,
        ),
      );
      Widget shortcut(AppModule m, {required bool favorite}) {
        final removing = editing && favorite;
        Widget button(bool available) => Tooltip(
          triggerMode: TooltipTriggerMode.manual,
          message: removing
              ? 'Remove ${m.label} from dock'
              : (m.id == 'camera' ? 'Camera' : m.label),
          child: IconButton(
            key: ValueKey('${favorite ? 'favorite' : 'recent'}-${m.id}'),
            isSelected: activeModule == m.id,
            onPressed: removing
                ? () => onRemove(m.id)
                : available
                ? () => onOpenApp(m.id)
                : null,
            icon: Opacity(
              opacity: available || removing ? 1 : .45,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  DashboardAppGlyph(m, math.min(extent - 16, 38 * scale)),
                  if (removing)
                    const Positioned(
                      top: -5,
                      right: -5,
                      child: Material(
                        shape: CircleBorder(),
                        child: Icon(Icons.close, size: 16),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
        final child = m.id == 'camera'
            ? StreamBuilder<CameraSnapshot>(
                stream: camera?.changes,
                initialData: camera?.current,
                builder: (_, snapshot) =>
                    button(snapshot.data?.rearUsable == true),
              )
            : button(true);
        return slot(
          favorite
              ? target(
                  m.id,
                  DraggableAppIcon(
                    module: m,
                    fromDock: true,
                    onStart: onEdit,
                    child: child,
                  ),
                )
              : child,
        );
      }

      final launcher = slot(
        _DockLauncher(onTap: onApps, onOpen: onOpenTray, scale: scale),
      );
      return Row(
        children: [
          slot(_button('Home', Icons.home_outlined, onHome, selected: home)),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  slot(
                    _button(
                      'Media strip',
                      Icons.music_note_outlined,
                      onMedia,
                      selected: mediaVisible,
                    ),
                  ),
                  for (final m in favorites) shortcut(m, favorite: true),
                  if (add)
                    slot(
                      target(
                        null,
                        const Tooltip(
                          message: 'Add favorite',
                          child: Icon(Icons.add),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          launcher,
          if (recents.isNotEmpty &&
              room >= (3 + recents.length + 1) * 48 + 8) ...[
            const VerticalDivider(width: 8, indent: 16, endIndent: 16),
            for (final m in recents) shortcut(m, favorite: false),
          ],
        ],
      );
    },
  );
  Widget _temperature(String side, String zone, {bool compact = false}) =>
      ClimateTemperatureControl(
        service: climate,
        zone: zone,
        side: side,
        scale: scale,
        compact: compact,
        onTap: () => onClimate(side),
      );
  Widget _button(
    String label,
    IconData icon,
    VoidCallback? tap, {
    bool selected = false,
  }) => SizedBox(
    width: 80 * scale,
    height: double.infinity,
    child: LayoutBuilder(
      builder: (context, c) => IconButton(
        tooltip: label,
        isSelected: selected,
        onPressed: tap,
        icon: Icon(
          icon,
          size: math.min(36 * scale, math.min(c.maxWidth, c.maxHeight) * .65),
        ),
      ),
    ),
  );
}

class _DockLauncher extends StatefulWidget {
  const _DockLauncher({
    required this.onTap,
    required this.onOpen,
    required this.scale,
  });
  final VoidCallback onTap, onOpen;
  final double scale;
  @override
  State<_DockLauncher> createState() => _DockLauncherState();
}

class _DockLauncherState extends State<_DockLauncher> {
  double distance = 0;
  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onVerticalDragStart: (_) => distance = 0,
    onVerticalDragUpdate: (d) => distance += d.delta.dy,
    onVerticalDragEnd: (d) {
      if (distance < -24 || (d.primaryVelocity ?? 0) < -450) widget.onOpen();
    },
    child: IconButton(
      tooltip: 'Apps',
      onPressed: widget.onTap,
      icon: Icon(Icons.apps_rounded, size: 32 * widget.scale),
    ),
  );
}
