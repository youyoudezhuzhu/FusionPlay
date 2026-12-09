import 'package:flutter_test/flutter_test.dart';
import 'package:fusionplay_android_flutter/backend/fnos/player_location.dart';

void main() {
  final base = Uri.parse('https://nas/app/fusionplay-fnos/player/index.html');

  test('player and settings stay on the single receiver instance', () {
    final location = SpeakerPlayerLocation(base);
    final prefix = 'https://nas/app/fusionplay-fnos/api/';
    expect(location.api('status').toString(), '${prefix}status');
    expect(location.api('player').toString(), '${prefix}player');
    expect(
      location.artwork('artwork/cover.png').toString(),
      'https://nas/app/fusionplay-fnos/artwork/cover.png',
    );
    expect(
      location.artwork('https://sender/art.png').toString(),
      'https://sender/art.png',
    );
    expect(location.artwork(null), isNull);
    expect(location.settings.fragment, '/settings');
    expect(location.settings.path, location.page.path);
    expect(location.speakerPage('speaker').path, '/app/fusionplay-fnos/speakers.html');
    expect(location.speakerPage('speaker').fragment, 'speaker');
    expect(location.speakerPage('curve').fragment, 'curve');
  });

  test('stale instance bookmarks are ignored', () {
    final location = SpeakerPlayerLocation(
      base.replace(queryParameters: {'instance': 'studio'}),
    );
    expect(
      location.api('status').toString(),
      'https://nas/app/fusionplay-fnos/api/status',
    );
    expect(location.root.path, '/app/fusionplay-fnos/');
  });
}
