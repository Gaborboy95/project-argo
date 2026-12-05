import '../core/audio/audio_service.dart';
import 'camera_integration.dart';
import '../core/camera/camera_provider.dart';
import '../core/camera/unavailable_camera_service.dart';

import 'dart:async';

import '../core/camera/camera_service.dart';
import '../core/camera/camera_presentation_policy.dart';
import '../core/camera/native_camera_service.dart';

import 'dart:convert';

import 'climate_composition.dart';
import '../core/lifecycle/managed_application.dart';
import '../core/lifecycle/application_exit_service.dart';
import '../core/connectivity/connectivity_service.dart';
import '../core/connectivity/device_connection_service.dart';
import '../core/media/media_session_service.dart';
import '../core/projection/projection_service.dart';

import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:veloce_lua_core/veloce_lua_core.dart';

import '../core/diagnostics/diagnostics_service.dart';
import '../core/lifecycle/app_lifecycle_coordinator.dart';
import '../core/lifecycle/argo_lifecycle_host.dart';
import '../core/runtime/argo_runtime_mode.dart';
import '../core/settings/app_setting_keys.dart';
import '../core/settings/json_file_settings_store.dart';
import '../core/settings/settings_service.dart';
import '../core/settings/settings_store.dart';
import '../core/services/service_registry.dart';
import '../core/vehicle/vehicle_data_service.dart';
import '../core/vehicle/vehicle_transport_lifecycle.dart';
import '../core/vehicle/integration/vehicle_integration_bundle.dart';
import '../core/vehicle/integration/vehicle_integration_discovery.dart';
import '../core/vehicle/vehicle_profile_registry.dart';
import '../core/vehicle/vehicle_profiles.dart';
import '../integrations/simulation/simulation_scenario.dart';
import '../integrations/simulation/simulation_service.dart';
import '../integrations/veloce/veloce_can_provider_selection.dart';
import '../integrations/veloce/veloce_runtime.dart';
import '../integrations/veloce/vehicle_input_bridge.dart';
import '../integrations/veloce/vehicle_settings_bridge.dart';
import '../integrations/veloce/veloce_vehicle_data_service.dart';
import 'app.dart';
import 'assistant_composition.dart';
import 'audio_composition.dart';
import 'argo_environment.dart';
import 'head_unit_power_composition.dart';
import 'host_power_composition.dart';
import 'navigation/app_module_registry.dart';
import 'navigation/app_modules.dart';
import 'projection_composition.dart';
import 'vehicle_profile_composition.dart';

