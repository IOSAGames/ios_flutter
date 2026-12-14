import 'package:flutter/foundation.dart';

/// A host player should consume the current value on attach and listen for
/// changes. Only that player is affected. WebKit manages its own media.
final class MusicService {
  static final instance = MusicService();

  final _shouldPlay = ValueNotifier(false);
  final _pauses = <Object>{};
  bool _requested = false;

  ValueListenable<bool> get shouldPlay => _shouldPlay;
  bool get playbackRequested => _requested;
  bool get pausedByPlatform => _pauses.isNotEmpty;

  void setPlaybackRequested(bool value) {
    _requested = value;
    _update();
  }

  // A module can release only its own pause, including during disposal.
  void pauseFor(Object owner) {
    _pauses.add(owner);
    _update();
  }

  void resumeFor(Object owner) {
    _pauses.remove(owner);
    _update();
  }

  void _update() => _shouldPlay.value = _requested && !pausedByPlatform;
}
