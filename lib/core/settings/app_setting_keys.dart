import 'setting_key.dart';
import 'settings_schema.dart';

abstract final class AppSettingKeys {
  static String _cameraIdentity(Object? value) {
    if (value is String &&
        value.length <= 512 &&
        (value.isEmpty ||
            RegExp(r'^(by-id:|by-path:|sysfs:)[^\r\n\x00]+$')
                .hasMatch(value))) {
      return value;
    }
    throw const FormatException('Expected stable camera identity');
  }

  static final vehicleModel = _vehicleText('vehicle.model');
  static final vehicleProfileId = _vehicleText('vehicle.profile');

  static SettingKey<String> _vehicleText(String id) => SettingKey<String>(
    id: id,
    defaultValue: '',
    serialize: (value) => value,
    deserialize: (value) {
      if (value is String &&
          value.trim().length <= 128 &&
          !value.contains(RegExp(r'[\x00-\x1f]'))) {
        return value.trim();
      }
      throw const FormatException(
        'Expected a short vehicle identifier or name',
      );
    },
  );

  static final setupStep = SettingKey<int>(
    id: 'setup.assistant.step',
    defaultValue: 0,
    serialize: (value) => value,
    deserialize: _boundedInt('setup.assistant.step', 0, 9),
  );

  static final cameraConfiguration = SettingKey<String>(
    id: 'camera.rear.configuration',
    defaultValue: '{}',
    serialize: (value) => value,
    deserialize: (value) {
      if (value is! String || value.length > 4096) {
        throw const FormatException('Invalid camera configuration');
      }
      return value;
    },
  );

  static final cameraRear = SettingKey<String>(
    id: 'camera.rear',
    defaultValue: '',
    serialize: _cameraIdentity,
    deserialize: _cameraIdentity,
  );

  static final showCameraInReverse = SettingKey<bool>(
    id: 'camera.showInReverse',
    defaultValue: true,
    serialize: (value) => value,
    deserialize: (value) {
      if (value is bool) return value;
      throw const FormatException('Expected a boolean.');
    },
  );

  static SettingKey<String> _connectivityReference(String name) =>
      SettingKey<String>(
        id: 'connectivity.$name',
        defaultValue: '',
        serialize: (v) => v,
        deserialize: (v) {
          if (v is String && v.length <= 256) return v;
          throw const FormatException('Invalid connectivity reference');
        },
      );
  static final connectivityAdapter = _connectivityReference('bluetoothAdapter');
  static final connectivityInterface = _connectivityReference(
    'projectionInterface',
  );
  static final microphoneInput = _connectivityReference('microphoneInput');
  static final autoConnectPhone = SettingKey<bool>(
    id: 'connectivity.autoConnectPhone',
    defaultValue: true,
    serialize: (v) => v,
    deserialize: (v) {
      if (v is bool) return v;
      throw const FormatException('Expected boolean');
    },
  );
  static final showAllBluetoothDevices = SettingKey<bool>(
    id: 'connectivity.showAllBluetoothDevices',
    defaultValue: false,
    serialize: (v) => v,
    deserialize: (v) {
      if (v is bool) return v;
      throw const FormatException('Expected boolean');
    },
  );
  static final connectivityPhone = _connectivityReference('projectionPhone');
  static final selectedDevice = _connectivityReference('selectedDevice');
  static final deviceInventory = SettingKey<String>(
    id: 'connectivity.deviceInventory',
    defaultValue: '[]',
    serialize: (value) => value,
    deserialize: (value) {
      if (value is String && value.length <= 65536) return value;
      throw const FormatException('Invalid remembered device inventory');
    },
  );
  static final connectivityBand = SettingKey<String>(
    id: 'connectivity.projectionBand',
    defaultValue: '5ghz',
    serialize: _serializeString,
    deserialize: (value) {
      if (value == '2.4ghz' || value == '5ghz') return value as String;
      throw const FormatException('Expected 2.4ghz or 5ghz.');
    },
  );
  static final appearanceControlSize = SettingKey<double>(
    id: 'appearance.controlSize',
    defaultValue: 1.0,
    serialize: _serializeDouble,
    deserialize: (value) {
      if (value is num && [1.0, 1.15, 1.3].contains(value.toDouble())) {
        return value.toDouble();
      }
      throw const FormatException('Expected control size 1.0, 1.15 or 1.3.');
    },
  );

  static final androidAutoMapAppearance = SettingKey<String>(
    id: 'projection.androidAuto.mapAppearance',
    defaultValue: 'vehicle',
    serialize: _serializeString,
    deserialize: (value) {
      if (value is String &&
          const {'vehicle', 'phone', 'day', 'night'}.contains(value)) {
        return value;
      }
      throw const FormatException('Unknown Android Auto map appearance.');
    },
  );

