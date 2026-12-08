import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/haptics/haptics.dart';
import '../../../integrations/spotify/spotify_catalog.dart';

class SpotifyLikedTrackButton extends StatefulWidget {
  const SpotifyLikedTrackButton({
    required this.catalog,
    required this.uri,
    required this.enabled,
    super.key,
  });

  final SpotifyCatalog catalog;
  final String uri;
  final bool enabled;
  static final _track = RegExp(r'^spotify:track:[A-Za-z0-9]{22}$');
  static bool supports(String uri) => _track.hasMatch(uri);

  @override
  State<SpotifyLikedTrackButton> createState() =>
      _SpotifyLikedTrackButtonState();
}

class _SpotifyLikedTrackButtonState extends State<SpotifyLikedTrackButton> {
  late final StreamSubscription<({String uri, bool saved})> _updates;
  late final AppLifecycleListener _lifecycle;
  bool? _saved;
  bool _busy = false, _needsAuthorization = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _updates = widget.catalog.savedTrackChanges.listen((change) {
      if (change.uri != widget.uri) return;
      _revision++;
      setState(() {
        _saved = change.saved;
        _needsAuthorization = false;
      });
    });
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!_busy) unawaited(_read());
      },
    );
    unawaited(_read());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _updates.cancel();
    super.dispose();
  }

  Future<void> _read({bool showError = false}) async {
    final revision = _revision;
    setState(() => _busy = true);
    try {
      final saved = await widget.catalog.isTrackSaved(widget.uri);
      if (mounted && revision == _revision) {
        setState(() {
          _saved = saved;
          _needsAuthorization = false;
        });
      }
    } on Object catch (error) {
      if (mounted && revision == _revision) {
        _failed(error, showError: showError);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _failed(Object error, {bool showError = true}) {
    final requiresAuth =
        error is SpotifyCatalogException && error.requiresAuthorization;
    setState(() => _needsAuthorization = requiresAuth);
    if (!showError) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error is SpotifyCatalogException
              ? error.message
              : 'Could not update Liked Songs. Try again.',
        ),
        action: requiresAuth
            ? SnackBarAction(
                label: 'Link Spotify',
                onPressed: () {
                  if (mounted && !_busy) unawaited(_link());
                },
              )
            : null,
      ),
    );
  }

  Future<void> _link() async {
    setState(() => _busy = true);
    try {
      await widget.catalog.beginLogin();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Finish linking your Spotify library in the browser.'),
        ),
      );
      while (mounted &&
          await widget.catalog.account() == SpotifyAccountState.connecting) {
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      if (mounted) await _read(showError: true);
    } on Object catch (error) {
      if (mounted) _failed(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _press() async {
    if (_busy || !widget.enabled) return;
    Haptics.play(
      _saved == null
          ? Pulse.tap
          : _saved!
          ? Pulse.disable
          : Pulse.enable,
    );
    if (_needsAuthorization) return _link();
    final saved = _saved;
    if (saved == null) return _read(showError: true);
    setState(() => _busy = true);
    try {
      await widget.catalog.setTrackSaved(widget.uri, !saved);
      if (mounted) setState(() => _saved = !saved);
    } on Object catch (error) {
      if (mounted) _failed(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    final label = _needsAuthorization
        ? 'Link Spotify to edit Liked Songs'
        : switch (saved) {
            true => 'Remove from Liked Songs',
            false => 'Add to Liked Songs',
            null => _busy ? 'Checking Liked Songs' : 'Retry Liked Songs status',
          };
    final icon = switch (saved) {
      true => Icons.check_circle_rounded,
      false => Icons.add_circle_outline_rounded,
      null => _needsAuthorization ? Icons.link_rounded : Icons.refresh_rounded,
    };
    return Semantics(
      toggled: saved,
      child: IconButton(
        tooltip: label,
        iconSize: 32,
        color: saved == true
            ? Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xff1ed760)
                  : const Color(0xff087a35)
            : null,
        icon: _busy && saved == null
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(icon),
        onPressed: widget.enabled && !_busy ? _press : null,
      ),
    );
  }
}
