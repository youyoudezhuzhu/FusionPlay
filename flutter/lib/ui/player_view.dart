import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/app_state.dart';
import '../theme/fusion_theme.dart';
import 'animated_press_scale.dart';
import 'artwork.dart';
import 'floating_album_art.dart';
import 'g2_shape.dart';
import 'frosted_glass.dart';

import 'lyrics_view.dart';
import 'remote_focus.dart';
import 'rounded_progress_bar.dart';
import 'vector_icon.dart';

/// Hover tooltips help pointer users on desktop and in the fnOS web player;
/// phones and Android TV have no pointer, so they stay free of tooltip
/// long-press quirks.
bool get _showDesktopTooltips =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.linux;

Widget _tooltip(String message, Widget child) => _showDesktopTooltips
    ? Tooltip(
        message: message,
        waitDuration: const Duration(milliseconds: 600),
        child: child,
      )
    : child;

class _AirPlayTitleCapture {
  const _AirPlayTitleCapture(this.text);

  final String text;
}

/// Advance an AirPlay progress anchor by wall-clock elapsed time.
///
/// AirPlay now-playing updates are sparse, so the UI must interpolate between
/// them; this pure helper is covered by a unit test.
int airPlayInterpolatedPositionMs({
  required int anchorMs,
  required Duration elapsed,
  int? durationMs,
}) {
  var next = anchorMs + elapsed.inMilliseconds.clamp(0, 1 << 30);
  if (durationMs != null && durationMs > 0) {
    next = next.clamp(0, durationMs);
  }
  return next;
}

/// YAQMC-style player surface: full-bleed artwork background (owned by the
/// host), top bar with source chips + frosted action menu trigger, a large
/// artwork/title column plus a large lyrics column, and a floating glass
/// transport dock with progress and volume.
class PlayerView extends StatefulWidget {
  const PlayerView({
    super.key,
    required this.state,
    required this.onPlayback,
    required this.onSeek,
    required this.onVolume,
    this.volumeEnabled = true,
    this.artworkSource,
    this.artworkIdentity,
    this.progressFocusNode,
    this.settingsFocusNode,
    this.menuFocusNode,
    this.onOpenMenu,
    this.menuOpen = false,
    this.overlayOpen = false,
    this.menuButtonKey,
    this.volumeFocusNode,
  });

  final AppState state;
  final ValueChanged<PlaybackCommand> onPlayback;
  final ValueChanged<int> onSeek;
  final ValueChanged<int> onVolume;
  final bool volumeEnabled;
  final String? artworkSource;
  final String? artworkIdentity;
  final FocusNode? progressFocusNode;

  /// Legacy menu-trigger focus node (kept for existing call sites).
  final FocusNode? settingsFocusNode;

  /// Focus node of the three-dot trigger in the top bar.
  final FocusNode? menuFocusNode;

  /// Opens the action menu; the trigger is hidden when null.
  final VoidCallback? onOpenMenu;

  final bool menuOpen;

  /// True while the morph overlay (menu/settings/closing) is on screen. The
  /// three-dot trigger fades/shrinks out so the overlay appears to absorb it.
  final bool overlayOpen;

  /// Optional key for the three-dot trigger; the morph overlay reads its rect.
  final GlobalKey? menuButtonKey;

  final FocusNode? volumeFocusNode;

