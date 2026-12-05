import 'dart:io';

import 'package:argo/features/media/media_artwork.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'only private artwork references are offered to the image decoder',
    (tester) async {
      final runtime = Platform.environment['XDG_RUNTIME_DIR'];
      final owned = '$runtime/argo-artwork-123-${'a' * 32}/${'b' * 32}.img';
      final spotify = '$runtime/project-argo/spotify-artwork/${'b' * 64}.img';
      if (runtime != null) {
        expect(MediaArtwork.allowed(owned), isTrue);
        expect(MediaArtwork.allowed(spotify), isTrue);
      }
      for (final invalid in [
        'https://phone/art.jpg',
        '/etc/passwd',
        '$owned/../../secret',
        '$owned.extra',
        '$spotify.extra',
      ]) {
        expect(MediaArtwork.allowed(invalid), isFalse);
        await tester.pumpWidget(MaterialApp(home: MediaArtwork(path: invalid)));
        expect(find.byType(Image), findsNothing);
        expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      }
    },
  );
}
