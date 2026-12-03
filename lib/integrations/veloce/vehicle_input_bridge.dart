import 'package:veloce_lua_core/veloce_lua_core.dart';

import '../../core/diagnostics/diagnostics_service.dart';
import 'vehicle_integration_plugin_authorizer.dart';

enum VehicleInputAction {
  select,
  back,
  up,
  down,
  left,
  right,
  rotary,
  cycleSession,
  openPhone,
  openRecentCalls,
  voice,
  playPause,
  next,
  previous,
}

typedef VehicleInputHandler = Future<void> Function(
  VehicleInputAction action,
  int detents,
);

/// Veloce owns hardware bindings. Deliver only semantic actions from the
/// running integration to the shell that owns presentation at dispatch time.
final class VehicleInputBridge {
  static final _actions = VehicleInputAction.values.asNameMap();

  VehicleInputBridge({
    required PluginEventBus eventBus,
    required VehicleIntegrationPluginAuthorizer authorizer,
    required DiagnosticsService diagnostics,
  }) {
    _subscription = eventBus.subscribe(
      ownerId: 'argo.vehicle-input',
      topic: 'controls.action.v1',
      handler: (event) async {
        final recipient = _handler;
        if (recipient == null) return;
        final id = event.sourcePluginId;
        if (id == null ||
            !await authorizer.allows(id) ||
            !identical(recipient, _handler)) {
          return;
        }
        final data = event.data;
        if (data is! Map || data['action'] is! String) return;
        final action = _actions[data['action']];
        if (action == null) return;
        final detents = action == VehicleInputAction.rotary
            ? data['detents']
            : 0;
        if (detents is! int ||
            detents.abs() > 16 ||
            (action == VehicleInputAction.rotary
                ? detents == 0 || data.length != 2
                : data.length != 1)) {
          return;
        }
        try {
          await recipient(action, detents);
        } on Object catch (error, stackTrace) {
          diagnostics.warning(
            'vehicle.input',
            'Could not deliver ${action.name}.',
            error: error,
            stackTrace: stackTrace,
          );
        }
      },
    );
  }

  late final PluginEventSubscription _subscription;
  VehicleInputHandler? _handler;

  void attach(VehicleInputHandler handler) => _handler = handler;

  void detach(VehicleInputHandler handler) {
    if (_handler == handler) _handler = null;
  }

  Future<void> close() {
    _handler = null;
    return _subscription.cancel();
  }
}