  @override
  State<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends State<PlayerView> {
  final FocusNode _fallbackProgressFocus = FocusNode(
    debugLabel: 'player-progress',
  );
  final FocusNode _fallbackMenuFocus = FocusNode(debugLabel: 'player-menu');
  final FocusNode _previousFocus = FocusNode(debugLabel: 'player-previous');
  final FocusNode _playPauseFocus = FocusNode(debugLabel: 'player-play-pause');
  final FocusNode _nextFocus = FocusNode(debugLabel: 'player-next');
  final FocusNode _fallbackVolumeFocus = FocusNode(debugLabel: 'player-volume');
  final FocusNode _muteFocus = FocusNode(debugLabel: 'player-mute');
  final ValueNotifier<bool> _previousPressed = ValueNotifier(false);
  final ValueNotifier<bool> _playPausePressed = ValueNotifier(false);
  final ValueNotifier<bool> _nextPressed = ValueNotifier(false);
  final ValueNotifier<bool> _menuPressed = ValueNotifier(false);
  final FocusNode _lyricsToggleFocus = FocusNode(
    debugLabel: 'player-lyrics-toggle',
  );
  final ValueNotifier<bool> _lyricsTogglePressed = ValueNotifier(false);

  /// Whether the lyrics column is shown for the current track. Defaults to
  /// true and resets on track/source changes or when lyrics appear.
  bool _lyricsVisible = true;
  late String _lastTrackKey;
  final List<LyricLine> _streamLyrics = <LyricLine>[];
  String? _streamLastSignature;
  String? _streamSessionKey;

  bool seeking = false;
  double? seekPositionMs;
  int? pendingSeekTargetMs;
  Timer? pendingSeekTimer;
  // AirPlay progress events are sparse (often only when now-playing/lyrics
  // changes), so interpolate between them with the local monotonic wall clock.
  Timer? _progressTicker;
  int _progressAnchorMs = 0;
  final Stopwatch _progressElapsed =
      WidgetsBinding.instance.samplingClock.stopwatch()..start();
  int _displayedPositionMs = 0;
  static const _progressToleranceMs = 1500;
  // NetEase (and some other AirPlay senders) put the current lyric line in the
  // now-playing *title* field and the song/composer in artist. Detect a rapidly
  // changing AirPlay title and treat the captured titles as lyrics.
  final List<_AirPlayTitleCapture> _airPlayTitleCaptures = [];
  bool _airPlayTitleLyrics = false;
  static const _airPlayArtistSeparators = [
    ' - ',
    ' – ',
    ' — ',
    ' / ',
    '｜',
    '|',
    '·',
  ];
  String? _lastAirPlayId;
  int? _lastAirPlayEpoch;
  String? _lastAirPlayTitle;
  String? _lastAirPlayArtist;
  String? _lastAirPlayAlbum;
  ArtworkFlipDirection artworkFlipDirection = ArtworkFlipDirection.right;
  bool artworkFlipDirectionPending = false;
  Timer? artworkFlipDirectionTimer;
  final List<String> _artworkHistory = [];
  int _artworkHistoryIndex = -1;

  double? _volumeDrag;
  int? _optimisticVolume;
  int? _lastAudibleVolume;
  Timer? _volumeOptimisticTimer;

  FocusNode get _progressFocus =>
      widget.progressFocusNode ?? _fallbackProgressFocus;

  FocusNode get _menuFocus =>
      widget.menuFocusNode ?? widget.settingsFocusNode ?? _fallbackMenuFocus;

  FocusNode get _volumeFocus => widget.volumeFocusNode ?? _fallbackVolumeFocus;

  bool get _reduceMotion =>
      MediaQuery.maybeOf(context)?.disableAnimations ?? false;

  PlaybackControls get _controls => widget.state.controls;

  int get _durationMs => math.max(0, widget.state.playback.durationMs ?? 0);

  bool get _hasPlayback {
    final playback = widget.state.playback;
    return playback.streamActive ||
        (playback.protocol?.trim().isNotEmpty ?? false) ||
        (playback.mediaUrl?.trim().isNotEmpty ?? false) ||
        (playback.title?.trim().isNotEmpty ?? false) ||
        (playback.artist?.trim().isNotEmpty ?? false) ||
        playback.durationMs != null;
  }

  bool _hasDisplayableLyricsFor(PlaybackSnapshot playback) {
    if (_isAirPlayProtocol(playback) && _airPlayTitleLyrics) return true;
    final lyrics = playback.lyrics;
    return playback.lyricsLoading || (lyrics != null && lyrics.hasLyrics);
  }

  bool get _hasDisplayableLyrics =>
      _hasDisplayableLyricsFor(widget.state.playback);

  bool _isAirPlayProtocol(PlaybackSnapshot playback) =>
      (playback.protocol ?? '').toLowerCase().contains('airplay');

  void _observeAirPlayTitle(PlaybackSnapshot playback) {
    final artistField = playback.artist ?? '';
    final titleSender = _airPlayArtistSeparators.any(artistField.contains);
    if (!_isAirPlayProtocol(playback) ||
        playback.lyrics?.hasLyrics == true ||
        !titleSender) {
      _airPlayTitleCaptures.clear();
      _airPlayTitleLyrics = false;
      _lastAirPlayTitle = null;
      _lastAirPlayArtist = null;
      _lastAirPlayAlbum = null;
      return;
    }
    final artist = playback.artist?.trim();
    final album = playback.album?.trim();
    if (artist != _lastAirPlayArtist ||
        album != _lastAirPlayAlbum ||
        playback.trackIdentity != _lastAirPlayId ||
        playback.sourceEpoch != _lastAirPlayEpoch) {
      _lastAirPlayId = playback.trackIdentity;
      _lastAirPlayEpoch = playback.sourceEpoch;
      // New track: restart the title/lyrics history.
      _airPlayTitleCaptures.clear();
      _airPlayTitleLyrics = false;
      _lastAirPlayArtist = artist;
      _lastAirPlayAlbum = album;
      _lastAirPlayTitle = null;
    }
    final title = playback.title?.trim();
    if (title == null || title.isEmpty || title == _lastAirPlayTitle) return;
    _lastAirPlayTitle = title;
    if (_airPlayTitleCaptures.isEmpty ||
        _airPlayTitleCaptures.last.text != title) {
      _airPlayTitleCaptures.add(_AirPlayTitleCapture(title));
      if (_airPlayTitleCaptures.length > 400) {
        _airPlayTitleCaptures.removeAt(0);
      }
    }
    // Three distinct changes is enough to distinguish a lyric line stream from
    // a normal static title. The first one may be the song name.
    if (_airPlayTitleCaptures.length >= 3) {
      _airPlayTitleLyrics = true;
    }
  }

  /// Protocols such as some AirPlay senders only deliver the current line.
  /// Keep a short bounded history keyed by the current playback session; never
  /// invent future lines or word timestamps.
  void _observeStreamLyrics(PlaybackSnapshot playback) {
    // An AirPlay epoch may contain several songs, even without a DMAP item ID.
    final session = playback.lyrics?.origin == 'airplay_title'
        ? '${_trackKeyOf(playback)}\u001f${playback.artist}\u001f${playback.title}'
        : _trackKeyOf(playback);
    if (_streamSessionKey != session) {
      _streamSessionKey = session;
      _streamLyrics.clear();
      _streamLastSignature = null;
    }
    final lyrics = playback.lyrics;
    if (lyrics == null || lyrics.synced || lyrics.lines.length > 1) {
      // Full timeline/static document: the normal LyricsView owns display.
      _streamLyrics.clear();
      _streamLastSignature = null;
      return;
    }
    final line = lyrics.lines
        .where((candidate) => !candidate.isBlank)
        .map((candidate) => candidate.text.trim())
        .where((text) => text.isNotEmpty)
        .firstOrNull;
    final source = lyrics.lines
        .where((candidate) => !candidate.isBlank)
        .firstOrNull;
    if (line == null || source == null) return;
    final signature = '${source.startMs}|$line';
    if (signature == _streamLastSignature) return;
    _streamLastSignature = signature;
    _streamLyrics.add(source);
    if (_streamLyrics.length > 7) {
      _streamLyrics.removeRange(0, _streamLyrics.length - 7);
    }
  }

  List<LyricLine> _streamHistoryFor(PlaybackSnapshot playback) {
    if (_isAirPlayProtocol(playback) && _airPlayTitleLyrics) {
      return _airPlayTitleCaptures
          .map((capture) => capture.text.trim())
          .where((text) => text.isNotEmpty)
          .map((text) => LyricLine(text: text))
          .toList(growable: false);
    }
    final lyrics = playback.lyrics;
    if (lyrics != null &&
        !lyrics.synced &&
        lyrics.lines.length <= 1 &&
        _streamLyrics.isNotEmpty) {
      return List<LyricLine>.unmodifiable(_streamLyrics);
    }
    return const <LyricLine>[];
  }

  bool _isStreamingLyrics(PlaybackSnapshot playback) {
    if (_isAirPlayProtocol(playback) && _airPlayTitleLyrics) return true;
    final lyrics = playback.lyrics;
    return lyrics != null &&
        !lyrics.synced &&
        lyrics.lines.length <= 1 &&
        _streamLyrics.isNotEmpty;
  }

  LyricsDocument? _effectiveLyricsFor(PlaybackSnapshot playback) {
    if (_isAirPlayProtocol(playback) && _airPlayTitleLyrics) {
      return LyricsDocument(
        origin: 'airplay_title',
        synced: false,
        lines: _airPlayTitleCaptures
            .map((capture) => LyricLine(text: capture.text))
            .toList(growable: false),
      );
    }
    return playback.lyrics;
  }

  /// Some senders append a composer marker ("作曲", "Composer") to the artist
  /// field. The player shows the performer only.
  String? _cleanArtist(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    var cleaned = value
        .replaceAll(
          RegExp(r'\s*[·•|｜/]\s*(作曲|Composer)\s*$', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'^\s*(作曲|Composer)\s*[·•|｜/]?\s*', caseSensitive: false),
          '',
        )
        .trim();
    if (cleaned.isEmpty) cleaned = value;
    return cleaned;
  }

  (String, String?) _displayMetadata(PlaybackSnapshot playback) {
    if (!_isAirPlayProtocol(playback) || !_airPlayTitleLyrics) {
      final title = playback.title?.trim();
      final artist = playback.artist?.trim();
      return (
        title != null && title.isNotEmpty ? title : '暂无音乐',
        artist != null && artist.isNotEmpty ? artist : null,
      );
    }
    // In AirPlay title-as-lyrics mode the title is a lyric line and artist is
    // normally "song name - composer". Prefer the song name for line one and
    // keep the remaining composer text as line two.
    final artist = playback.artist?.trim();
    if (artist == null || artist.isEmpty) {
      final album = playback.album?.trim();
      return (album != null && album.isNotEmpty ? album : 'AirPlay', null);
    }
    for (final separator in _airPlayArtistSeparators) {
      final index = artist.indexOf(separator);
      if (index > 0 && index < artist.length - separator.length) {
        final title = artist.substring(0, index).trim();
        final rest = artist.substring(index + separator.length).trim();
        if (title.isNotEmpty) {
          return (title, rest.isEmpty ? null : rest);
        }
      }
    }
    return (artist, null);
  }

  bool get _lyricsToggleVisible => _hasDisplayableLyrics;

  /// Two-column lyrics layout: only when lyrics are available and the
  /// user has not hidden them. While loading we keep the two-column shimmer
  /// placeholder even if the user had hidden lyrics before.
  bool get _showLyricsLayout =>
      _hasDisplayableLyrics &&
      (widget.state.playback.lyricsLoading || _lyricsVisible);

  String _trackKeyOf(PlaybackSnapshot playback) {
    final identity = playback.trackIdentity?.trim();
    if (identity != null && identity.isNotEmpty) return identity;
    final epoch = playback.sourceEpoch;
    if (epoch != null) return 'epoch:$epoch';
    return '${playback.protocol ?? ''}\u001f${playback.title ?? ''}'
        '\u001f${playback.artist ?? ''}\u001f${playback.mediaUrl ?? ''}';
  }

  bool get _playEnabled => _hasPlayback && _controls.playPause;

  bool get _previousEnabled => _hasPlayback && _controls.previous;

  bool get _nextEnabled => _hasPlayback && _controls.next;

  bool get _seekable => _durationMs > 0 && _controls.seek;

  bool get _menuVisible =>
      widget.onOpenMenu != null ||
      widget.menuFocusNode != null ||
      widget.settingsFocusNode != null;

  @override
  void initState() {
    super.initState();
    _lastTrackKey = _trackKeyOf(widget.state.playback);
    _anchorProgress(widget.state.playback.positionMs);
    _observeAirPlayTitle(widget.state.playback);
    _observeStreamLyrics(widget.state.playback);
    _progressTicker = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _tickProgress(),
    );
    final identity = _artworkHistoryIdentity(widget);
    if (identity != null) {
      _artworkHistory.add(identity);
      _artworkHistoryIndex = 0;
    }
  }

