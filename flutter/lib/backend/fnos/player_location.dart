/// Every browser tab talks to the receiver's single instance; speaker choice
/// and its curve live on the speakers page.
class SpeakerPlayerLocation {
  SpeakerPlayerLocation(this.page);

  final Uri page;

  Uri get root => page.resolve('../');
  Uri api(String resource) => root.resolve('api/$resource');

  Uri? artwork(String? source) {
    if (source == null || source.isEmpty) return null;
    return root.resolve(source);
  }

  Uri get settings => page.replace(fragment: '/settings');

  Uri speakerPage(String section) =>
      root.resolve('speakers.html').replace(fragment: section);
}
