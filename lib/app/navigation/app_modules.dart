import '../../core/camera/camera_presentation_policy.dart';
import '../../core/projection/carplay_settings_service.dart';
import '../../core/projection/carplay_link_diagnostics.dart';
import '../camera_integration.dart';
import '../../core/camera/camera_service.dart';
import '../../features/camera/camera_page.dart';
import '../../core/lifecycle/application_exit_service.dart';
import '../../features/calls/calls_page.dart';
import '../../core/connectivity/connectivity_service.dart';
import '../../core/connectivity/device_connection_service.dart';
import '../../core/settings/settings_service.dart';
import '../../core/media/media_session_service.dart';

import 'package:material_ui/material_ui.dart';

import '../../integrations/spotify/spotify_connect_source.dart';

import '../../core/power/head_unit_power_service.dart';
import '../../core/audio/audio_service.dart';
import '../../core/projection/projection_service.dart';
import '../../core/projection/projection_settings_service.dart';
import '../../core/projection/projection_presentation_options.dart';
import '../../core/projection/projection_render_test.dart';
import '../../core/vehicle/vehicle_data_service.dart';
import '../../core/vehicle/vehicle_profile.dart';
import '../../features/projection/projection_page.dart';
import '../../features/media/media_page.dart';
import '../../features/parking/parking_page.dart';
import '../../features/settings/settings_page.dart';
import '../../features/vehicle/vehicle_page.dart';
import 'app_module.dart';
import 'dashboard_navigation.dart';
import 'app_module_registry.dart';

void registerBuiltInAppModules(AppModuleRegistry registry) {
  registry
    ..register(
      AppModule(
        id: 'home',
        label: 'Home',
        icon: Icons.home_outlined,
        builder: (context, services) => ProjectionPage(
          onDevices:
              services.contains<DeviceConnectionService>() ||
                  services.contains<ConnectivityService>()
              ? DashboardNavigation.of(context)?.openDevices
              : null,
          projection: services.get<ProjectionService>(),
          geometryDiagnostics:
              services.contains<ProjectionPresentationOptions>() &&
              services.get<ProjectionPresentationOptions>().geometryDiagnostics,
          inputDiagnostics:
              services.contains<ProjectionPresentationOptions>() &&
              services.get<ProjectionPresentationOptions>().inputDiagnostics,
          rendererTest:
              services.contains<ProjectionRenderTest>() &&
              services.get<ProjectionRenderTest>().enabled,
        ),
      ),
    )
    ..register(
      AppModule(
        id: 'vehicle',
        label: 'Vehicle',
        icon: Icons.directions_car_outlined,
        builder: (_, services) => VehiclePage(
          model: services.contains<VehicleProfile>()
              ? services.get<VehicleProfile>().displayName
              : 'Vehicle',
          vehicleData: services.get<VehicleDataService>(),
          power: services.get<HeadUnitPowerService>(),
        ),
      ),
    )
    ..register(
      AppModule(
        id: 'parking',
        label: 'Parking',
        icon: Icons.local_parking_outlined,
        builder: (_, _) => const ParkingPage(),
      ),
    )
    ..register(
      AppModule(
        id: 'media',
        label: 'Media',
        icon: Icons.music_note_outlined,
        builder: (context, services) => MediaPage(
          spotify: services.contains<SpotifyConnectSource>()
              ? services.get<SpotifyConnectSource>()
              : null,
          onDevices: services.contains<DeviceConnectionService>()
              ? DashboardNavigation.of(context)?.openDevices ??
                    () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => registry.modules
                            .firstWhere((module) => module.id == 'settings')
                            .builder(context, services),
                      ),
                    )
              : null,
          connectivity: services.contains<ConnectivityService>()
              ? services.get<ConnectivityService>()
              : null,
          projection: services.get<ProjectionService>(),
          media: services.contains<MediaSessionService>()
              ? services.get<MediaSessionService>()
              : null,
        ),
      ),
    )
    ..register(
      AppModule(
        id: 'settings',
        label: 'Settings',
        icon: Icons.settings_outlined,
        builder: (context, services) => SettingsPage(
          devicesRequest: DashboardNavigation.of(context)?.devicesRequest ?? 0,
          vehicleModel: services.contains<VehicleProfile>()
              ? services.get<VehicleProfile>().displayName
              : null,
          deviceConnections: services.contains<DeviceConnectionService>()
              ? services.get<DeviceConnectionService>()
              : null,
          cameraPresentation: services.contains<CameraPresentationService>()
              ? services.get<CameraPresentationService>()
              : null,
          camera: services.contains<CameraService>()
              ? services.get<CameraService>()
              : null,
          projection: services.get<ProjectionService>(),
          carPlaySettings: services.contains<CarPlaySettingsService>()
              ? services.get<CarPlaySettingsService>()
              : null,
          carPlayDiagnostics: services.contains<CarPlayLinkDiagnostics>()
              ? services.get<CarPlayLinkDiagnostics>()
              : null,
          modelsPage: services.contains<CameraFeatureContribution>()
              ? services.get<CameraFeatureContribution>().settings
              : null,
          exit: services.contains<ApplicationExitService>()
              ? services.get<ApplicationExitService>()
              : null,
          connectivity: services.contains<ConnectivityService>()
              ? services.get<ConnectivityService>()
              : null,
          audio: services.get<AudioService>(),
          settings: services.get<SettingsService>(),
          projectionSettings: services.contains<ProjectionSettingsService>()
              ? services.get<ProjectionSettingsService>()
              : null,
        ),
      ),
    );
  registry.register(
    AppModule(
      id: 'camera',
      label: 'Camera',
      icon: Icons.videocam_outlined,
      builder: (_, services) => services.contains<CameraFeatureContribution>()
          ? services.get<CameraFeatureContribution>().page
          : CameraPage(
              service: services.contains<CameraService>()
                  ? services.get<CameraService>()
                  : null,
            ),
    ),
  );
  registry.register(
    AppModule(
      id: 'calls',
      label: 'Phone',
      icon: Icons.phone_outlined,
      builder: (context, services) => CallsPage(
        recentCallsRequest:
            DashboardNavigation.of(context)?.recentCallsRequest ?? 0,
        service: services.contains<ConnectivityService>()
            ? services.get<ConnectivityService>()
            : null,
      ),
    ),
  );
}