/// Composes Project Argo and starts its application-owned integrations.
Future<Widget> bootstrapArgoApplication({
  required Map<String, String> processEnvironment,
  DiagnosticsService? diagnosticsService,
  CameraIntegration? cameraIntegration,
}) {
  final diagnostics = diagnosticsService ?? DiagnosticsService();
  final lifecycle = AppLifecycleCoordinator(
    onCleanupFailure: (failure) {
      diagnostics.error(
        'app.lifecycle',
        'Cleanup for "${failure.registrationName}" failed.',
        error: failure.error,
        stackTrace: failure.stackTrace,
      );
    },
  );
  return lifecycle.runStartup(() async {
    void settingsDiagnostics(SettingsDiagnostic diagnostic) {
      _reportSettingsDiagnostic(diagnostics, diagnostic);
    }

    final settings = await SettingsService.load(
      schema: AppSettingKeys.createSchema(),
      store: JsonFileSettingsStore(
        file: ArgoSettingsFile.fromEnvironment(processEnvironment),
        onDiagnostic: settingsDiagnostics,
      ),
      onDiagnostic: settingsDiagnostics,
    );
    lifecycle.registerShutdown(
      name: 'settings',
      phase: AppShutdownPhase.persistState,
      shutdown: settings.close,
    );

    final runtimeMode = ArgoRuntimeMode.fromEnvironment(processEnvironment);
    final integrationRoot = vehicleIntegrationsDirectoryFromEnvironment(
      processEnvironment,
    );
    final integrationDiscovery = integrationRoot == null
        ? const VehicleIntegrationDiscoveryResult.empty()
        : await const VehicleIntegrationDiscovery().discover(integrationRoot);
    for (final failure in integrationDiscovery.failures) {
      diagnostics.warning(
        'vehicle.integration.discovery',
        'Could not load vehicle integration bundle at '
            '"${failure.bundleDirectory.path}".',
        error: failure.error,
        stackTrace: failure.stackTrace,
      );
    }
    final vehicleProfiles = VehicleProfileRegistry();
    registerBuiltInVehicleProfiles(vehicleProfiles);
    final services = ServiceRegistry();
    services.register<ArgoRuntimeMode>(runtimeMode);
    final activeProfile = registerVehicleProfileServices(
      services: services,
      profiles: vehicleProfiles,
      modelName: settings.get(AppSettingKeys.vehicleModel),
      environment: {
        if (settings.get(AppSettingKeys.vehicleProfileId).isNotEmpty)
          'ARGO_VEHICLE_PROFILE': settings.get(AppSettingKeys.vehicleProfileId),
        ...processEnvironment,
      },
      externalIntegrations: integrationDiscovery.bundles,
      discoveryFailures: integrationDiscovery.failures,
    );
    final activeIntegration = _integrationForProfile(
      integrationDiscovery.bundles,
      activeProfile.id,
    );
    diagnostics.info(
      'vehicle.profile',
      'Selected vehicle profile "${activeProfile.id}" '
          '(${activeProfile.displayName}).',
    );
    if (activeIntegration != null) {
      diagnostics.info(
        'vehicle.integration',
        'Selected external vehicle integration '
            '"${activeIntegration.rootDirectory.path}".',
      );
    }
    final scenarioFile = runtimeMode == ArgoRuntimeMode.simulation
        ? _configuredScenarioFile(processEnvironment)
        : null;
    final configuredScenario = scenarioFile == null
        ? null
        : await SimulationScenario.load(scenarioFile);
    if (runtimeMode == ArgoRuntimeMode.simulation) {
      stdout.writeln('[Argo simulation] enabled');
      if (scenarioFile != null) {
        stdout.writeln('[Argo simulation] scenario: ${scenarioFile.path}');
      }
    }

    Map<Object?, Object?> cameraRelease = const {};
    final bundle = processEnvironment['ARGO_WIRELESS_BUNDLE'];
    if (bundle != null && await File('$bundle/argo-release.json').exists()) {
      cameraRelease = jsonDecode(
        await File('$bundle/argo-release.json').readAsString(),
      ) as Map;
    }
    final provider = CameraProvider.resolve(
      configured: processEnvironment['ARGO_CAMERA_BACKEND'],
      release: cameraRelease,
    );
    final CameraService camera;
    switch (provider) {
      case CameraProvider.basic:
        final basic = NativeCameraService(
          settings: settings,
          environment: processEnvironment,
        );
        camera = basic;
        unawaited(basic.initialize());
      case CameraProvider.surround:
        if (cameraIntegration == null) {
          camera = UnavailableCameraService(
            'Surround integration is not included in this edition. Install the surround-enabled frontend or explicitly select basic after stopping surround capture.',
          );
        } else {
          camera = cameraIntegration.create(settings, processEnvironment);
          services.register(
            CameraFeatureContribution(
              page: cameraIntegration.cameraPage(camera),
              settings: cameraIntegration.modelSettings(camera),
            ),
          );
        }
      case CameraProvider.disabled:
        camera = UnavailableCameraService(
          'Camera is disabled in configuration.',
        );
    }
    services.register<CameraService>(camera);
    lifecycle.registerShutdown(
      name: 'camera',
      phase: AppShutdownPhase.stopActivity,
      shutdown: camera.close,
    );

    final veloceConfiguration = VeloceRuntimeConfiguration.fromEnvironment(
      environment: processEnvironment,
      defaultPluginRoot: activeIntegration?.velocePluginDirectory,
    );
    diagnostics.info(
      'veloce.configuration',
      'Resolved Veloce plugin root '
          '"${veloceConfiguration.pluginRoot.path}".',
    );
    final canSelection = await selectVeloceCanProvider(
      requiresListenOnly: activeProfile.requiresListenOnlyCan,
      runtimeMode: runtimeMode,
      environment: processEnvironment,
      onSocketCanError: (error, stackTrace) {
        diagnostics.error(
          'veloce.socketcan',
          'SocketCAN provider reported an error.',
          error: error,
          stackTrace: stackTrace,
        );
      },
      onCanHandlerError: (error, stackTrace, ownerId) {
        diagnostics.error(
          'veloce.can',
          'CAN subscriber "$ownerId" reported an error.',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    final canProviderCleanup = canSelection.provider == null
        ? null
        : lifecycle.registerShutdown(
            name: 'veloce.canProvider',
            shutdown: canSelection.provider!.close,
          );
    final veloceRuntime = await VeloceRuntime.start(
      configuration: veloceConfiguration,
      canProvider: canSelection.provider,
      canProviderDescription: canSelection.description,
    );
    canProviderCleanup?.unregister();
    lifecycle.registerShutdown(
      name: 'veloce.runtime',
      shutdown: veloceRuntime.shutdown,
    );
    _recordPluginStartupDiagnostics(diagnostics, veloceRuntime);
    final vehicleData = VeloceVehicleDataService(veloceRuntime.vehicleDataBus);

    services
      ..register(diagnostics)
      ..register(settings)
      ..register(veloceRuntime)
      ..register<VehicleDataService>(vehicleData)
      ..register<VehicleTransportLifecycle>(canSelection.transportLifecycle);
    if (provider != CameraProvider.disabled) {
      final automatic = CameraPresentationService(
        vehicleData,
        settings: settings,
        policy: CameraPresentationPolicy(
          enabled: processEnvironment['ARGO_CAMERA_AUTOMATIC'] != '0',
          sideViews: processEnvironment['ARGO_CAMERA_INDICATOR_VIEWS'] == '1',
          parkingSpeedMps:
              double.tryParse(
                processEnvironment['ARGO_CAMERA_PARKING_MAX_SPEED_MPS'] ?? '',
              ) ??
              3,
        ),
      );
      if (provider == CameraProvider.surround) {
        cameraIntegration?.attachPresentation(camera, automatic);
      }
      services.register<CameraPresentationService>(automatic);
      lifecycle.registerShutdown(
        name: 'camera.presentation',
        phase: AppShutdownPhase.stopActivity,
        shutdown: automatic.close,
      );
    }
    await registerClimateService(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      integration: activeIntegration,
      simulated: runtimeMode == ArgoRuntimeMode.simulation,
    );
    registerHeadUnitPowerService(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
    );
    await registerHostPowerServices(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      environment: processEnvironment,
      activeVehicleIntegration: activeIntegration,
      transportLifecycle: canSelection.transportLifecycle,
    );
    final vehicleAudio = await registerAudioServices(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      environment: processEnvironment,
      activeVehicleIntegration: activeIntegration,
    );
    await registerAssistantServices(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      environment: processEnvironment,
    );
    await registerProjectionServices(
      services: services,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      environment: processEnvironment,
    );
    final connectivity = services.contains<ConnectivityService>()
        ? services.get<ConnectivityService>()
        : null;
    veloceRuntime.hostState.attach(
      services.get<ProjectionService>(),
      services.get<MediaSessionService>(),
      audio: services.get<AudioService>(),
      connectivity: connectivity,
      settings: settings,
    );
    lifecycle.registerShutdown(
      name: 'veloce.hostState',
      phase: AppShutdownPhase.stopActivity,
      shutdown: veloceRuntime.hostState.close,
    );
    final vehicleSettings = bindVehicleSettings(
      eventBus: veloceRuntime.pluginManager.eventBus,
      authorizer: vehicleAudio.authorizer,
      settings: settings,
      diagnostics: diagnostics,
    );
    lifecycle.registerShutdown(
      name: 'veloce.vehicleSettings',
      phase: AppShutdownPhase.stopActivity,
      shutdown: vehicleSettings.cancel,
    );
    final vehicleInput = VehicleInputBridge(
      eventBus: veloceRuntime.pluginManager.eventBus,
      authorizer: vehicleAudio.authorizer,
      diagnostics: diagnostics,
    );
    services.register(vehicleInput);
    lifecycle.registerShutdown(
      name: 'veloce.vehicleInput',
      phase: AppShutdownPhase.stopActivity,
      shutdown: vehicleInput.close,
    );
    final simulationProvider = canSelection.simulationProvider;
    if (simulationProvider != null) {
      final simulation = SimulationService(
        canProvider: simulationProvider,
        vehicleDataBus: veloceRuntime.vehicleDataBus,
        onPlaybackError: (error, stackTrace) {
          diagnostics.error(
            'simulation.playback',
            'Simulation scenario playback failed.',
            error: error,
            stackTrace: stackTrace,
          );
        },
      );
      lifecycle.registerShutdown(
        name: 'simulation.playback',
        phase: AppShutdownPhase.stopActivity,
        shutdown: simulation.stopScenario,
      );
      services.register(simulation);
      if (configuredScenario != null) {
        await simulation.startScenario(configuredScenario);
      }
    }
    final managed = ManagedApplication(processEnvironment, connectivity);
    final exitService = ApplicationExitService(
      beforeQuit: services.contains<DeviceConnectionService>()
          ? services.get<DeviceConnectionService>().prepareExit
          : null,
      lifecycle: lifecycle,
      exitProcess: () => exit(0),
      connectivity: connectivity,
      onCleanExit: managed.completed,
    );
    services.register(exitService);
    await managed.start(exitService);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => managed.rendered = true,
    );
    lifecycle.registerShutdown(
      name: 'deployment.control',
      shutdown: managed.close,
    );
    final moduleRegistry = AppModuleRegistry();
    registerBuiltInAppModules(moduleRegistry);
    final environment = ArgoEnvironment(
      services: services,
      moduleRegistry: moduleRegistry,
    );

    return ArgoLifecycleHost(
      coordinator: lifecycle,
      child: ArgoApp(environment: environment),
    );
  });
}

VehicleIntegrationBundle? _integrationForProfile(
  Iterable<VehicleIntegrationBundle> integrations,
  String profileId,
) {
  for (final integration in integrations) {
    if (integration.profile.id == profileId) return integration;
  }
  return null;
}

File? _configuredScenarioFile(Map<String, String> environment) {
  final path = environment['ARGO_SIMULATION_SCENARIO']?.trim();
  return path == null || path.isEmpty ? null : File(path).absolute;
}

void _reportSettingsDiagnostic(
  DiagnosticsService diagnostics,
  SettingsDiagnostic diagnostic,
) {
  diagnostics.warning(
    'settings',
    diagnostic.message,
    error: diagnostic.error,
    stackTrace: diagnostic.stackTrace,
  );
  stderr.writeln('[Argo settings] ${diagnostic.message}');
  developer.log(
    diagnostic.message,
    name: 'argo.settings',
    error: diagnostic.error,
    stackTrace: diagnostic.stackTrace,
  );
}

void _recordPluginStartupDiagnostics(
  DiagnosticsService diagnostics,
  VeloceRuntime runtime,
) {
  for (final failure in runtime.initialDiscovery.failures) {
    diagnostics.warning(
      'veloce.plugin.discovery',
      'Could not discover plugin at "${failure.directoryPath}".',
      error: failure.error,
      stackTrace: failure.error.causeStackTrace,
    );
  }
  for (final plugin in runtime.pluginManager.currentPlugins) {
    if (plugin.state != PluginState.failed) continue;
    diagnostics.error(
      'veloce.plugin.${plugin.manifest.id}',
      'Plugin failed to load.',
      error: plugin.latestError,
      stackTrace: plugin.latestError?.causeStackTrace,
    );
  }
}
