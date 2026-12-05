import 'dart:async';

import 'package:argo/features/media/widgets/spotify_library_panel.dart';
import 'package:argo/features/media/media_artwork.dart';
import 'package:argo/integrations/spotify/spotify_catalog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class _Catalog extends SpotifyCatalog {
  var state = SpotifyAccountState.connected;
  @override
  Future<String?> artwork(String url) async => '/thumb/$url';

  final waiting = Completer<SpotifyCatalogPage>();
  @override
  Future<SpotifyAccountState> account() async => state;
  @override
  Future<String?> accountName() async => 'Driver';
  @override
  Future<void> beginLogin() async {
    state = SpotifyAccountState.connecting;
  }

  @override
  Future<void> signOut() async {
    state = SpotifyAccountState.signedOut;
  }

  @override
  Future<SpotifyCatalogPage> playlists({int offset = 0}) async =>
      _page('playlist', 'Road mix', nextOffset: offset == 0 ? 1 : null);
  @override
  Future<SpotifyCatalogPage> savedTracks({int offset = 0}) => waiting.future;
  @override
  Future<SpotifyCatalogPage> search(String query, {int offset = 0}) async =>
      _page('album', query);
}

SpotifyCatalogPage _page(String type, String title, {int? nextOffset}) =>
    SpotifyCatalogPage(
      items: [
        SpotifyCatalogItem(
          title: title,
          type: type,
          artworkUrl: type,
          subtitle: 'My library',
          uri: 'spotify:$type:37i9dQZF1DXcBWIGoYBM5M',
        ),
      ],
      nextOffset: nextOffset,
    );

Future<void> _open(
  WidgetTester tester,
  _Catalog catalog,
  List<String?> plays,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SpotifyLibraryPanel(
            onPlay: ({String? uri}) async => plays.add(uri),
            onBack: () {},
            catalog: catalog,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('browse without taking focus, play a list and a search result', (
    tester,
  ) async {
    final catalog = _Catalog();
    final plays = <String?>[];
    await _open(tester, catalog, plays);
    expect(find.text('Driver'), findsOneWidget);
    await tester.pump();
    expect(
      tester.widget<MediaArtwork>(find.byType(MediaArtwork)).path,
      '/thumb/playlist',
    );
    expect(plays, isEmpty);
    await tester.tap(find.text('Road mix'));
    await tester.pump();
    expect(plays.single, 'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M');
    await tester.tap(find.text('Liked songs'));
    await tester.pump();
    await tester.tap(find.text('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Blue album');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    catalog.waiting.complete(_page('track', 'Late previous shelf'));
    await tester.pump();
    expect(find.text('Late previous shelf'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, 'Blue album'));
    await tester.pump();
    expect(plays.last, 'spotify:album:37i9dQZF1DXcBWIGoYBM5M');
    await tester.tap(find.text('Resume on Argo'));
    expect(plays.last, isNull);
  });
  testWidgets(
    'receiver works before account setup and linking refreshes the library',
    (tester) async {
      final catalog = _Catalog()..state = SpotifyAccountState.unconfigured;
      final plays = <String?>[];
      await _open(tester, catalog, plays);
      expect(find.textContaining('client-id'), findsOneWidget);
      await tester.tap(find.text('Resume on Argo'));
      await tester.pump();
      expect(plays, [null]);
      await tester.tap(find.text('Play a Spotify link'));
      await tester.pump();
      const link = 'https://open.spotify.com/track/37i9dQZF1DXcBWIGoYBM5M';
      await tester.enterText(find.byType(TextField), link);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(plays.last, link);
      catalog.state = SpotifyAccountState.signedOut;
      await tester.tap(find.text('Check setup'));
      await tester.pump();
      await tester.tap(find.text('Link Spotify library'));
      await tester.pump();
      expect(find.textContaining('in the browser'), findsOneWidget);
      catalog.state = SpotifyAccountState.connected;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Road mix'), findsOneWidget);
      expect(plays, [null, link]);
    },
  );
}
