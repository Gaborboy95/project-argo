import 'dart:convert';

import 'package:veloce_lua_core/veloce_lua_core.dart';

import 'socket_can_provider.dart';

List<SocketCanConfiguration> parseListenOnlyCanBuses(String? json) {
  final entries = jsonDecode(json ?? '{}');
  if (entries is! Map<String, dynamic> || entries.isEmpty) {
    throw const FormatException('Expected a nonempty SocketCAN bus map.');
  }
  final names = <String>{};
  final indices = <int>{};
  return entries.entries
      .map((entry) {
        if (entry.value
            case {'interface': final String name, 'ifindex': final int index}
            when index > 0 && names.add(name) && indices.add(index)) {
          return SocketCanConfiguration(
            interfaceName: name,
            logicalBus: entry.key,
            requiresListenOnly: true,
            expectedInterfaceIndex: index,
          );
        }
        throw FormatException(
          'Invalid or duplicate SocketCAN interface for ${entry.key}.',
        );
      })
      .toList(growable: false);
}

/// Each Veloce filter names exactly one bus. Frames never cross interfaces.
final class ListenOnlyCanBuses implements CanProvider {
  ListenOnlyCanBuses._(this._byBus);
  final Map<String, CanProvider> _byBus;

  static Future<ListenOnlyCanBuses> open(
    List<SocketCanConfiguration> configurations,
    Future<CanProvider> Function(SocketCanConfiguration) start,
  ) async {
    final result = ListenOnlyCanBuses._({});
    try {
      for (final config in configurations) {
        final provider = await start(config);
        result._byBus[config.logicalBus] = provider;
        if (provider.writesEnabled) {
          throw StateError('Expected a listen-only CAN provider.');
        }
      }
      return result;
    } catch (_) {
      await result.close();
      rethrow;
    }
  }

  @override
  bool get writesEnabled => false;

  @override
  Future<void> send({required String ownerId, required CanFrame frame}) =>
      Future.error(CanWriteDisabledException(pluginId: ownerId));

  @override
  Future<CanSubscription> subscribe({
    required String ownerId,
    required CanFilter filter,
    required CanFrameHandler onFrame,
  }) async {
    final provider = _byBus[filter.bus];
    if (provider == null) {
      throw StateError('Unconfigured CAN bus: ${filter.bus}');
    }
    return provider.subscribe(
      ownerId: ownerId,
      filter: filter,
      onFrame: onFrame,
    );
  }

  @override
  Future<void> removeOwner(String ownerId) async {
    await Future.wait(_byBus.values.map((p) => p.removeOwner(ownerId)));
  }

  @override
  Future<void> close() async {
    await Future.wait(_byBus.values.map((p) => p.close()));
  }
}