  static final appearanceThemeMode = SettingKey<String>(
    id: 'appearance.themeMode',
    defaultValue: 'dark',
    serialize: _serializeString,
    deserialize: (value) {
      if (value == 'light' || value == 'dark' || value == 'system') {
        return value as String;
      }
      throw const FormatException('Expected light, dark or system.');
    },
  );

  /// Opaque seed colour serialized as a six-digit RGB hex string.
  static final appearanceSeedColor = SettingKey<String>(
    id: 'appearance.seedColor',
    defaultValue: '#005AC1',
    serialize: _serializeString,
    deserialize: (value) {
      if (value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
        return value.toUpperCase();
      }
      throw const FormatException('Expected an opaque #RRGGBB colour.');
    },
  );

  static const maxDockFavorites = 3;
  static final dockFavorites = _moduleList('app.navigation.favorites', const [
    'camera',
    'calls',
  ], maxDockFavorites);
  static final recentModules = _moduleList(
    'app.navigation.recents',
    const [],
    6,
  );

  static SettingKey<List<String>> _moduleList(
    String id,
    List<String> defaults,
    int limit,
  ) => SettingKey<List<String>>(
    id: id,
    defaultValue: defaults,
    serialize: (ids) => ids,
    deserialize: (value) {
      if (value is! List || value.length > limit) throw FormatException(id);
      final ids = <String>{};
      for (final item in value) {
        if (item is! String ||
            !RegExp(r'^[a-z][a-z0-9._-]{0,127}$').hasMatch(item) ||
            !ids.add(item)) {
          throw FormatException(id);
        }
      }
      return List.unmodifiable(ids);
    },
  );

  static final lastModule = SettingKey<String>(
    id: 'app.navigation.lastModule',
    defaultValue: 'home',
    serialize: _serializeString,
    deserialize: _deserializeString,
  );

  static final audioMasterVolume = SettingKey<double>(
    id: 'audio.master.volume',
    defaultValue: 0.5,
    serialize: _serializeDouble,
    deserialize: _unitDouble('audio.master.volume'),
  );

  static final audioStartupMaxVolume = SettingKey<double>(
    id: 'audio.startup.maxVolume',
    defaultValue: .30,
    serialize: _serializeDouble,
    deserialize: _unitDouble('audio.startup.maxVolume'),
  );

  static final spotifyResumeOnStartup = SettingKey<bool>(
    id: 'spotify.resumeOnStartup',
    defaultValue: false,
    serialize: (value) => value,
    deserialize: (value) {
      if (value is bool) return value;
      throw const FormatException('Expected a boolean.');
    },
  );

  static final audioMuted = SettingKey<bool>(
    id: 'audio.master.muted',
    defaultValue: false,
    serialize: (value) => value,
    deserialize: (value) {
      if (value is bool) return value;
      throw const FormatException('Expected a boolean.');
    },
  );

  static final audioBalance = SettingKey<double>(
    id: 'audio.output.balance',
    defaultValue: 0,
    serialize: _serializeDouble,
    deserialize: _signedUnitDouble('audio.output.balance'),
  );

  static final audioFader = SettingKey<double>(
    id: 'audio.output.fader',
    defaultValue: 0,
    serialize: _serializeDouble,
    deserialize: _signedUnitDouble('audio.output.fader'),
  );

  static final audioBassDb = _eqKey('audio.equalizer.bassDb');
  static final audioMidDb = _eqKey('audio.equalizer.midDb');
  static final audioTrebleDb = _eqKey('audio.equalizer.trebleDb');
  static final audioPreferredOutput = SettingKey<String>(
    id: 'audio.output.preferred',
    defaultValue: '',
    serialize: _serializeString,
    deserialize: (value) {
      if (value is String) return value;
      throw const FormatException('Expected a string.');
    },
  );

