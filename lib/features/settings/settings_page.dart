import '../../core/haptics/haptics.dart';
import '../../core/camera/camera_presentation_policy.dart';
import '../../core/camera/camera_service.dart';
import '../setup/setup_assistant.dart';
import '../shared/argo_components.dart';
import '../../core/projection/carplay_settings_service.dart';
import '../../core/projection/projection_service.dart';
import 'carplay_settings_card.dart';
import '../../core/projection/carplay_link_diagnostics.dart';
import 'carplay_link_settings_card.dart';
import '../../core/lifecycle/application_exit_service.dart';
import '../calls/calls_page.dart';
import '../vehicle/vehicle_about.dart';
import 'application_settings_card.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/audio/audio_service.dart';
import '../../core/connectivity/connectivity_service.dart';
import '../../core/connectivity/device_connection_service.dart';
import '../../core/projection/projection_settings_service.dart';
import '../../core/settings/settings_service.dart';
import '../../core/settings/app_setting_keys.dart';
import 'appearance_settings_card.dart';
import 'audio_settings_card.dart';
import 'connectivity_settings_card.dart';
import 'projection_settings_card.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    required this.audio,
    this.devicesRequest = 0,
    this.vehicleModel,
    this.projectionSettings,
    this.settings,
    this.connectivity,
    this.deviceConnections,
    this.carPlayDiagnostics,
    this.carPlaySettings,
    this.projection,
    this.exit,
    this.modelsPage,
    this.camera,
    this.cameraPresentation,
    super.key,
  });
  final int devicesRequest;
  final String? vehicleModel;
  final Widget? modelsPage;
  final CameraService? camera;
  final CameraPresentationService? cameraPresentation;
  final ApplicationExitService? exit;
  final AudioService audio;
  final ProjectionSettingsService? projectionSettings;
  final SettingsService? settings;
  final ConnectivityService? connectivity;
  final DeviceConnectionService? deviceConnections;
  final CarPlayLinkDiagnostics? carPlayDiagnostics;
  final CarPlaySettingsService? carPlaySettings;
  final ProjectionService? projection;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String? selectedSection;
  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.devicesRequest != oldWidget.devicesRequest) {
      selectedSection = 'Devices';
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = <(String, IconData, Widget)>[
      (
        'Sound',
        Icons.volume_up_outlined,
        Column(
          children: [
            AudioSettingsCard(audio: widget.audio, settings: widget.settings),
            if (widget.connectivity != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                child: MicrophoneCard(service: widget.connectivity!),
              ),
          ],
        ),
      ),
      if (widget.connectivity != null || widget.deviceConnections != null)
        (
          'Devices',
          Icons.devices_outlined,
          Column(
            children: [
              if (widget.connectivity != null ||
                  widget.deviceConnections != null)
                ConnectivitySettingsCard(
                  service:
                      widget.connectivity ?? widget.deviceConnections!.backend,
                  deviceConnections: widget.deviceConnections,
                  settings: widget.settings,
                  carPlaySettings: widget.carPlaySettings,
                  projection: widget.projection,
                  onAndroidAutoSettings: () =>
                      setState(() => selectedSection = 'Android Auto'),
                  onCarPlaySettings:
                      widget.carPlaySettings != null ||
                          widget.carPlayDiagnostics != null
                      ? () => setState(() => selectedSection = 'CarPlay')
                      : null,
                ),
            ],
          ),
        ),
      if (widget.projectionSettings != null || widget.connectivity != null)
        (
          'Android Auto',
          Icons.directions_car_outlined,
          Column(
            children: [
              if (widget.connectivity != null)
                ConnectivitySettingsCard(
                  service: widget.connectivity!,
                  settings: widget.settings,
                  mode: ConnectivitySettingsMode.androidAuto,
                ),
              if (widget.projectionSettings != null)
                ProjectionSettingsCard(service: widget.projectionSettings!),
            ],
          ),
        ),
      if (widget.carPlaySettings != null || widget.carPlayDiagnostics != null)
        (
          'CarPlay',
          Icons.phone_iphone,
          Column(
            children: [
              if (widget.carPlaySettings != null)
                CarPlaySettingsCard(
                  service: widget.carPlaySettings!,
                  projection: widget.projection,
                  onDevices:
                      widget.connectivity != null ||
                          widget.deviceConnections != null
                      ? () => setState(() => selectedSection = 'Devices')
                      : null,
                ),
              if (widget.carPlayDiagnostics != null)
                CarPlayLinkSettingsCard(service: widget.carPlayDiagnostics!),
            ],
          ),
        ),
      if (widget.settings != null)
        (
          'Appearance',
          Icons.palette_outlined,
          AppearanceSettingsCard(settings: widget.settings!),
        ),
      if (widget.settings case final settings? when widget.camera != null)
        (
          'Camera',
          Icons.videocam_outlined,
          StreamBuilder<SettingChange>(
            stream: settings.changes,
            builder: (context, _) => SwitchListTile(
              title: const Text('Show rear camera in reverse'),
              subtitle: const Text(
                'Return to the previous view after leaving R.',
              ),
              value: settings.get(AppSettingKeys.showCameraInReverse),
              onChanged: (value) async {
                Haptics.play(value ? Pulse.enable : Pulse.disable);
                try {
                  await settings.set(AppSettingKeys.showCameraInReverse, value);
                } on Object {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Could not save camera settings.'),
                      ),
                    );
                  }
                }
              },
            ),
          ),
        ),
      if (widget.vehicleModel case final model?)
        ('Vehicle', Icons.directions_car_outlined, VehicleAbout(model: model)),
      if (widget.modelsPage != null)
        ('AI & Models', Icons.model_training, widget.modelsPage!),
    ];
    if (widget.settings != null) {
      sections.add((
        'System',
        Icons.settings_suggest_outlined,
        ArgoSection(
          title: 'Setup and diagnostics',
          children: [
            ListTile(
              title: const Text('Setup assistant'),
              subtitle: const Text('Resume or revisit hardware setup'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SetupAssistant(
                    settings: widget.settings!,
                    audio: widget.audio,
                    camera: widget.camera,
                    presentation: widget.cameraPresentation,
                    connectivity: widget.connectivity,
                    deviceConnections: widget.deviceConnections,
                  ),
                ),
              ),
            ),
            const ListTile(
              title: Text('System diagnostics'),
              subtitle: Text(
                'Run argoctl doctor in this desktop session for read-only runtime and service checks.',
              ),
            ),
          ],
        ),
      ));
    }
    if (widget.exit != null) {
      sections.add((
        'Application',
        Icons.power_settings_new,
        ApplicationSettingsCard(exit: widget.exit!),
      ));
    }
    final requestedSection =
        selectedSection ??
        (widget.connectivity != null || widget.deviceConnections != null
            ? 'Devices'
            : widget.carPlaySettings != null
            ? 'CarPlay'
            : 'Sound');
    final index = sections
        .indexWhere((section) => section.$1 == requestedSection)
        .clamp(0, sections.length - 1);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 600 && constraints.maxHeight >= 300;
        final padding = constraints.maxWidth < 600 ? 12.0 : 24.0;
        Widget destination(int i) => Semantics(
          selected: index == i,
          child: Padding(
            padding: EdgeInsets.only(bottom: wide ? 2 : 0, right: wide ? 0 : 8),
            child: Material(
              color: index == i
                  ? colors.secondaryContainer
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: Haptics.wrap(
                  () => setState(() => selectedSection = sections[i].$1),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 13,
                  ),
                  child: Row(
                    mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      Icon(
                        sections[i].$2,
                        size: 26,
                        color: index == i
                            ? colors.onSecondaryContainer
                            : colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 14),
                      Flexible(
                        child: Text(
                          sections[i].$1,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: index == i
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: index == i
                                ? colors.onSecondaryContainer
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        final navigation = wide
            ? SizedBox(
                width: (constraints.maxWidth * .25).clamp(156.0, 220.0),
                child: ListView(
                  key: const PageStorageKey('settings-navigation-scroll'),
                  hitTestBehavior: HitTestBehavior.deferToChild,
                  children: [
                    for (var i = 0; i < sections.length; i++) destination(i),
                  ],
                ),
              )
            : SingleChildScrollView(
                key: const PageStorageKey(
                  'settings-navigation-horizontal-scroll',
                ),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < sections.length; i++) destination(i),
                  ],
                ),
              );
        final content = Material(
          color: colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: .35),
            ),
          ),
          child: Theme(
            data: theme.copyWith(
              // One quiet content surface instead of nested floating cards.
              cardTheme: const CardThemeData(
                elevation: 0,
                margin: EdgeInsets.zero,
                color: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                shape: RoundedRectangleBorder(),
              ),
              listTileTheme: theme.listTileTheme.copyWith(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 6,
                ),
              ),
              inputDecorationTheme: InputDecorationTheme(
                filled: true,
                fillColor: colors.surfaceContainerHighest.withValues(
                  alpha: .55,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 20,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: colors.primary),
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: SheetDragBackground.behind(
                context,
                ListView(
                  hitTestBehavior: HitTestBehavior.deferToChild,
                  key: PageStorageKey((
                    'settings-section-scroll',
                    sections[index].$1,
                  )),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    if (sections[index].$1 == 'Application')
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: sections[index].$3,
                      )
                    else
                      sections[index].$3,
                  ],
                ),
              ),
            ),
          ),
        );
        return SheetDragBackground.behind(
          context,
          Padding(
            padding: EdgeInsets.all(padding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 6, bottom: 10),
                  child: IgnorePointer(
                    child: Text(
                      'Settings',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                if (!wide) ...[navigation, const SizedBox(height: 12)],
                Expanded(
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            navigation,
                            const VerticalDivider(width: 16),
                            Expanded(child: content),
                          ],
                        )
                      : content,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
