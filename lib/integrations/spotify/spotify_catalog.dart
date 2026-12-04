import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum SpotifyAccountState { unconfigured, signedOut, connecting, connected }

class SpotifyCatalogException implements Exception {
  const SpotifyCatalogException(
    this.message, {
    this.requiresAuthorization = false,
  });
  final bool requiresAuthorization;
  final String message;

  @override
  String toString() => message;
}

class SpotifyCatalogItem {
  const SpotifyCatalogItem({
    required this.uri,
    required this.title,
    required this.subtitle,
    required this.type,
    this.artworkUrl,
  });
  final String uri, title, subtitle, type;
  final String? artworkUrl;

  factory SpotifyCatalogItem._fromJson(Map<String, dynamic> item) =>
      SpotifyCatalogItem(
        uri: item['uri'] as String,
        title: item['title'] as String,
        subtitle: item['subtitle'] as String,
        type: item['type'] as String,
        artworkUrl: item['artworkUrl'] as String?,
      );
}

class SpotifyCatalogPage {
  const SpotifyCatalogPage({required this.items, this.nextOffset});
  final List<SpotifyCatalogItem> items;
  final int? nextOffset;
}

/// The desktop host owns the browser, Spotify credentials and HTTPS connection.
/// Library requests use track URIs and keep account credentials on the host.
class SpotifyCatalog {
  SpotifyCatalog({String? socketPath})
    : _socketPath =
          socketPath ??
          '${Platform.environment['XDG_RUNTIME_DIR']}/project-argo/spotify-catalog.sock';
  final String _socketPath;
  final _savedTracks = StreamController<({String uri, bool saved})>.broadcast();
  Stream<({String uri, bool saved})> get savedTrackChanges =>
      _savedTracks.stream;

  Future<SpotifyAccountState> account() async => SpotifyAccountState.values
      .byName((await _call('account'))['state'] as String);

  Future<String?> accountName() async =>
      (await _call('profile'))['name'] as String?;

  /// Fetch a public Spotify cover through the host even when library sign-in is off.
  Future<String?> artwork(String url) async {
    try {
      return (await _call('artwork', {'url': url}))['path'] as String?;
    } on SpotifyCatalogException {
      return null;
    }
  }

  Future<void> beginLogin() async {
    await _call('authorize');
  }

  Future<void> signOut() async {
    await _call('signOut');
  }

  Future<bool> isTrackSaved(String uri) async =>
      (await _call('isTrackSaved', {'uri': uri}))['saved'] as bool;

  Future<void> setTrackSaved(String uri, bool saved) async {
    await _call('setTrackSaved', {'uri': uri, 'saved': saved});
    _savedTracks.add((uri: uri, saved: saved));
  }

  Future<SpotifyCatalogPage> playlists({int offset = 0}) =>
      _page('playlists', offset);
  Future<SpotifyCatalogPage> savedTracks({int offset = 0}) =>
      _page('savedTracks', offset);
  Future<SpotifyCatalogPage> search(String query, {int offset = 0}) =>
      _page('search', offset, query: query);

  Future<SpotifyCatalogPage> _page(
    String method,
    int offset, {
    String? query,
  }) async {
    final page = await _call(method, {'offset': offset, 'query': ?query});
    return SpotifyCatalogPage(
      items: (page['items'] as List)
          .cast<Map<String, dynamic>>()
          .map(SpotifyCatalogItem._fromJson)
          .toList(growable: false),
      nextOffset: page['nextOffset'] as int?,
    );
  }

  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress(_socketPath, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 2),
      );
      socket.writeln(jsonEncode({'method': method, ...args}));
      await socket.flush();
      final response = await utf8.decoder
          .bind(socket)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 35));
      final result = jsonDecode(response) as Map<String, dynamic>;
      if (result['error'] case final String error) {
        throw SpotifyCatalogException(
          error,
          requiresAuthorization: result['requiresAuthorization'] == true,
        );
      }
      return result;
    } on SocketException {
      throw const SpotifyCatalogException(
        'Spotify library service unavailable. Run the Spotify installer on the host.',
      );
    } on TimeoutException {
      throw const SpotifyCatalogException(
        'Spotify took too long to respond. Try again.',
      );
    } on StateError {
      throw const SpotifyCatalogException(
        'The Spotify library service disconnected.',
      );
    } finally {
      socket?.destroy();
    }
  }
}
