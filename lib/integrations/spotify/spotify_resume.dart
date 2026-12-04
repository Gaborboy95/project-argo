import 'dart:convert';
import 'dart:io';

typedef SpotifyCheckpoint = ({String uri, int positionMs, bool playing});

/// A per-user playback checkpoint shared across launcher instances.
final class SpotifyResumeStore {
  SpotifyResumeStore(this.file);
  final File file;
  static File? get defaultFile {
    final env = Platform.environment;
    final state =
        env['XDG_STATE_HOME'] ??
        (env['HOME'] == null ? null : "${env['HOME']}/.local/state");
    return state == null
        ? null
        : File('$state/project-argo/spotify-resume.json');
  }

  static final _item = RegExp(r'^spotify:(track|episode):[A-Za-z0-9]{22}$');
  static bool canRemember(String? uri) => uri != null && _item.hasMatch(uri);

  Future<SpotifyCheckpoint?> read() async {
    try {
      final json = jsonDecode(await file.readAsString());
      if (json
          case {
            'uri': String uri,
            'positionMs': int ms,
            'playing': bool playing,
          }
          when canRemember(uri) && ms >= 0) {
        return (uri: uri, positionMs: ms, playing: playing);
      }
    } on PathNotFoundException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> write(SpotifyCheckpoint? state) async {
    if (state == null) {
      try {
        await file.delete();
      } on PathNotFoundException {
        /* No previous checkpoint. */
      }
      return;
    }
    await file.parent.create(recursive: true);
    // mktemp atomically creates an owner-only file on the same filesystem.
    final result = await Process.run('mktemp', ['--', '${file.path}.XXXXXXXX']);
    if (result.exitCode != 0) {
      throw FileSystemException(
        'Could not create private Spotify state',
        file.path,
      );
    }
    final tmp = File((result.stdout as String).trimRight());
    try {
      await tmp.writeAsString(
        jsonEncode({
          'uri': state.uri,
          'positionMs': state.positionMs,
          'playing': state.playing,
        }),
      );
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }
}

/// Sample a confirmed anchor at the requested instant. Unknown positions stay
/// unknown, including the negative readings seen on some Soloist versions.
int? spotifyPosition(Map? snapshot, int? durationMs, {int? now}) {
  final pos = snapshot?['position'];
  if (pos is! Map || pos['position_ms'] is! int) return null;
  var ms = pos['position_ms'] as int;
  if (ms < 0 || (durationMs != null && ms > durationMs)) return null;
  if (pos case {'timestamp_ms': int timestamp, 'speed': num speed}
      when snapshot?['status'] == 'playing' && speed > 0) {
    final elapsed = (now ?? DateTime.now().millisecondsSinceEpoch) - timestamp;
    if (elapsed > 0) ms += (elapsed * speed).round();
  }
  return ms.clamp(0, durationMs ?? 0x7fffffff);
}
