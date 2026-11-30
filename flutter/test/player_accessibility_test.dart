import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fusionplay_android_flutter/models/app_state.dart';
import 'package:fusionplay_android_flutter/theme/fusion_theme.dart';
import 'package:fusionplay_android_flutter/ui/glass_appearance.dart';
import 'package:fusionplay_android_flutter/ui/player_view.dart';

const _state = AppState(
  initialized: true,
  controls: PlaybackControls.all,
  playback: PlaybackSnapshot(
    protocol: 'dlna',
    title: 'Starlight',
    artist: 'Muse · Drones',
    durationMs: 200000,
    volumePercent: 25,
  ),
);

Widget _app(List<int> volumes) => MaterialApp(
  theme: fusionTheme(),
  home: Scaffold(
    body: FrostedScene(
      background: const ColoredBox(color: Color(0xFF101316)),
      child: PlayerView(
        state: _state,
        onPlayback: (_) {},
        onSeek: (_) {},
        onVolume: volumes.add,
      ),
    ),
  ),
);

void _sizeTo(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Labels the player declares for its icon-only controls. Runtime merging is
/// handled by Flutter; this guards the widget-level contract.
Set<String> _declaredSemanticLabels(WidgetTester tester) => tester
    .widgetList<Semantics>(find.byType(Semantics))
    .map((widget) => widget.properties.label)
    .whereType<String>()
    .toSet();

FocusNode _focusNode(WidgetTester tester, String debugLabel) => tester
    .widgetList<FocusableActionDetector>(find.byType(FocusableActionDetector))
    .map((detector) => detector.focusNode)
    .whereType<FocusNode>()
    .firstWhere((node) => node.debugLabel == debugLabel);

void main() {
  testWidgets('播放器控件都声明了可读的语义标签', (tester) async {
    _sizeTo(tester, const Size(900, 400));

    await tester.pumpWidget(_app(<int>[]));
    await tester.pump();

    final labels = _declaredSemanticLabels(tester);
    for (final label in const ['上一首', '下一首', '播放', '播放进度', '音量', '静音']) {
      expect(labels, contains(label));
    }
  });

  testWidgets('紧凑布局下播放按钮仍有 44dp 命中区', (tester) async {
    _sizeTo(tester, const Size(520, 400));

    await tester.pumpWidget(_app(<int>[]));
    await tester.pump();

    for (final key in const [
      ValueKey('playback-previous-button'),
      ValueKey('playback-play-pause-button'),
      ValueKey('playback-next-button'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, greaterThanOrEqualTo(44), reason: '$key width');
      expect(size.height, greaterThanOrEqualTo(44), reason: '$key height');
    }
  });

  testWidgets('遥控可从音量滑杆下键进入静音并用确认键切换', (tester) async {
    _sizeTo(tester, const Size(900, 400));
    final volumes = <int>[];

    await tester.pumpWidget(_app(volumes));
    await tester.pump();

    _focusNode(tester, 'player-volume').requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player-volume');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player-mute');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(volumes, isNotEmpty);
    expect(volumes.last, 0);
  });
}
