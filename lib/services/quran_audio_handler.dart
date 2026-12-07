import 'package:audio_service/audio_service.dart' as background;
import 'package:just_audio/just_audio.dart';

class QuranAudioHandler extends background.BaseAudioHandler {
  QuranAudioHandler(
    this._player, {
    required Future<void> Function() onNextSurah,
    required Future<void> Function() onPreviousSurah,
  }) : _onNextSurah = onNextSurah,
       _onPreviousSurah = onPreviousSurah {
    _player.playerStateStream.listen((_) => _broadcastState());
  }

  final AudioPlayer _player;
  final Future<void> Function() _onNextSurah;
  final Future<void> Function() _onPreviousSurah;

  void setCurrentSurah(background.MediaItem item) {
    mediaItem.add(item);
    queue.add([item]);
    _broadcastState();
  }

  void updateProgress({
    required Duration position,
    required Duration bufferedPosition,
  }) {
    playbackState.add(
      playbackState.value.copyWith(
        updatePosition: position,
        bufferedPosition: bufferedPosition,
        queueIndex: 0,
      ),
    );
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() async {
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => _onNextSurah();

  @override
  Future<void> skipToPrevious() => _onPreviousSurah();

  void _broadcastState() {
    final currentState = playbackState.value;
    final controls = [
      background.MediaControl.skipToPrevious,
      _player.playing
          ? background.MediaControl.pause
          : background.MediaControl.play,
      background.MediaControl.skipToNext,
    ];

    playbackState.add(
      background.PlaybackState(
        controls: controls,
        androidCompactActionIndices: const [0, 1, 2],
        systemActions: const <background.MediaAction>{},
        processingState: switch (_player.processingState) {
          ProcessingState.idle => background.AudioProcessingState.idle,
          ProcessingState.loading => background.AudioProcessingState.loading,
          ProcessingState.buffering =>
            background.AudioProcessingState.buffering,
          ProcessingState.ready => background.AudioProcessingState.ready,
          ProcessingState.completed =>
            background.AudioProcessingState.completed,
        },
        playing: _player.playing,
        updatePosition: currentState.updatePosition,
        bufferedPosition: currentState.bufferedPosition,
        speed: _player.speed,
        queueIndex: 0,
      ),
    );
  }
}