  @override
  void didUpdateWidget(covariant PlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // CoreEvent::Volume read-back: once the host echoes the committed value we
    // can drop the optimistic override immediately (same value => no visual
    // jump). A different read-back is ignored until the optimistic window ends
    // so the thumb does not fight the echo mid-gesture.
    final optimistic = _optimisticVolume;
    final externalPercent = widget.state.playback.volumePercent;
    if (optimistic != null &&
        externalPercent != null &&
        externalPercent.clamp(0, 100) == optimistic) {
      _volumeOptimisticTimer?.cancel();
      _volumeOptimisticTimer = null;
      _optimisticVolume = null;
    }
    _observeAirPlayTitle(widget.state.playback);
    _observeStreamLyrics(widget.state.playback);
    final nextTrackKey = _trackKeyOf(widget.state.playback);
    final previousHadLyrics = _hasDisplayableLyricsFor(
      oldWidget.state.playback,
    );
    final nextHasLyrics = _hasDisplayableLyricsFor(widget.state.playback);
    if (nextTrackKey != _lastTrackKey ||
        (!previousHadLyrics && nextHasLyrics)) {
      // New track/source or lyrics became available: show them by default.
      _lyricsVisible = true;
    }
    _lastTrackKey = nextTrackKey;
    final sourceChanged = widget.artworkSource != oldWidget.artworkSource;
    final hasSource = widget.artworkSource?.trim().isNotEmpty ?? false;
    // Metadata identity is only a fallback for sources without artwork bytes
    // (tests/legacy channels). With a real source, only a source change flips.
    final artworkTransitionChanged =
        sourceChanged ||
        (!hasSource && widget.artworkIdentity != oldWidget.artworkIdentity);
    if (artworkTransitionChanged) {
      final identity = _artworkHistoryIdentity(widget);
      if (artworkFlipDirectionPending) {
        if (identity != null) {
          _recordArtworkDirection(identity, artworkFlipDirection);
        }
      } else {
        final reportedDirection =
            switch (widget.state.playback.trackChangeDirection) {
              TrackChangeDirection.previous => ArtworkFlipDirection.right,
              TrackChangeDirection.next => ArtworkFlipDirection.left,
              null => null,
            };
        artworkFlipDirection =
            reportedDirection ??
            (identity == null
                ? ArtworkFlipDirection.left
                : _inferArtworkDirection(identity));
        if (identity != null && reportedDirection != null) {
          _recordArtworkDirection(identity, reportedDirection);
        }
      }
      artworkFlipDirectionPending = false;
      artworkFlipDirectionTimer?.cancel();
    }
    _updateProgress(oldWidget.state.playback, widget.state.playback);
  }

  bool get _isAirPlayPlayback => _isAirPlayProtocol(widget.state.playback);

  void _anchorProgress(int position) {
    _progressAnchorMs = position;
    _progressElapsed.reset();
    _displayedPositionMs = position;
  }

  void _updateProgress(PlaybackSnapshot old, PlaybackSnapshot next) {
    // Without an item ID a sender can update the title with each lyric.
    // Only compare fallback titles when they represent actual song names.
    bool hasSongTitle(PlaybackSnapshot p) =>
        !_isAirPlayProtocol(p) ||
        p.lyrics?.origin == 'airplay_title' ||
        !_airPlayArtistSeparators.any((p.artist ?? '').contains);
    final changedTrack =
        old.protocol != next.protocol ||
        old.sourceEpoch != next.sourceEpoch ||
        (old.trackIdentity != null && next.trackIdentity != null
            ? old.trackIdentity != next.trackIdentity
            : old.title != next.title &&
                  hasSongTitle(old) &&
                  hasSongTitle(next));
    if (changedTrack) {
      pendingSeekTimer?.cancel();
      pendingSeekTargetMs = null;
      seeking = false;
      seekPositionMs = null;
      _anchorProgress(next.positionMs);
      return;
    }
    if (seeking) return;
    final updated = next.positionMs != old.positionMs;
    final pending = pendingSeekTargetMs;
    if (pending != null) {
      final expected = _isAirPlayPlayback ? _displayedPositionMs : pending;
      if (!updated ||
          ((next.positionMs - pending).abs() > _progressToleranceMs &&
              (next.positionMs - expected).abs() > _progressToleranceMs)) {
        if (next.isPlaying != old.isPlaying) {
          _anchorProgress(_displayedPositionMs);
        }
        return;
      }
      pendingSeekTimer?.cancel();
      pendingSeekTargetMs = null;
    }
    if (updated) {
      final previous = _displayedPositionMs;
      _anchorProgress(next.positionMs);
      // A slightly late clock sample can lag the interpolated display. Hold
      // the visible position until the new anchor catches up.
      if (_isAirPlayPlayback &&
          old.isPlaying &&
          next.isPlaying &&
          previous > next.positionMs &&
          previous - next.positionMs <= _progressToleranceMs) {
        _displayedPositionMs = previous;
      }
    } else if (next.isPlaying != old.isPlaying) {
      _anchorProgress(_displayedPositionMs);
    }
  }

  void _tickProgress() {
    final playback = widget.state.playback;
    if (!mounted || !playback.isPlaying || !_isAirPlayPlayback || seeking) {
      return;
    }
    final next = airPlayInterpolatedPositionMs(
      anchorMs: _progressAnchorMs,
      elapsed: _progressElapsed.elapsed,
      durationMs: playback.durationMs,
    );
    if (next - _displayedPositionMs >= 100) {
      setState(() => _displayedPositionMs = next);
    }
  }

  int get _visiblePositionMs {
    if (seeking || (!_isAirPlayPlayback && pendingSeekTargetMs != null)) {
      return (seekPositionMs ?? widget.state.playback.positionMs).round();
    }
    return _isAirPlayPlayback
        ? _displayedPositionMs
        : widget.state.playback.positionMs;
  }

  @override
  void dispose() {
    pendingSeekTimer?.cancel();
    _progressTicker?.cancel();
    artworkFlipDirectionTimer?.cancel();
    _volumeOptimisticTimer?.cancel();
    _fallbackProgressFocus.dispose();
    _fallbackMenuFocus.dispose();
    _previousFocus.dispose();
    _playPauseFocus.dispose();
    _nextFocus.dispose();
    _fallbackVolumeFocus.dispose();
    _muteFocus.dispose();
    _previousPressed.dispose();
    _playPausePressed.dispose();
    _nextPressed.dispose();
    _menuPressed.dispose();
    _lyricsToggleFocus.dispose();
    _lyricsTogglePressed.dispose();
    super.dispose();
  }

  String? _artworkHistoryIdentity(PlayerView view) {
    // Prefer the actual artwork source fingerprint. Metadata identities change
    // on every now-playing update (AirPlay especially) even when the cover
    // image is identical, which must not rotate/flip the artwork.
    final source = view.artworkSource?.trim();
    final identity = (source != null && source.isNotEmpty)
        ? source
        : view.artworkIdentity?.trim();
    if (identity == null || identity.isEmpty) return null;
    return identity;
  }

