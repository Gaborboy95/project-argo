import 'dart:convert';

import 'package:argo/integrations/veloce/socket_can_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'only accepts the active, up, matching physical listen-only controller',
    () {
      bool check({
        String kind = 'can',
        List<String> flags = const ['UP'],
        List<String> modes = const ['LISTEN-ONLY'],
        int index = 7,
      }) => socketCanLinkIsListenOnly(
        jsonEncode([
          {
            'ifname': 'can0',
            'ifindex': index,
            'flags': flags,
            'linkinfo': {
              'info_kind': kind,
              'info_data': {
                'ctrlmode': modes,
                'ctrlmode_supported': ['LISTEN-ONLY'],
              },
            },
          },
        ]),
        'can0',
        7,
      );
      expect(check(), isTrue);
      expect(check(modes: []), isFalse);
      expect(check(kind: 'vcan'), isFalse);
      expect(check(flags: []), isFalse);
      expect(check(index: 8), isFalse);
      expect(socketCanLinkIsListenOnly('{}', 'can0', 7), isFalse);
    },
  );

  test('SocketCAN stays disabled unless explicitly selected', () {
    expect(SocketCanConfiguration.fromEnvironment(const {}), isNull);
    expect(
      SocketCanConfiguration.fromEnvironment(const {
        'VELOCE_CAN_INPUT': 'auto',
      }),
      isNull,
    );
  });

  test('SocketCAN defaults to can0, comfort, and disabled writes', () {
    final configuration = SocketCanConfiguration.fromEnvironment(const {
      'VELOCE_CAN_INPUT': 'socketcan',
    });

    expect(configuration, isNotNull);
    expect(configuration!.interfaceName, 'can0');
    expect(configuration.logicalBus, 'comfort');
    expect(configuration.writesEnabled, isFalse);
  });

  test('SocketCAN reads explicit environment settings', () {
    final configuration = SocketCanConfiguration.fromEnvironment(const {
      'VELOCE_CAN_INPUT': 'SOCKETCAN',
      'VELOCE_SOCKETCAN_INTERFACE': 'vcan0',
      'VELOCE_CAN_BUS': 'comfort',
      'VELOCE_CAN_WRITE_ENABLED': 'true',
    });

    expect(configuration, isNotNull);
    expect(configuration!.interfaceName, 'vcan0');
    expect(configuration.logicalBus, 'comfort');
    expect(configuration.writesEnabled, isTrue);
  });

  test('SocketCAN rejects an invalid write toggle', () {
    expect(
      () => SocketCanConfiguration.fromEnvironment(const {
        'VELOCE_CAN_INPUT': 'socketcan',
        'VELOCE_CAN_WRITE_ENABLED': 'sometimes',
      }),
      throwsArgumentError,
    );
  });
}
