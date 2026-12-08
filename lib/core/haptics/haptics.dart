import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

enum Pulse {
  step('S'),
  limit('L'),
  tap('T'),
  enable('Y'),
  disable('N'),
  panel('P'),
  transport('M');

  const Pulse(this.code);
  final String code;
}

/// Only explicit local UI actions call this. Vehicle feedback is silent.
class Haptics {
  static void Function(Pulse)? output;

  static void configure(Map<String, String> env) {
    final device = env['ARGO_HAPTIC_DEVICE']?.trim();
    if (!Platform.isLinux || device == null || device.isEmpty) return;
    if (!RegExp(r'^/dev/(tty(USB|ACM)[0-9]+|serial/by-(id|path)/[^/]+)$')
        .hasMatch(device)) {
      return;
    }
    final serial = SerialHaptics(device);
    output = serial.play;
    unawaited(serial.connect());
  }

  static void Function(bool) toggle(void Function(bool) change) => (value) {
    play(value ? Pulse.enable : Pulse.disable);
    change(value);
  };

  static void play(Pulse pulse) => output?.call(pulse);

  static void Function()? wrap(
    void Function()? action, [
    Pulse pulse = Pulse.tap,
  ]) => action == null
      ? null
      : () {
          play(pulse);
          action();
        };
}

/// Linux USB serial, configured once per connection. Never queue stale effects.
class SerialHaptics {
  SerialHaptics(this.device);
  final String device;
  final _clock = Stopwatch()..start();
  int _fd = -1, _retryAt = 0, _lastTick = -100;
  bool _connecting = false;
  static final _lib = DynamicLibrary.process();
  static final _open = _lib
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32),
        int Function(Pointer<Utf8>, int)
      >('open');
  static final _write = _lib
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
        int Function(int, Pointer<Uint8>, int)
      >('write');
  static final _close = _lib
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');

  Future<void> connect() async {
    if (_connecting || _fd >= 0 || _clock.elapsedMilliseconds < _retryAt) {
      return;
    }
    _connecting = true;
    final path = device.toNativeUtf8();
    var fd = -1;
    try {
      // O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC. No file creation.
      fd = _open(path, 2 | 0x100 | 0x800 | 0x80000);
      if (fd < 0) return;
      final result = await Process.run('stty', [
        '-F',
        '/proc/$pid/fd/$fd',
        '115200',
        'raw',
        '-echo',
        '-crtscts',
        '-hupcl',
      ]);
      if (result.exitCode != 0) return;
      _fd = fd;
      fd = -1;
    } on ProcessException {
      // A host without stty can still run the IVI.
    } finally {
      malloc.free(path);
      if (fd >= 0) _close(fd);
      _connecting = false;
      _retryAt = _clock.elapsedMilliseconds + 1500;
    }
  }

  void play(Pulse pulse) {
    if (_fd < 0) {
      unawaited(connect());
      return;
    }
    final now = _clock.elapsedMilliseconds;
    if (pulse == Pulse.step && now - _lastTick < 24) return;
    _lastTick = now;
    final bytes = malloc<Uint8>(3);
    try {
      bytes[0] = 0x40;
      bytes[1] = pulse.code.codeUnitAt(0);
      bytes[2] = 10;
      if (_write(_fd, bytes, 3) != 3) close();
    } finally {
      malloc.free(bytes);
    }
  }

  void close() {
    if (_fd >= 0) _close(_fd);
    _fd = -1;
  }
}