  /// Identity handed to [ArtworkCard]: follows the actual image source when
  /// present, so metadata-only updates never trigger a flip.
  String? get _artworkCardIdentity {
    final source = widget.artworkSource?.trim();
    if (source != null && source.isNotEmpty) return source;
    return widget.artworkIdentity;
  }

  ArtworkFlipDirection _inferArtworkDirection(String identity) {
    if (_artworkHistoryIndex < 0 || _artworkHistory.isEmpty) {
      _artworkHistory
        ..clear()
        ..add(identity);
      _artworkHistoryIndex = 0;
      return ArtworkFlipDirection.left;
    }

    for (var index = _artworkHistoryIndex - 1; index >= 0; index--) {
      if (_artworkHistory[index] == identity) {
        _artworkHistoryIndex = index;
        return ArtworkFlipDirection.right;
      }
    }
    for (
      var index = _artworkHistoryIndex + 1;
      index < _artworkHistory.length;
      index++
    ) {
      if (_artworkHistory[index] == identity) {
        _artworkHistoryIndex = index;
        return ArtworkFlipDirection.left;
      }
    }

    _recordArtworkDirection(identity, ArtworkFlipDirection.left);
    return ArtworkFlipDirection.left;
  }

  void _recordArtworkDirection(
    String identity,
    ArtworkFlipDirection direction,
  ) {
    if (_artworkHistoryIndex < 0 || _artworkHistory.isEmpty) {
      _artworkHistory
        ..clear()
        ..add(identity);
      _artworkHistoryIndex = 0;
      return;
    }
    if (_artworkHistory[_artworkHistoryIndex] == identity) return;

    if (direction == ArtworkFlipDirection.right) {
      if (_artworkHistoryIndex > 0 &&
          _artworkHistory[_artworkHistoryIndex - 1] == identity) {
        _artworkHistoryIndex--;
      } else {
        _artworkHistory.insert(_artworkHistoryIndex, identity);
      }
    } else if (_artworkHistoryIndex + 1 < _artworkHistory.length &&
        _artworkHistory[_artworkHistoryIndex + 1] == identity) {
      _artworkHistoryIndex++;
    } else {
      _artworkHistory.removeRange(
        _artworkHistoryIndex + 1,
        _artworkHistory.length,
      );
      _artworkHistory.add(identity);
      _artworkHistoryIndex++;
    }

    const maximumHistoryLength = 32;
    if (_artworkHistory.length > maximumHistoryLength) {
      final overflow = _artworkHistory.length - maximumHistoryLength;
      _artworkHistory.removeRange(0, overflow);
      _artworkHistoryIndex = (_artworkHistoryIndex - overflow).clamp(
        0,
        _artworkHistory.length - 1,
      );
    }
  }

  @override
  Widget build(BuildContext context) => _liquid21PlayerLayout();

  // ------------------------------------------------------------------
  // Top bar
  // ------------------------------------------------------------------

  void _toggleLyricsVisibility() {
    if (!_lyricsToggleVisible) return;
    setState(() => _lyricsVisible = !_lyricsVisible);
  }

