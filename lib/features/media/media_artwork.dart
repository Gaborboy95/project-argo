import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Only daemon-owned cache references are readable; no phone URLs or arbitrary paths.
class MediaArtwork extends StatelessWidget {
  const MediaArtwork({super.key, this.path, this.size = 192});
  final String? path;
  final double size;
  static bool allowed(String path) {
    final root = Platform.environment['XDG_RUNTIME_DIR'];
    if (root == null) return false;
    return _spotifyCover(path) ||
        RegExp(
          '^${RegExp.escape(root)}/argo-artwork-[0-9]+-[a-f0-9]{32}/[a-f0-9]{32}\\.img\$',
        ).hasMatch(path);
  }

  static bool _spotifyCover(String path) {
    final root = Platform.environment['XDG_RUNTIME_DIR'];
    return root != null &&
        RegExp(
          '^${RegExp.escape(root)}/project-argo/spotify-artwork/[a-f0-9]{64}\\.img\$',
        ).hasMatch(path);
  }

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          size: size / 3,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
    final spotify = path != null && _spotifyCover(path!);
    return Semantics(
      label: path == null ? 'Music artwork unavailable' : 'Album artwork',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(spotify ? 0 : size / 10),
        child: SizedBox(
          width: size,
          height: size,
          child: path != null && allowed(path!)
              ? Image.file(
                  File(path!),
                  fit: spotify ? BoxFit.contain : BoxFit.cover,
                  cacheWidth: spotify && size <= 64 ? 128 : 512,
                  errorBuilder: (_, _, _) => fallback,
                )
              : fallback,
        ),
      ),
    );
  }
}
