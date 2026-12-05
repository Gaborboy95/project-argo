import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/media/media_state.dart';
import '../media_artwork.dart';
import '../../../integrations/spotify/spotify_catalog.dart';
import '../../../integrations/spotify/spotify_connect_source.dart';

enum _Shelf {
  playlists('Playlists', Icons.queue_music_rounded),
  liked('Liked songs', Icons.favorite_outline_rounded),
  search('Search', Icons.search_rounded);

  const _Shelf(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Used inside both the dashboard media sheet and the Media app. Its host
/// owns scrolling, the dock, and the space available for navigation.
class SpotifyLibraryPanel extends StatefulWidget {
  const SpotifyLibraryPanel({
    super.key,
    required this.onPlay,
    required this.onBack,
    this.current,
    this.onPause,
    this.catalog,
  });
  final Future<void> Function({String? uri}) onPlay;
  final VoidCallback onBack;
  final MediaSourceState? current;
  final Future<void> Function()? onPause;
  final SpotifyCatalog? catalog;

  @override
  State<SpotifyLibraryPanel> createState() => _SpotifyLibraryPanelState();
}

class _SpotifyLibraryPanelState extends State<SpotifyLibraryPanel> {
  late final _catalog = widget.catalog ?? SpotifyCatalog();
  final _query = TextEditingController();
  final _link = TextEditingController();
  bool _showLink = false;
  SpotifyAccountState? _account;
  String? _accountName, _accountError, _libraryError, _playError;
  var _shelf = _Shelf.playlists;
  var _items = <SpotifyCatalogItem>[];
  int? _next;
  final _covers = <String, Future<String?>>{};
  int _revision = 0;
  bool _loading = false, _playing = false, _accountBusy = false;
  String _searched = '';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refreshAccount();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _query.dispose();
    _link.dispose();
    super.dispose();
  }

  String _catalogMessage(Object e) => e is SpotifyCatalogException
      ? e.message
      : 'Spotify is unavailable. Check the connection and try again.';

  Future<void> _refreshAccount() async {
    _poll?.cancel();
    try {
      final state = await _catalog.account();
      if (!mounted) return;
      final wasConnected = _account == SpotifyAccountState.connected;
      setState(() {
        _account = state;
        _accountError = null;
        if (state != SpotifyAccountState.connected) {
          _revision++;
          _items = [];
          _covers.clear();
          _loading = false;
          _accountName = null;
          if (wasConnected) {
            _query.clear();
            _searched = '';
            _shelf = _Shelf.playlists;
          }
        }
      });
      if (state == SpotifyAccountState.connecting) {
        _poll = Timer(const Duration(seconds: 2), _refreshAccount);
      }
      if (state == SpotifyAccountState.connected && !wasConnected) {
        unawaited(_readLibrary());
        try {
          final name = await _catalog.accountName();
          if (mounted && _account == state) setState(() => _accountName = name);
        } on SpotifyCatalogException {
          // Library and playback remain available if the profile lookup fails.
        }
      }
    } on Object catch (e) {
      if (mounted) setState(() => _accountError = _catalogMessage(e));
    }
  }

  Future<void> _auth([Future<void> Function()? action]) async {
    if (_accountBusy) return;
    setState(() => _accountBusy = true);
    try {
      if (action != null) await action();
      if (mounted) await _refreshAccount();
    } on Object catch (e) {
      if (mounted) setState(() => _accountError = _catalogMessage(e));
    } finally {
      if (mounted) setState(() => _accountBusy = false);
    }
  }

  Future<void> _readLibrary({int offset = 0}) async {
    final revision = ++_revision;
    final query = _query.text.trim();
    final search = _shelf == _Shelf.search;
    setState(() {
      if (offset == 0) {
        _items = [];
        _covers.clear();
        _next = null;
        if (search) _searched = query;
      }
      _libraryError = null;
      _loading = !search || _searched.isNotEmpty;
    });
    if (!_loading) return;
    try {
      final page = await switch (_shelf) {
        _Shelf.playlists => _catalog.playlists(offset: offset),
        _Shelf.liked => _catalog.savedTracks(offset: offset),
        _Shelf.search => _catalog.search(_searched, offset: offset),
      };
      if (!mounted || revision != _revision) return;
      setState(() {
        _items = [..._items, ...page.items];
        _next = page.nextOffset;
      });
    } on Object catch (e) {
      if (mounted && revision == _revision) {
        setState(() => _libraryError = _catalogMessage(e));
        unawaited(_refreshAccount());
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  Future<void> _play({String? uri, bool pause = false}) async {
    if (_playing) return;
    setState(() {
      _playing = true;
      _playError = null;
    });
    try {
      if (pause) {
        await widget.onPause!();
      } else {
        await widget.onPlay(uri: uri);
      }
    } on Object catch (e) {
      if (mounted) {
        setState(
          () => _playError = e is SpotifyPlaybackException ? e.message : 'Playback is unavailable. Check the Argo receiver and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    final details = widget.current?.details;
    final playing = details?.playback == MediaPlaybackState.playing;
    final connected = _account == SpotifyAccountState.connected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Back to media',
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: widget.onBack,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Spotify', style: type.headlineSmall),
                  if (_accountName case final name?)
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (connected)
              PopupMenuButton<String>(
                tooltip: 'Spotify account',
                icon: const Icon(Icons.account_circle_outlined),
                onSelected: (_) => _auth(_catalog.signOut),
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'sign-out',
                    child: Text('Sign out of library'),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 12),
        Material(
          color: colors.secondaryContainer,
          borderRadius: BorderRadius.circular(20),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 8,
            ),
            leading: details?.artworkPath != null
                ? MediaArtwork(path: details!.artworkPath, size: 48)
                : Icon(
                    playing ? Icons.equalizer_rounded : Icons.speaker_outlined,
                    color: colors.onSecondaryContainer,
                  ),
            title: Text(
              details?.title ?? 'Resume on Argo',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.titleMedium,
            ),
            subtitle: Text(
              details?.artist ?? 'Spotify Connect',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: _playing
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 32,
                  ),
            onTap: _playing || (playing && widget.onPause == null)
                ? null
                : () => _play(pause: playing),
          ),
        ),
        if (_playError case final error?) _message(error),
        const SizedBox(height: 16),
        if (!connected && (_account != null || _accountError != null)) ...[
          if (!_showLink)
            _action(
              'Play a Spotify link',
              Icons.play_circle_outline_rounded,
              () => setState(() => _showLink = true),
            )
          else
            TextField(
              controller: _link,
              textInputAction: TextInputAction.go,
              onSubmitted: (value) => _play(uri: value),
              decoration: InputDecoration(
                labelText: 'Spotify link or URI',
                suffixIcon: IconButton(
                  tooltip: 'Play link',
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: _playing ? null : () => _play(uri: _link.text),
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
        if (_accountError case final error?) ...[
          _message(error),
          _action('Retry connection', Icons.refresh_rounded, () => _auth()),
        ] else if (_account == null)
          const LinearProgressIndicator()
        else if (!connected) ...[
          Text('Your library', style: type.titleMedium),
          const SizedBox(height: 8),
          Text(switch (_account!) {
            SpotifyAccountState.unconfigured => 'Set up the Spotify Web API client ID in ~/.config/project-argo/spotify/client-id to browse and search.',
            SpotifyAccountState.connecting =>
              'Finish linking your Spotify library in the browser.',
            _ => 'Link your Spotify library to browse playlists, liked songs and search from Argo.',
          }, style: type.bodyMedium),
          if (_account == SpotifyAccountState.signedOut)
            _action(
              'Link Spotify library',
              Icons.link_rounded,
              () => _auth(_catalog.beginLogin),
            ),
          if (_account == SpotifyAccountState.unconfigured)
            _action('Check setup', Icons.refresh_rounded, () => _auth()),
          if (_account == SpotifyAccountState.connecting)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
        ] else ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final shelf in _Shelf.values)
                ChoiceChip(
                  avatar: Icon(shelf.icon, size: 19),
                  label: Text(shelf.label),
                  showCheckmark: false,
                  selected: shelf == _shelf,
                  onSelected: (_) {
                    if (_shelf == shelf) return;
                    _shelf = shelf;
                    _readLibrary();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_shelf == _Shelf.search)
            TextField(
              controller: _query,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _readLibrary(),
              decoration: InputDecoration(
                labelText: 'Song, artist, album or playlist',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.search),
                  tooltip: 'Search Spotify',
                  onPressed: _readLibrary,
                ),
              ),
            ),
          if (_libraryError case final error?) ...[
            _message(error),
            _action(
              'Try again',
              Icons.refresh_rounded,
              () => _readLibrary(offset: _next ?? 0),
            ),
          ],
          for (final item in _items)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: item.artworkUrl != null
                  ? FutureBuilder<String?>(
                      key: ValueKey(item.artworkUrl),
                      future: _covers.putIfAbsent(
                        item.artworkUrl!,
                        () => _catalog.artwork(item.artworkUrl!),
                      ),
                      builder: (_, art) =>
                          MediaArtwork(path: art.data, size: 48),
                    )
                  : const MediaArtwork(size: 48),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: item.subtitle.isEmpty
                  ? null
                  : Text(
                      item.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: const Icon(Icons.play_arrow_rounded),
              onTap: _playing ? null : () => _play(uri: item.uri),
            ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: LinearProgressIndicator(),
            )
          else if (_libraryError == null &&
              _items.isEmpty &&
              (_shelf != _Shelf.search || _searched.isNotEmpty))
            _message(switch (_shelf) {
              _Shelf.playlists => 'No playlists in your library.',
              _Shelf.liked => 'No liked songs in your library.',
              _Shelf.search => 'No results for “$_searched”.',
            })
          else if (_next case final next?)
            _action(
              'Show more',
              Icons.expand_more_rounded,
              () => _readLibrary(offset: next),
            ),
        ],
      ],
    );
  }

  Widget _message(String message) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(message, style: Theme.of(context).textTheme.bodyMedium),
  );

  Widget _action(String label, IconData icon, VoidCallback action) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: _accountBusy ? null : action,
      icon: Icon(icon),
      label: Text(label),
    ),
  );
}
