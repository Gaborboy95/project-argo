import 'dart:convert';
import 'dart:io';

import 'package:argo/integrations/spotify/spotify_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('catalog sends UTF-8 search over the host socket and preserves the playable URI', () async {
    final directory = await Directory.systemTemp.createTemp('argo-catalog');
    final path = '${directory.path}/catalog.sock';
    final server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    addTearDown(() async {
      await server.close();
      await directory.delete(recursive: true);
    });
    final requestFuture = server.first.then((socket) async {
      // Keep the connection until the response is written.
      final lines = utf8.decoder.bind(socket).transform(const LineSplitter());
      await for (final line in lines) {
        final request = jsonDecode(line);
        socket.writeln(
          jsonEncode({
            'items': [
              {
                'uri': 'spotify:track:01',
                'type': 'track',
                'title': 'Álom',
                'subtitle': 'Artist',
              },
            ],
            'nextOffset': 10,
          }),
        );
        await socket.flush();
        await socket.close();
        return request;
      }
      fail('Incomplete client request');
    });
    final page = await SpotifyCatalog(socketPath: path).search('Álom & te');
    expect(await requestFuture, {
      'method': 'search',
      'offset': 0,
      'query': 'Álom & te',
    });
    expect(page.nextOffset, 10);
    expect(page.items.single.title, 'Álom');
    expect(page.items.single.uri, 'spotify:track:01');
  });
}
