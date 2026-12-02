import 'package:veloce_lua_core/veloce_lua_core.dart';

import '../../core/diagnostics/diagnostics_service.dart';
import '../../core/settings/app_setting_keys.dart';
import '../../core/settings/settings_service.dart';
import 'vehicle_integration_plugin_authorizer.dart';

/// Accepts absolute preference values from the selected vehicle integration.
PluginEventSubscription bindVehicleSettings({
  required PluginEventBus eventBus,
  required VehicleIntegrationPluginAuthorizer authorizer,
  required SettingsService settings,
  required DiagnosticsService diagnostics,
}) => eventBus.subscribe(
  ownerId: 'argo.vehicle-settings',
  topic: 'argo.host.setting.set.v1',
  handler: (event) async {
    final id = event.sourcePluginId;
    final data = event.data;
    if (data is! Map ||
        data.length != 2 ||
        id == null ||
        !await authorizer.allows(id)) {
      return;
    }
    try {
      switch (data) {
        case {'setting': 'showCameraInReverse', 'value': final bool value}:
          await settings.set(AppSettingKeys.showCameraInReverse, value);
        case {
          'setting': 'androidAutoMapAppearance',
          'value': final String value,
        }:
          await settings.set(AppSettingKeys.androidAutoMapAppearance, value);
      }
    } on Object catch (error, stackTrace) {
      diagnostics.warning(
        'vehicle.settings',
        'Could not apply the requested preference.',
        error: error,
        stackTrace: stackTrace,
      );
    }
  },
);
