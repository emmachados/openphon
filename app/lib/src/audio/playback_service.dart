import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// File playback. The position runs on the wall clock and is corrected with
/// `getCurrentPosition()`: on Windows the plugin can drop its position events.
class PlaybackService {
  final AudioPlayer _player = AudioPlayer();

  /// Updated at about 60 Hz while playing.
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);
  final ValueNotifier<bool> playing = ValueNotifier(false);

  /// Playback rate, 1.0 = normal.
  final ValueNotifier<double> rate = ValueNotifier(1.0);

  /// Called when playback reaches its end; a pause does not count.
  VoidCallback? onFinished;

  final Stopwatch _sinceAnchor = Stopwatch();
  Duration _anchor = Duration.zero;
  Duration? _stopAt;
  Duration? _loopFrom;
  Duration _duration = Duration.zero;
  Timer? _frameTimer;
  Timer? _syncTimer;
  bool _disposed = false;

  /// [fallbackDuration] is used when the plugin reports none, as Media
  /// Foundation does for some WAVs.
  Future<void> load(String absolutePath, {Duration? fallbackDuration}) async {
    // No Android audio focus: on HyperOS (Xiaomi, Android 16) its callback
    // never completes and playback does not start.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await _player.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
    }
    // In the default mode the player cannot seek or play after the end.
    await _player.setReleaseMode(ReleaseMode.stop);
    await _player.setSourceDeviceFile(absolutePath);
    if (rate.value != 1.0) {
      await _player.setPlaybackRate(rate.value);
    }
    _duration = await _player.getDuration() ?? Duration.zero;
    if (_duration == Duration.zero && fallbackDuration != null) {
      _duration = fallbackDuration;
    }
    _setAnchor(Duration.zero);
    _publish(Duration.zero);
  }

  Duration get duration => _duration;

  /// Media time covered by [elapsed] of wall clock at [rate].
  static Duration scaledElapsed(Duration elapsed, double rate) =>
      Duration(microseconds: (elapsed.inMicroseconds * rate).round());

  /// Takes effect at once, also while playing.
  Future<void> setRate(double r) async {
    final clamped = r.clamp(0.25, 2.0).toDouble();
    if (playing.value) _setAnchor(position.value);
    rate.value = clamped;
    await _player.setPlaybackRate(clamped);
  }

  /// Plays from [from] (default: the current position) to [until] (default: the
  /// end). [loop] repeats a range that has an [until].
  Future<void> play({
    Duration? from,
    Duration? until,
    bool loop = false,
  }) async {
    _stopAt = until;
    _loopFrom = loop && until != null ? (from ?? Duration.zero) : null;
    if (from != null) {
      await _player.seek(from);
      _setAnchor(from);
      _publish(from);
    } else {
      _setAnchor(position.value);
    }
    await _player.resume();
    playing.value = true;
    _sinceAnchor.start();
    _frameTimer?.cancel();
    _frameTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _onFrame(),
    );
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _resync(),
    );
  }

  Future<void> pause() async {
    await _player.pause();
    await _stopTracking();
  }

  Future<void> seek(Duration to) async {
    await _player.seek(to);
    _setAnchor(to);
    _publish(to);
  }

  void _onFrame() {
    if (!playing.value) return;
    final now = _anchor + scaledElapsed(_sinceAnchor.elapsed, rate.value);
    final stopAt = _stopAt;
    if (stopAt != null && now >= stopAt) {
      final loopFrom = _loopFrom;
      if (loopFrom != null) {
        // Not awaited: the next resync corrects the seek latency.
        _player.seek(loopFrom);
        _setAnchor(loopFrom);
        _publish(loopFrom);
        return;
      }
      _player.pause();
      _stopTracking();
      _publish(stopAt);
      onFinished?.call();
      return;
    }
    if (_duration != Duration.zero && now >= _duration) {
      // Natural end; the plugin has stopped.
      _stopTracking();
      _publish(_duration);
      onFinished?.call();
      return;
    }
    _publish(now);
  }

  Future<void> _resync() async {
    if (!playing.value) return;
    try {
      final real = await _player.getCurrentPosition();
      if (real != null && playing.value && !_disposed) {
        _setAnchor(real);
      }
    } catch (_) {
      // Transient plugin error; keep interpolating.
    }
  }

  void _setAnchor(Duration at) {
    _anchor = at;
    _sinceAnchor
      ..reset()
      ..start();
  }

  Future<void> _stopTracking() async {
    playing.value = false;
    _frameTimer?.cancel();
    _syncTimer?.cancel();
    _sinceAnchor.stop();
    _stopAt = null;
    _loopFrom = null;
  }

  void _publish(Duration p) {
    if (_disposed) return;
    position.value = p > _duration && _duration != Duration.zero
        ? _duration
        : p;
  }

  Future<void> dispose() async {
    _disposed = true;
    _frameTimer?.cancel();
    _syncTimer?.cancel();
    await _player.dispose();
    position.dispose();
    playing.dispose();
    rate.dispose();
  }
}