  static final projectionDisplayWidth = SettingKey<int>(
    id: 'projection.display.width',
    defaultValue: 1280,
    serialize: (value) => value,
    deserialize: _boundedInt('projection.display.width', 640, 3840),
  );
  static final projectionDisplayHeight = SettingKey<int>(
    id: 'projection.display.height',
    defaultValue: 720,
    serialize: (value) => value,
    deserialize: _boundedInt('projection.display.height', 360, 2160),
  );
  static final projectionDisplayDpi = SettingKey<int>(
    id: 'projection.display.dpi',
    defaultValue: 160,
    serialize: (value) => value,
    deserialize: _boundedInt('projection.display.dpi', 80, 640),
  );
  static final projectionFramesPerSecond = SettingKey<int>(
    id: 'projection.display.framesPerSecond',
    defaultValue: 30,
    serialize: (value) => value,
    deserialize: (value) {
      if (value == 30 || value == 60) return value as int;
      throw const FormatException('Projection FPS must be 30 or 60.');
    },
  );
  static final projectionDriverSide = SettingKey<String>(
    id: 'projection.display.driverSide',
    defaultValue: 'left',
    serialize: _serializeString,
    deserialize: (value) {
      if (value == 'left' || value == 'right') return value as String;
      throw const FormatException(
        'Projection driver side must be left or right.',
      );
    },
  );
  static final projectionViewInsetLeft = _projectionViewInsetKey('left');
  static final projectionViewInsetTop = _projectionViewInsetKey('top');
  static final projectionViewInsetRight = _projectionViewInsetKey('right');
  static final projectionViewInsetBottom = _projectionViewInsetKey('bottom');
  static SettingKey<int> _projectionViewInsetKey(String edge) =>
      SettingKey<int>(
        id: 'projection.display.viewInset.$edge',
        defaultValue: 0,
        serialize: (v) => v,
        deserialize: _boundedInt('viewInset.$edge', 0, 1000),
      );
  static final projectionSafeInsetLeft = _projectionInsetKey('left');
  static final projectionSafeInsetTop = _projectionInsetKey('top');
  static final projectionSafeInsetRight = _projectionInsetKey('right');
  static final projectionSafeInsetBottom = _projectionInsetKey('bottom');

  static SettingsSchema createSchema() => SettingsSchema()
    ..register(vehicleModel)
    ..register(vehicleProfileId)
    ..register(cameraRear)
    ..register(showCameraInReverse)
    ..register(setupStep)
    ..register(cameraConfiguration)
    ..register(connectivityAdapter)
    ..register(connectivityInterface)
    ..register(connectivityPhone)
    ..register(selectedDevice)
    ..register(deviceInventory)
    ..register(autoConnectPhone)
    ..register(showAllBluetoothDevices)
    ..register(microphoneInput)
    ..register(connectivityBand)
    ..register(androidAutoMapAppearance)
    ..register(appearanceThemeMode)
    ..register(appearanceControlSize)
    ..register(appearanceSeedColor)
    ..register(lastModule)
    ..register(dockFavorites)
    ..register(recentModules)
    ..register(audioMasterVolume)
    ..register(audioStartupMaxVolume)
    ..register(spotifyResumeOnStartup)
    ..register(audioMuted)
    ..register(audioBalance)
    ..register(audioFader)
    ..register(audioBassDb)
    ..register(audioMidDb)
    ..register(audioTrebleDb)
    ..register(audioPreferredOutput)
    ..register(projectionDisplayWidth)
    ..register(projectionDisplayHeight)
    ..register(projectionDisplayDpi)
    ..register(projectionFramesPerSecond)
    ..register(projectionDriverSide)
    ..register(projectionViewInsetLeft)
    ..register(projectionViewInsetTop)
    ..register(projectionViewInsetRight)
    ..register(projectionViewInsetBottom)
    ..register(projectionSafeInsetLeft)
    ..register(projectionSafeInsetTop)
    ..register(projectionSafeInsetRight)
    ..register(projectionSafeInsetBottom);

  static Object _serializeString(String value) => value;

  static String _deserializeString(Object? value) {
    if (value is! String || value.isEmpty) {
      throw const FormatException('Expected a non-empty string.');
    }
    return value;
  }

  static Object _serializeDouble(double value) => value;

  static SettingKey<double> _eqKey(String id) => SettingKey<double>(
    id: id,
    defaultValue: 0,
    serialize: _serializeDouble,
    deserialize: _boundedDouble(id, -12, 12),
  );

  static SettingKey<int> _projectionInsetKey(String edge) => SettingKey<int>(
    id: 'projection.display.safeInset.$edge',
    defaultValue: 0,
    serialize: (value) => value,
    deserialize: _boundedInt('projection.display.safeInset.$edge', 0, 1000),
  );

  static int Function(Object?) _boundedInt(
    String id,
    int minimum,
    int maximum,
  ) => (value) {
    if (value is int && value >= minimum && value <= maximum) return value;
    throw FormatException('$id must be an integer within $minimum..$maximum.');
  };

  static double Function(Object?) _unitDouble(String id) =>
      _boundedDouble(id, 0, 1);

  static double Function(Object?) _signedUnitDouble(String id) =>
      _boundedDouble(id, -1, 1);

  static double Function(Object?) _boundedDouble(
    String id,
    double minimum,
    double maximum,
  ) => (value) {
    if (value is num) {
      final decoded = value.toDouble();
      if (decoded.isFinite && decoded >= minimum && decoded <= maximum) {
        return decoded;
      }
    }
    throw FormatException('$id must be finite and within $minimum..$maximum.');
  };
}