  Widget _chip(String text) => FrostedGlass(
    level: GlassLevel.card,
    borderRadius: 999,

    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        color: FusionGlassColors.supportingText,
        fontWeight: FusionTypography.mediumFontWeight,
        fontVariations: FusionTypography.medium,
      ),
    ),
  );

  // ------------------------------------------------------------------
  // 21:9 two-column layout (left glass player, right immersive lyrics)
  // ------------------------------------------------------------------

  Widget _liquid21PlayerLayout() {
    final showLyrics = _showLyricsLayout;
    return Column(
      children: [
        _liquid21TopBar(),
        Expanded(
          child: ClipRect(
            child: AnimatedSwitcher(
              key: const ValueKey('player-body-switcher'),
              duration: _reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 300),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.expand,
                children: [if (!showLyrics) ...previous, ?current],
              ),
              child: KeyedSubtree(
                key: ValueKey<bool>(showLyrics),
                child: showLyrics
                    ? _liquid21LyricsStage()
                    : _liquid21NoLyricsStage(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  ({double left, double gap, double right}) _liquid21PanelWidths(
    Size available,
  ) {
    final left = available.width * .47;
    final gap = (available.width * .022).clamp(12.0, 28.0).toDouble();
    return (
      left: left,
      gap: gap,
      right: math.max(0, available.width - left - gap),
    );
  }

  Widget _liquid21LyricsStage() => LayoutBuilder(
    key: const ValueKey('player-layout-horizontal'),
    builder: (context, content) {
      if (content.maxHeight > content.maxWidth) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              Expanded(child: _liquid21PlayerPanel()),
              Expanded(
                child: _lyricsColumn(
                  activeFontSize: 24,
                  inactiveFontSize: 16,
                  alignCenter: true,
                ),
              ),
            ],
          ),
        );
      }
      final cappedWidth =
          (content.maxWidth > 1400
                  ? math.min(content.maxWidth, 1600)
                  : content.maxWidth)
              .toDouble();
      final widths = _liquid21PanelWidths(Size(cappedWidth, content.maxHeight));
      final gap = widths.gap;
      final leftWidth = widths.left;
      final rightWidth = widths.right;
      // Lyrics grow with the stage: .042 (was .038) plus a 48 cap gives wide
      // TV/desktop windows a more legible current line without changing the
      // common 980x420 size, where the 21 floor still wins.
      final activeFont = (rightWidth * .042).clamp(21.0, 48.0).toDouble();
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 20, 10),
        child: Center(
          child: SizedBox(
            width: cappedWidth,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: leftWidth, child: _liquid21PlayerPanel()),
                SizedBox(width: gap),
                Expanded(
                  child: _lyricsColumn(
                    activeFontSize: activeFont,
                    inactiveFontSize: activeFont * .63,
                    alignCenter: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _liquid21PlayerPanel() => LayoutBuilder(
    builder: (context, constraints) {
      final panelWidth = constraints.maxWidth;
      final panelHeight = constraints.maxHeight;
      final compact = panelHeight < 560 || panelWidth < 300;
      final room = ((panelHeight - 380) / 120).clamp(0.0, 1.0);
      final padding = compact ? 8.0 : 16.0;
      final playback = widget.state.playback;
      final (title, artist) = _displayMetadata(playback);
      final artistLine = _cleanArtist(artist);
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: padding,
          vertical: compact ? 2 + 6 * room : padding,
        ),
        child: Column(
          key: const ValueKey('player-controls-column'),
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: LayoutBuilder(
                builder: (context, space) {
                  final size = math.min(
                    space.maxHeight,
                    math.min(space.maxWidth, panelHeight * (.47 - .03 * room)),
                  );
                  return _breathingArtwork(
                    size: size,
                    child: _artworkCard(size, radius: size * .10),
                  );
                },
              ),
            ),
            SizedBox(height: compact ? 6 : 12),
            Text(
              title,
              maxLines: compact ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: compact ? 18 : 24,
                height: 1.12,
                color: Colors.white,
                fontWeight: FusionTypography.semiBoldFontWeight,
                fontVariations: FusionTypography.semiBold,
              ),
            ),
            if (artistLine != null && artistLine.isNotEmpty)
              Text(
                artistLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: compact ? 11 : 14,
                  color: FusionGlassColors.supportingText,
                ),
              ),
            SizedBox(height: compact ? 1 : 4),
            SizedBox(
              width: (panelWidth * .68).clamp(210.0, 560.0),
              child: _playbackControls(
                compact: compact,
                gap: compact ? 2 + 5 * room : 12,
                fillVolumeWidth: true,
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _liquid21Volume({required bool compact, required double height}) {
    final percent = (_displayVolume * 100).round();
    final icon = percent == 0
        ? Icons.volume_off_rounded
        : (percent < 50 ? Icons.volume_down_rounded : Icons.volume_up_rounded);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: compact
            ? 360
            : (MediaQuery.sizeOf(context).width >= 1500 ? 560 : 460),
      ),
      child: SizedBox(
        key: const ValueKey('player-volume-capsule'),
        height: height,
        child: FrostedGlass(
          borderRadius: 999,
          padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 10),
          child: Row(
            children: [
              _tooltip(
                percent == 0 ? '取消静音' : '静音',
                RemoteFocusFrame(
                  enabled: widget.volumeEnabled,
                  focusNode: _muteFocus,
                  onActivate: widget.volumeEnabled ? _toggleMute : null,
                  borderColor: Colors.white,
                  shape: const G2ContinuousBorder(radius: 999),
                  shortcuts: <ShortcutActivator, Intent>{
                    const SingleActivator(LogicalKeyboardKey.arrowRight):
                        const DirectionalFocusIntent(TraversalDirection.right),
                    const SingleActivator(LogicalKeyboardKey.arrowUp):
                        const DirectionalFocusIntent(TraversalDirection.up),
                  },
                  actions: <Type, Action<Intent>>{
                    DirectionalFocusIntent:
                        CallbackAction<DirectionalFocusIntent>(
                          onInvoke: (intent) {
                            switch (intent.direction) {
                              case TraversalDirection.right:
                                _volumeFocus.requestFocus();
                              case TraversalDirection.up:
                                if (_playEnabled) {
                                  _playPauseFocus.requestFocus();
                                }
                              default:
                                break;
                            }
                            return null;
                          },
                        ),
                  },
                  child: Semantics(
                    label: percent == 0 ? '取消静音' : '静音',
                    button: true,
                    child: SizedBox(
                      key: const ValueKey('volume-mute-button'),
                      width: compact ? 28 : 32,
                      height: height,
                      child: InkResponse(
                        onTap: widget.volumeEnabled ? _toggleMute : null,
                        radius: height / 2,
                        child: Center(
                          child: Icon(
                            icon,
                            size: compact ? 16 : 18,
                            color: FusionGlassColors.supportingText,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: RoundedProgressBar(
                  key: const ValueKey('volume-slider'),
                  value: _displayVolume,
                  enabled: widget.volumeEnabled,
                  seekEnabled: widget.volumeEnabled,
                  showThumb: true,
                  onChangeCancel: () => setState(() => _volumeDrag = null),
                  focusNode: _volumeFocus,
                  upFocusNode: _playEnabled ? _playPauseFocus : null,
                  downFocusNode: widget.volumeEnabled ? _muteFocus : null,
                  semanticsLabel: '音量',
                  semanticsValue: '$percent%',
                  focusBorderColor: Colors.white,
                  activeColor: Colors.white.withValues(alpha: .82),
                  inactiveColor: FusionGlassColors.inactiveRail,
                  onChanged: (value) => setState(() => _volumeDrag = value),
                  onChangeEnd: (value) => _commitVolume((value * 100).round()),
                ),
              ),
              SizedBox(width: compact ? 5 : 8),
              Text(
                '$percent',
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12,
                  color: FusionGlassColors.supportingText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _liquid21NoLyricsStage() => LayoutBuilder(
    key: const ValueKey('player-layout-horizontal'),
    builder: (context, content) {
      final compact = content.maxHeight < 360;
      final cappedWidth =
          (content.maxWidth > 1400
                  ? math.min(content.maxWidth, 1600)
                  : content.maxWidth)
              .toDouble();
      final groupWidth = math
          .min(cappedWidth * .82, 980.0)
          .clamp(math.min(cappedWidth, 360), cappedWidth)
          .toDouble();
      final stackVertically =
          cappedWidth < 560 || content.maxHeight > cappedWidth;
      // Make the cover the visual anchor without consuming control space.
      final cover = math
          .min(groupWidth * .39, content.maxHeight * (compact ? .72 : .76))
          .clamp(88.0, 420.0)
          .toDouble();
      return Padding(
        key: const ValueKey('player-centered-layout'),
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
        child: Center(
          child: SizedBox(
            width: groupWidth,
            child: stackVertically
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: LayoutBuilder(
                          builder: (context, available) {
                            // Measure the controls first. The cover can use the
                            // remaining height without pushing them off screen.
                            final side = math.min(
                              420.0,
                              math.min(
                                available.maxHeight,
                                available.maxWidth * .9,
                              ),
                            );
                            return _breathingArtwork(
                              size: side,
                              child: _artworkCard(side, radius: side * .10),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 20),
                      _liquid21InfoPanel(
                        compact: true,
                        dense: content.maxHeight < 330,
                      ),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Center(
                          child: _breathingArtwork(
                            size: cover,
                            child: _artworkCard(
                              cover,
                              radius: compact ? 20 : 26,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: compact ? 16 : 28),
                      Expanded(
                        flex: 6,
                        child: _liquid21InfoPanel(
                          compact: compact,
                          dense: content.maxHeight < 330,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      );
    },
  );

  Widget _liquid21InfoPanel({required bool compact, bool dense = false}) {
    final playback = widget.state.playback;
    final (title, artist) = _displayMetadata(playback);
    return Padding(
      padding: EdgeInsets.all(compact ? (dense ? 4 : 6) : 18),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            maxLines: compact ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 22 : 32,
              height: 1.1,
              color: Colors.white,
              fontWeight: FusionTypography.semiBoldFontWeight,
              fontVariations: FusionTypography.semiBold,
            ),
          ),
          if (artist != null && artist.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              _cleanArtist(artist) ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 12 : 15,
                color: FusionGlassColors.supportingText,
              ),
            ),
          ],
          SizedBox(height: dense ? 2 : (compact ? 6 : 20)),
          _playbackControls(
            fillVolumeWidth: true,
            compact: compact,
            gap: dense ? 7 : (compact ? 10 : 16),
          ),
        ],
      ),
    );
  }

  Widget _liquid21TopBar() {
    final protocol = playbackProtocolLabel(widget.state.playback.protocol);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 14, 2),
      child: Row(
        children: [
          if (protocol != null) _chip(protocol),
          const Spacer(),
          if (_lyricsToggleVisible)
            _liquidBarIconButton(
              key: const ValueKey('playback-lyrics-toggle-button'),
              focusNode: _lyricsToggleFocus,
              icon: _lyricsVisible
                  ? Icons.subtitles_rounded
                  : Icons.subtitles_off_rounded,
              semanticLabel: _lyricsVisible ? '隐藏歌词' : '显示歌词',
              onTap: _toggleLyricsVisibility,
              upFocusNode: null,
              leftFocusNode: null,
              rightFocusNode: _menuVisible ? _menuFocus : null,
              downFocusNode: _seekable ? _progressFocus : null,
            ),
          if (_menuVisible) ...[
            const SizedBox(width: 4),
            _hiddenMenuWhileOverlay(
              _liquidBarIconButton(
                key: const ValueKey('playback-menu-button'),
                focusNode: _menuFocus,
                icon: Icons.more_horiz_rounded,
                semanticLabel: '更多',
                onTap: widget.onOpenMenu,
                menuKey: widget.menuButtonKey,
                autofocus: true,
                leftFocusNode: _lyricsToggleVisible ? _lyricsToggleFocus : null,
                downFocusNode: _seekable ? _progressFocus : null,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _playbackControls({
    required bool compact,
    required double gap,
    bool fillVolumeWidth = false,
  }) {
    final playback = widget.state.playback;
    final duration = _durationMs;
    final position = _visiblePositionMs.clamp(
      0,
      duration == 0 ? playback.positionMs : duration,
    );
    final progress = duration > 0 ? position / duration : 0.0;
    const trackHeight = RoundedProgressBar.hitHeight;
    const labelFont = 12.0;
    final volumeHeight = compact
        ? (MediaQuery.sizeOf(context).height < 500 ? 28.0 : 30.0)
        : 40.0;
    final labelSpace = MediaQuery.textScalerOf(context).scale(labelFont);
    final inset = gap + labelSpace * .40;
    final volume = _liquid21Volume(compact: compact, height: volumeHeight);
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(end: progress),
              duration: _reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => RoundedProgressBar(
                key: const ValueKey('player-progress-bar'),
                value: value,
                enabled: duration > 0,
                seekEnabled: _seekable,
                showThumb: false,
                revealThumbOnHover: true,
                semanticsLabel: '播放进度',
                semanticsValue: duration > 0
                    ? '${_formatDuration(position)} / ${_formatDuration(duration)}'
                    : _formatDuration(position),
                onChangeCancel: () => setState(() {
                  seeking = false;
                  seekPositionMs = null;
                }),
                focusNode: _progressFocus,
                upFocusNode: _menuVisible ? _menuFocus : null,
                downFocusNode: _playEnabled ? _playPauseFocus : null,
                focusBorderColor: Colors.white,
                activeColor: Colors.white,
                inactiveColor: FusionGlassColors.inactiveRail,
                onChangeStart: (_) => setState(() {
                  seekPositionMs = _visiblePositionMs.toDouble();
                  pendingSeekTimer?.cancel();
                  pendingSeekTargetMs = null;
                  seeking = true;
                }),
                onChanged: (value) => setState(() {
                  seeking = true;
                  seekPositionMs = duration * value;
                }),
                onChangeEnd: (value) {
                  final target = (duration * value).round();
                  setState(() {
                    seeking = false;
                    seekPositionMs = target.toDouble();
                    pendingSeekTargetMs = target;
                    _anchorProgress(target);
                    pendingSeekTimer?.cancel();
                    pendingSeekTimer = Timer(const Duration(seconds: 5), () {
                      if (!mounted) return;
                      setState(() {
                        pendingSeekTargetMs = null;
                        _anchorProgress(widget.state.playback.positionMs);
                      });
                    });
                  });
                  widget.onSeek(target);
                },
              ),
            ),
            SizedBox(height: inset),
            Center(child: _liquidTransport(compact: compact)),
            // Equal distances from the transport center to the two track centers.
            SizedBox(height: inset + (trackHeight - volumeHeight) / 2),
            if (fillVolumeWidth) volume else Center(child: volume),
          ],
        ),
        Positioned(
          left: 0,
          right: 0,
          top: trackHeight / 2 + (compact ? 7 : 11),
          child: IgnorePointer(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _hasPlayback ? _formatDuration(position) : '0:00',
                  style: TextStyle(
                    fontSize: labelFont,
                    color: FusionGlassColors.supportingText,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  _hasPlayback
                      ? '-${_formatDuration(math.max(0, duration - position))}'
                      : '-0:00',
                  style: TextStyle(
                    fontSize: labelFont,
                    color: FusionGlassColors.supportingText,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _liquidTransport({required bool compact}) {
    final reduceMotion = _reduceMotion;
    final gap = SizedBox(width: compact ? 18 : 28);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ControlEntrance(
          index: 0,
          reduceMotion: reduceMotion,
          child: _liquidIconButton(
            key: const ValueKey('playback-previous-button'),
            focusNode: _previousFocus,
            icon: FusionIcons.previous,
            semanticLabel: '上一首',
            onTap: _previousEnabled
                ? () => _changeTrack(
                    PlaybackCommand.previous,
                    ArtworkFlipDirection.right,
                  )
                : null,
            rightFocusNode: _playEnabled
                ? _playPauseFocus
                : (_nextEnabled ? _nextFocus : _volumeFocus),
            compact: compact,
          ),
        ),
        gap,
        _ControlEntrance(
          index: 1,
          reduceMotion: reduceMotion,
          child: _playPauseButton(reduceMotion, compact: compact),
        ),
        gap,
        _ControlEntrance(
          index: 2,
          reduceMotion: reduceMotion,
          child: _liquidIconButton(
            key: const ValueKey('playback-next-button'),
            focusNode: _nextFocus,
            icon: FusionIcons.next,
            semanticLabel: '下一首',
            onTap: _nextEnabled
                ? () => _changeTrack(
                    PlaybackCommand.next,
                    ArtworkFlipDirection.left,
                  )
                : null,
            leftFocusNode: _playEnabled
                ? _playPauseFocus
                : (_previousEnabled ? _previousFocus : null),
            rightFocusNode: _volumeFocus,
            downFocusNode: _volumeFocus,
            compact: compact,
          ),
        ),
      ],
    );
  }

  Widget _liquidIconButton({
    required Key key,
    required FocusNode focusNode,
    required String icon,
    required String semanticLabel,
    required VoidCallback? onTap,
    FocusNode? leftFocusNode,
    FocusNode? rightFocusNode,
    FocusNode? upFocusNode,
    FocusNode? downFocusNode,
    required bool compact,
  }) {
    final tv = MediaQuery.sizeOf(context).width >= 1500;
    final size = compact ? 34.0 : (tv ? 56.0 : 44.0);
    // Compact phones shrink the glass to 34, but the tappable box never drops
    // below the 44 dp minimum.
    final hitSize = math.max(size, 44.0);
    return _tooltip(
      semanticLabel,
      AnimatedPressScale(
        key: key,
        enabled: onTap != null,
        externalPressed: focusNode == _previousFocus
            ? _previousPressed
            : _nextPressed,
        child: RemoteFocusFrame(
          focusNode: focusNode,
          enabled: onTap != null,
          onActivate: onTap,
          borderColor: Colors.white,
          shape: const CircleBorder(),
          shortcuts: <ShortcutActivator, Intent>{
            if (leftFocusNode != null)
              const SingleActivator(LogicalKeyboardKey.arrowLeft):
                  const DirectionalFocusIntent(TraversalDirection.left),
            if (rightFocusNode != null)
              const SingleActivator(LogicalKeyboardKey.arrowRight):
                  const DirectionalFocusIntent(TraversalDirection.right),
            if (upFocusNode != null)
              const SingleActivator(LogicalKeyboardKey.arrowUp):
                  const DirectionalFocusIntent(TraversalDirection.up),
            if (downFocusNode != null)
              const SingleActivator(LogicalKeyboardKey.arrowDown):
                  const DirectionalFocusIntent(TraversalDirection.down),
          },
          actions: <Type, Action<Intent>>{
            DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
              onInvoke: (intent) {
                switch (intent.direction) {
                  case TraversalDirection.left:
                    leftFocusNode?.requestFocus();
                  case TraversalDirection.right:
                    rightFocusNode?.requestFocus();
                  case TraversalDirection.up:
                    upFocusNode?.requestFocus();
                  case TraversalDirection.down:
                    downFocusNode?.requestFocus();
                }
                return null;
              },
            ),
          },
          child: Semantics(
            label: semanticLabel,
            button: true,
            child: SizedBox.square(
              dimension: hitSize,
              child: Material(
                color: Colors.transparent,
                child: InkResponse(
                  onTap: onTap,
                  radius: hitSize / 2,
                  child: Center(
                    child: SizedBox.square(
                      dimension: size,
                      child: FrostedGlass(
                        borderRadius: 999,
                        child: Center(
                          child: FusionVectorIcon(
                            icon,
                            size: compact ? 18 : 22,
                            color: Colors.white.withValues(
                              alpha: onTap == null ? .48 : .9,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hiddenMenuWhileOverlay(Widget child) {
    final hidden = widget.overlayOpen;
    final duration = _reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 140);
    return IgnorePointer(
      ignoring: hidden,
      child: ExcludeFocus(
        excluding: hidden,
        child: AnimatedOpacity(
          opacity: hidden ? 0 : 1,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: AnimatedScale(
            scale: hidden ? .86 : 1,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _liquidBarIconButton({
    required Key key,
    required FocusNode focusNode,
    required IconData icon,
    required String semanticLabel,
    required VoidCallback? onTap,
    GlobalKey? menuKey,
    FocusNode? downFocusNode,
    FocusNode? upFocusNode,
    FocusNode? leftFocusNode,
    FocusNode? rightFocusNode,
    bool autofocus = false,
  }) {
    const visualSize = 34.0;
    const hitSize = 44.0;
    final button = _tooltip(
      semanticLabel,
      RemoteFocusFrame(
        autofocus: autofocus,
        focusNode: focusNode,
        onActivate: onTap,
        borderColor: Colors.white,
        shape: const CircleBorder(),
        shortcuts: <ShortcutActivator, Intent>{
          if (downFocusNode != null)
            const SingleActivator(LogicalKeyboardKey.arrowDown):
                const DirectionalFocusIntent(TraversalDirection.down),
          if (upFocusNode != null)
            const SingleActivator(LogicalKeyboardKey.arrowUp):
                const DirectionalFocusIntent(TraversalDirection.up),
          if (leftFocusNode != null)
            const SingleActivator(LogicalKeyboardKey.arrowLeft):
                const DirectionalFocusIntent(TraversalDirection.left),
          if (rightFocusNode != null)
            const SingleActivator(LogicalKeyboardKey.arrowRight):
                const DirectionalFocusIntent(TraversalDirection.right),
        },
        actions: <Type, Action<Intent>>{
          DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
            onInvoke: (intent) {
              switch (intent.direction) {
                case TraversalDirection.down:
                  downFocusNode?.requestFocus();
                case TraversalDirection.up:
                  upFocusNode?.requestFocus();
                case TraversalDirection.left:
                  leftFocusNode?.requestFocus();
                case TraversalDirection.right:
                  rightFocusNode?.requestFocus();
              }
              return null;
            },
          ),
        },
        child: Semantics(
          label: semanticLabel,
          button: true,
          child: SizedBox.square(
            dimension: hitSize,
            child: Material(
              color: Colors.transparent,
              child: InkResponse(
                onTap: onTap,
                radius: hitSize / 2,
                child: Center(
                  child: SizedBox.square(
                    dimension: visualSize,
                    child: FrostedGlass(
                      borderRadius: 999,
                      child: Center(
                        child: Icon(
                          icon,
                          size: 19,
                          color: Colors.white.withValues(alpha: .90),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (menuKey != null) {
      return SizedBox.square(
        key: menuKey,
        dimension: hitSize,
        child: SizedBox.square(dimension: hitSize, key: key, child: button),
      );
    }
    return SizedBox.square(dimension: hitSize, key: key, child: button);
  }

  // ------------------------------------------------------------------
  // Main content
  // ------------------------------------------------------------------

  Widget _artworkCard(double size, {double radius = 26}) => FloatingAlbumArt(
    size: size,
    radius: radius,
    child: ArtworkCard(
      source: widget.artworkSource,
      size: size,
      hasPlayback: _hasPlayback,
      identity: _artworkCardIdentity,
      flipDirection: artworkFlipDirection,
    ),
  );

  Widget _breathingArtwork({required double size, required Widget child}) {
    final enabled = widget.state.playback.isPlaying && !_reduceMotion;
    return _ArtworkBreath(enabled: enabled, child: child);
  }

  /// Apple Music-style no-lyrics landscape: one large cover with the real
  /// transport/progress/volume column beside it. No empty lyrics column, and no
  /// bottom dock (the same inline controls are used when lyrics are present).

  /// Single-column centered layout used when no lyrics can be displayed:
  /// channel without lyrics (AirPlay), nothing provided this time, or the user
  /// hid the lyrics. It never shows a "waiting/loading" empty state.

  Widget _lyricsColumn({
    required double activeFontSize,
    required double inactiveFontSize,
    bool alignCenter = false,
  }) {
    final playback = widget.state.playback;
    final emptyCopy = lyricsEmptyCopyForChannel(
      playbackChannelForProtocol(playback.protocol),
    );
    if (_isStreamingLyrics(playback)) {
      final history = _streamHistoryFor(playback);
      return _StreamingLyricsView(
        key: const ValueKey('player-lyrics-view'),
        lines: history.length > 7
            ? history.sublist(history.length - 7)
            : history,
        activeFontSize: activeFontSize,
        reduceMotion: _reduceMotion,
      );
    }
    return LyricsView(
      key: const ValueKey('player-lyrics-view'),
      lyrics: _effectiveLyricsFor(playback),
      loading: playback.lyricsLoading,
      isPlaying: playback.isPlaying,
      positionMs: _visiblePositionMs,
      durationMs: playback.durationMs,
      trackKey: _trackKeyOf(playback),
      foreground: Colors.white,
      muted: FusionGlassColors.supportingText,
      activeColor: Colors.white,
      activeFontSize: activeFontSize,
      inactiveFontSize: inactiveFontSize,
      lineGap: (activeFontSize * .30).clamp(7.0, 13.0),
      textShadow: const [Shadow(blurRadius: 18, color: Color(0x66000000))],
      emptyTitle: emptyCopy.title,
      emptyDescription: emptyCopy.description,
      semanticLabel: '歌词',
    );
  }

  // ------------------------------------------------------------------
  // Shared transport pieces
  // ------------------------------------------------------------------

  // ------------------------------------------------------------------
  // Bottom dock
  // ------------------------------------------------------------------

  Widget _playPauseButton(bool reduceMotion, {required bool compact}) {
    final radius = compact ? 23.0 : 29.0;
    final short = MediaQuery.sizeOf(context).height < 400;
    final glyph = short ? 20.0 : (compact ? 24.0 : 30.0);
    final enabled = _playEnabled;
    final playing = widget.state.playback.isPlaying;
    final label = playing ? '暂停' : '播放';
    return _tooltip(
      label,
      Semantics(
        label: label,
        button: true,
        child: AnimatedPressScale(
          key: const ValueKey('playback-play-pause-button'),
          enabled: enabled,
          externalPressed: _playPausePressed,
          child: RemoteFocusFrame(
            enabled: enabled,
            focusNode: _playPauseFocus,
            onActivate: enabled
                ? () => widget.onPlayback(PlaybackCommand.playPause)
                : null,
            onPressChange: (pressed) => _playPausePressed.value = pressed,
            borderColor: Colors.white,
            shape: G2ContinuousBorder(radius: radius),
            shortcuts: <ShortcutActivator, Intent>{
              const SingleActivator(LogicalKeyboardKey.arrowUp):
                  const DirectionalFocusIntent(TraversalDirection.up),
              if (_previousEnabled)
                const SingleActivator(LogicalKeyboardKey.arrowLeft):
                    const DirectionalFocusIntent(TraversalDirection.left),
              if (_nextEnabled)
                const SingleActivator(LogicalKeyboardKey.arrowRight):
                    const DirectionalFocusIntent(TraversalDirection.right),
              const SingleActivator(LogicalKeyboardKey.arrowDown):
                  const DirectionalFocusIntent(TraversalDirection.down),
            },
            actions: <Type, Action<Intent>>{
              DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
                onInvoke: (intent) {
                  final target = switch (intent.direction) {
                    TraversalDirection.up =>
                      _lyricsToggleVisible
                          ? _lyricsToggleFocus
                          : (_seekable
                                ? _progressFocus
                                : (_menuVisible ? _menuFocus : null)),
                    TraversalDirection.left =>
                      _previousEnabled ? _previousFocus : null,
                    TraversalDirection.right =>
                      _nextEnabled ? _nextFocus : _volumeFocus,
                    TraversalDirection.down => _volumeFocus,
                  };
                  target?.requestFocus();
                  return null;
                },
              ),
            },
            child: AnimatedOpacity(
              opacity: enabled ? 1 : .45,
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              child: SizedBox.square(
                dimension: short
                    ? 48
                    : (compact
                          ? 60
                          : (MediaQuery.sizeOf(context).width >= 1500
                                ? 82
                                : 70)),
                // Reference design: the primary action is an opaque white disc.
                // Previous/next and the volume capsule use frosted glass.
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xF2FFFFFF),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .12),
                        blurRadius: 20,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkResponse(
                      onTap: enabled
                          ? () => widget.onPlayback(PlaybackCommand.playPause)
                          : null,
                      radius: 60,
                      child: Center(
                        child: AnimatedSwitcher(
                          duration: reduceMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 170),
                          switchInCurve: Curves.easeOutCubic,
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                                opacity: animation,
                                child: ScaleTransition(
                                  scale: Tween<double>(begin: .82, end: 1)
                                      .animate(
                                        CurvedAnimation(
                                          parent: animation,
                                          curve: Curves.easeOutCubic,
                                        ),
                                      ),
                                  child: child,
                                ),
                              ),
                          child: FusionVectorIcon(
                            widget.state.playback.isPlaying
                                ? FusionIcons.pause
                                : FusionIcons.play,
                            key: ValueKey<bool>(
                              widget.state.playback.isPlaying,
                            ),
                            size: glyph,
                            color: const Color(0xE61A1C22),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Volume
  // ------------------------------------------------------------------

  int get _externalVolume =>
      (widget.state.playback.volumePercent ?? 100).clamp(0, 100);

  double get _displayVolume {
    final drag = _volumeDrag;
    if (drag != null) return drag;
    final optimistic = _optimisticVolume;
    return ((optimistic ?? _externalVolume).clamp(0, 100)) / 100;
  }

  void _toggleMute() {
    final current = (_displayVolume * 100).round();
    if (current > 0) {
      _lastAudibleVolume = current;
      _applyVolume(0);
    } else {
      _applyVolume((_lastAudibleVolume ?? 100).clamp(1, 100));
    }
  }

  void _applyVolume(int percent) {
    final clamped = percent.clamp(0, 100);
    setState(() {
      _volumeDrag = null;
      _optimisticVolume = clamped;
    });
    _volumeOptimisticTimer?.cancel();
    _volumeOptimisticTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _optimisticVolume = null);
    });
    widget.onVolume(clamped);
  }

  /// Exactly one volume command per finished drag / mute toggle.
  void _commitVolume(int percent) {
    final clamped = percent.clamp(0, 100);
    // Drop duplicate commits for the value already in flight/applied (e.g.
    // tap-without-drag or an onChangeEnd after a RoundedProgressBar nudge).
    if (_volumeDrag == null &&
        _optimisticVolume != null &&
        _optimisticVolume == clamped) {
      return;
    }
    _applyVolume(clamped);
  }

  // ------------------------------------------------------------------
  // Artwork direction helpers
  // ------------------------------------------------------------------

  void _changeTrack(PlaybackCommand command, ArtworkFlipDirection direction) {
    setState(() {
      artworkFlipDirection = direction;
      artworkFlipDirectionPending = true;
    });
    artworkFlipDirectionTimer?.cancel();
    artworkFlipDirectionTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !artworkFlipDirectionPending) return;
      setState(() {
        artworkFlipDirection = ArtworkFlipDirection.right;
        artworkFlipDirectionPending = false;
      });
    });
    widget.onPlayback(command);
  }

  String _formatDuration(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}

// ----------------------------------------------------------------------
// Small internal widgets
// ----------------------------------------------------------------------

/// One-shot staggered entrance for transport controls.
class _ControlEntrance extends StatelessWidget {
  const _ControlEntrance({
    required this.index,
    required this.reduceMotion,
    required this.child,
  });

  final int index;
  final bool reduceMotion;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(begin: 0, end: 1),
    duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 300),
    curve: Interval(
      (index * .08).clamp(0.0, .6),
      1,
      curve: Curves.easeOutCubic,
    ),
    builder: (context, reveal, child) => Opacity(
      opacity: reveal,
      child: Transform.translate(
        offset: Offset(0, 5 * (1 - reveal)),
        child: child,
      ),
    ),
    child: child,
  );
}

/// Very light breathing scale for the artwork while playing (≤0.8%).
class _ArtworkBreath extends StatefulWidget {
  const _ArtworkBreath({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_ArtworkBreath> createState() => _ArtworkBreathState();
}

class _ArtworkBreathState extends State<_ArtworkBreath>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3200),
  );

  @override
  void initState() {
    super.initState();
    if (widget.enabled) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _ArtworkBreath oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled == oldWidget.enabled) return;
    if (widget.enabled) {
      _controller.repeat(reverse: true);
    } else {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, child) {
      final progress = widget.enabled
          ? Curves.easeInOut.transform(_controller.value)
          : 0.0;
      return Transform.scale(scale: 1 + .008 * progress, child: child);
    },
    child: widget.child,
  );
}

/// Bounded current-line stream used when the sender provides one lyric at a
/// time. Older lines drift up and fade; the newest line stays in the visual
/// focus area. No future lines are fabricated.
class _StreamingLyricsView extends StatelessWidget {
  const _StreamingLyricsView({
    super.key,
    required this.lines,
    required this.activeFontSize,
    required this.reduceMotion,
  });

  final List<LyricLine> lines;
  final double activeFontSize;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final visible = lines.length > 7 ? lines.sublist(lines.length - 7) : lines;
    return LayoutBuilder(
      builder: (context, constraints) {
        final children = <Widget>[];
        for (var index = 0; index < visible.length; index++) {
          final isCurrent = index == visible.length - 1;
          final age = visible.length - 1 - index;
          final opacity = isCurrent ? 1.0 : (.96 - age * .025).clamp(.86, .94);
          final fontSize = isCurrent
              ? activeFontSize
              : (activeFontSize * .62).clamp(13.0, 22.0);
          final duration = reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 260);
          children.add(
            AnimatedOpacity(
              key: ValueKey<String>(
                'stream-line-$index-${visible[index].text}',
              ),
              opacity: opacity,
              duration: duration,
              curve: Curves.easeOutCubic,
              child: AnimatedSlide(
                offset: isCurrent ? Offset.zero : const Offset(0, -.045),
                duration: duration,
                curve: Curves.easeOutCubic,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: isCurrent ? activeFontSize * .15 : 2,
                    bottom: isCurrent ? 2 : activeFontSize * .12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        visible[index].text,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: fontSize,
                          height: 1.22,
                          fontWeight: isCurrent
                              ? FusionTypography.semiBoldFontWeight
                              : FusionTypography.regularFontWeight,
                          fontVariations: isCurrent
                              ? FusionTypography.semiBold
                              : FusionTypography.regular,
                          shadows: const [
                            Shadow(blurRadius: 18, color: Color(0x66000000)),
                          ],
                        ),
                      ),
                      if ((visible[index].translation ?? '').trim().isNotEmpty)
                        Text(
                          visible[index].translation!.trim(),
                          style: TextStyle(
                            color: Colors.white.withValues(
                              alpha: isCurrent ? .96 : 1,
                            ),
                            fontSize: (fontSize * .58).clamp(11.0, 20.0),
                            height: 1.22,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Spacer(flex: 3),
              ...children,
              const Spacer(flex: 2),
            ],
          ),
        );
      },
    );
  }
}
