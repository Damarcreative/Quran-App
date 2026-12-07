import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart' as background;
import 'package:just_audio_background/just_audio_background.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:synchronized/synchronized.dart';
import '../models/surah.dart';
import '../services/api_service.dart';
import '../services/murotal_download_service.dart';
import '../services/widget_service.dart';
import 'quran_audio_duration_service.dart';
import 'quran_audio_handler.dart';

enum RepeatMode { none, autoNext, repeatOne }

enum SurahOrder { ascending, descending }

class AudioService extends ChangeNotifier {
  static final AudioService _instance = AudioService._internal();
  factory AudioService() => _instance;
  AudioService._internal();

  final AudioPlayer _player = AudioPlayer();
  final Dio _dio = Dio();
  String? _localPath;

  final Map<String, Lock> _downloadLocks = {};
  final Lock _playlistLock = Lock();

  Surah? _currentSurah;
  int _currentAyah = 1;
  int _lastAddedAyah = 0;
  bool _isPlaying = false;
  bool _isBuffering = false;

  RepeatMode _repeatMode = RepeatMode.autoNext;
  SurahOrder _surahOrder = SurahOrder.ascending;

  final bool _isPlayingBismillah = false;
  bool _isCompletionHandled = false;
  bool _isChangingTrack = false;
  int _loadingOperationId = 0;
  Timer? _debounceTimer;
  int? _pendingSurahTarget;

  List<int> _customSurahSequence = [];

  ConcatenatingAudioSource? _playlist;
  bool _notificationPermissionRequested = false;
  QuranAudioHandler? _backgroundHandler;
  QuranAudioDurationService? _durationService;
  Uri? _mediaArtworkUri;

  static const String _qariName = 'Mishary Rashid Alafasy';

  Surah? get currentSurah => _currentSurah;
  int get currentAyah => _currentAyah;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;

  RepeatMode get repeatMode => _repeatMode;
  SurahOrder get surahOrder => _surahOrder;

  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;

  void toggleRepeatMode() {
    if (_repeatMode == RepeatMode.autoNext) {
      _repeatMode = RepeatMode.repeatOne;
    } else if (_repeatMode == RepeatMode.repeatOne) {
      _repeatMode = RepeatMode.none;
    } else {
      _repeatMode = RepeatMode.autoNext;
    }
    notifyListeners();
  }

  void toggleSurahOrder() {
    _surahOrder = _surahOrder == SurahOrder.ascending
        ? SurahOrder.descending
        : SurahOrder.ascending;
    notifyListeners();
  }

  void setCustomSurahSequence(List<int> sequence) {
    _customSurahSequence = sequence;
    notifyListeners();
  }

  void clearCustomSurahSequence() {
    _customSurahSequence = [];
    notifyListeners();
  }

  bool hasNextSurah() {
    if (_currentSurah == null) return false;

    if (_customSurahSequence.isNotEmpty) {
      final currentIndex = _customSurahSequence.indexOf(_currentSurah!.number);
      if (currentIndex == -1) return false;

      if (_surahOrder == SurahOrder.descending) {
        return currentIndex > 0;
      } else {
        return currentIndex < _customSurahSequence.length - 1;
      }
    }

    if (_surahOrder == SurahOrder.descending) {
      return _currentSurah!.number > 1;
    } else {
      return _currentSurah!.number < 114;
    }
  }

  bool hasPrevSurah() {
    if (_currentSurah == null) return false;

    if (_customSurahSequence.isNotEmpty) {
      final currentIndex = _customSurahSequence.indexOf(_currentSurah!.number);
      if (currentIndex == -1) return false;

      if (_surahOrder == SurahOrder.descending) {
        return currentIndex < _customSurahSequence.length - 1;
      } else {
        return currentIndex > 0;
      }
    }

    if (_surahOrder == SurahOrder.descending) {
      return _currentSurah!.number < 114;
    } else {
      return _currentSurah!.number > 1;
    }
  }

  void playNextSurah() => _queueSurahPlayback(1);

  void playPrevSurah() => _queueSurahPlayback(-1);

  int? _adjacentSurahNumber(int playbackDirection) {
    final currentNumber = _pendingSurahTarget ?? _currentSurah?.number;
    if (currentNumber == null) return null;

    final direction =
        playbackDirection * (_surahOrder == SurahOrder.ascending ? 1 : -1);
    if (_customSurahSequence.isNotEmpty) {
      final currentIndex = _customSurahSequence.indexOf(currentNumber);
      final targetIndex = currentIndex + direction;
      if (currentIndex == -1 ||
          targetIndex < 0 ||
          targetIndex >= _customSurahSequence.length) {
        return null;
      }
      return _customSurahSequence[targetIndex];
    }

    final targetNumber = currentNumber + direction;
    return targetNumber >= 1 && targetNumber <= 114 ? targetNumber : null;
  }

  void _queueSurahPlayback(int playbackDirection) {
    final target = _adjacentSurahNumber(playbackDirection);
    if (target == null) return;

    _pendingSurahTarget = target;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      final nextTarget = _pendingSurahTarget;
      _pendingSurahTarget = null;
      if (nextTarget != null) _loadAndPlaySurah(nextTarget);
    });
  }

  Future<void> _playAdjacentSurah(int playbackDirection) async {
    final target = _adjacentSurahNumber(playbackDirection);
    if (target == null) return;

    _debounceTimer?.cancel();
    _pendingSurahTarget = null;
    await _loadAndPlaySurah(target);
  }

  Future<void> initializeBackgroundPlayback() async {
    if (_backgroundHandler != null) return;

    _durationService ??= await QuranAudioDurationService.load();
    await _prepareMediaArtwork();
    final handler = QuranAudioHandler(
      _player,
      onNextSurah: skipToNextSurah,
      onPreviousSurah: skipToPreviousSurah,
    );
    await background.AudioService.init<QuranAudioHandler>(
      builder: () => handler,
      config: const background.AudioServiceConfig(
        androidNotificationChannelId: 'com.damarcreative.quran.audio',
        androidNotificationChannelName: 'Quran audio playback',
        androidNotificationOngoing: true,
        androidNotificationIcon: 'mipmap/launcher_icon',
      ),
    );
    _backgroundHandler = handler;
    if (_currentSurah case final surah?) {
      _publishCurrentSurah(surah);
    }
  }

  void _publishCurrentSurah(Surah surah) {
    _backgroundHandler?.setCurrentSurah(
      MediaItem(
        id: 'surah-${surah.number}',
        title: surah.name,
        artist: _qariName,
        artUri: _mediaArtworkUri,
        duration: _durationService?.durationForTrack(surah.number),
      ),
    );
  }

  Future<void> _prepareMediaArtwork() async {
    if (_mediaArtworkUri != null) return;

    final directory = await getApplicationSupportDirectory();
    final artwork = File('${directory.path}/quran_media_artwork.png');
    if (!await artwork.exists()) {
      final data = await rootBundle.load('assets/icon_with_background.png');
      await artwork.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    _mediaArtworkUri = artwork.uri;
  }

  Future<void> init() async {
    if (_localPath != null) return;
    final dir = await getApplicationDocumentsDirectory();
    _localPath = '${dir.path}/audio';
    await Directory(_localPath!).create(recursive: true);

    _player.playerStateStream.listen((state) {
      _isPlaying = state.playing;
      _isBuffering =
          state.processingState == ProcessingState.buffering ||
          state.processingState == ProcessingState.loading;

      notifyListeners();
    });

    _player.positionStream.listen((position) {
      _publishPlaybackProgress(position, _player.bufferedPosition);
    });

    _player.bufferedPositionStream.listen((bufferedPosition) {
      _publishPlaybackProgress(_player.position, bufferedPosition);
    });

    _player.currentIndexStream.listen((index) {
      if (index != null && _playlist != null && index < _playlist!.length) {
        final source = _playlist!.children[index] as UriAudioSource;
        if (source.tag is MediaItem) {
          final newAyah = (source.tag as MediaItem).extras?['ayahNumber'];
          if (newAyah is int && newAyah >= 0 && _currentAyah != newAyah) {
            _currentAyah = newAyah;
            _publishPlaybackProgress(
              _player.position,
              _player.bufferedPosition,
            );
            notifyListeners();
            _maintainPlaylistQueue();
          }
        }
      }
    });

    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        if (!_isChangingTrack && !_isCompletionHandled) {
          _isCompletionHandled = true;
          _handleSurahCompletion();
        }
      } else if (state.processingState != ProcessingState.completed) {
        _isCompletionHandled = false;
      }
    });
  }

  void _publishPlaybackProgress(
    Duration ayahPosition,
    Duration ayahBufferedPosition,
  ) {
    final surahNumber = _currentSurah?.number;
    final durationService = _durationService;
    if (surahNumber == null || durationService == null) return;

    _backgroundHandler?.updateProgress(
      position: durationService.positionForTrack(
        surahNumber,
        _currentAyah,
        ayahPosition,
      ),
      bufferedPosition: durationService.positionForTrack(
        surahNumber,
        _currentAyah,
        ayahBufferedPosition,
      ),
    );
  }

  Future<void> playAyah(Surah surah, int ayahNumber) async {
    await _requestNotificationPermission();
    final int opId = ++_loadingOperationId;

    _currentSurah = surah;
    _publishCurrentSurah(surah);
    _currentAyah = ayahNumber;
    _isChangingTrack = true;
    notifyListeners();

    try {
      await _player.stop();
    } catch (e) {}

    if (opId != _loadingOperationId) return;

    try {
      final List<AudioSource> initialSources = [];
      var initialIndex = 0;

      if (ayahNumber == 1 && surah.number != 1 && surah.number != 9) {
        final bismillahPath = await _getFileWithLock(1, 1, onlyCheck: true);
        if (opId != _loadingOperationId) return;

        final uri = bismillahPath != null
            ? Uri.parse(bismillahPath)
            : Uri.parse('https://damarjati1323.github.io/audio/001-001.mp3');
        initialSources.add(_audioSource(uri, surah, 0));
      } else if (ayahNumber > 1) {
        initialSources.add(await _resolveAudioSource(surah, ayahNumber - 1));
        initialIndex = 1;
      }

      final targetPath = await _getFileWithLock(
        surah.number,
        ayahNumber,
        onlyCheck: true,
      );
      if (opId != _loadingOperationId) return;

      final targetUri = targetPath != null
          ? Uri.parse(targetPath)
          : Uri.parse(
              'https://damarjati1323.github.io/audio/${surah.number.toString().padLeft(3, '0')}-${ayahNumber.toString().padLeft(3, '0')}.mp3',
            );
      initialSources.add(_audioSource(targetUri, surah, ayahNumber));

      _playlist = ConcatenatingAudioSource(children: initialSources);

      try {
        await _player.setAudioSource(_playlist!, initialIndex: initialIndex);
        _lastAddedAyah = ayahNumber;
      } catch (e) {
        if (e.toString().contains("Platform player") &&
            e.toString().contains("already exists")) {
          debugPrint("Player race condition detected in playAyah, retrying...");
          await Future.delayed(const Duration(milliseconds: 100));
          if (opId != _loadingOperationId) return;
          await _player.setAudioSource(_playlist!, initialIndex: initialIndex);
          _lastAddedAyah = ayahNumber;
        } else {
          rethrow;
        }
      }

      if (opId != _loadingOperationId) return;

      _isChangingTrack = false;
      _player.play();
      notifyListeners();

      _bufferNextAyahsInBackground(surah, ayahNumber, opId);
    } catch (e) {
      if (opId == _loadingOperationId) {
        debugPrint("Error initializing playlist: $e");
        _isChangingTrack = false;
        notifyListeners();
      }
    }
  }

  Future<void> _bufferNextAyahsInBackground(
    Surah surah,
    int startAyah,
    int opId,
  ) async {
    await Future.delayed(const Duration(milliseconds: 100));

    if (opId != _loadingOperationId) return;

    await _playlistLock.synchronized(() async {
      if (opId != _loadingOperationId) return;

      for (int i = 1; i <= 3; i++) {
        final target = startAyah + i;

        if (target <= _lastAddedAyah) continue;

        if (target <= surah.totalAyahs && _playlist != null) {
          try {
            final source = await _resolveAudioSource(surah, target);
            if (_playlist != null && opId == _loadingOperationId) {
              await _playlist!.add(source);
              _lastAddedAyah = target;
            }
          } catch (e) {
            debugPrint("Buffer error for ayah $target: $e");
          }
        }
      }
    });

    if (opId == _loadingOperationId) {
      _prefetch(surah, startAyah);
    }
  }

  bool _isAddingToPlaylist = false;

  void _maintainPlaylistQueue() async {
    if (_playlist == null || _currentSurah == null || _isAddingToPlaylist)
      return;

    _isAddingToPlaylist = true;

    try {
      await _playlistLock.synchronized(() async {
        await _sanitizePlaylist();

        final index = _player.currentIndex ?? 0;
        final length = _playlist!.length;
        if (length - index <= 2) {
          final lastSource = _playlist!.children.last as UriAudioSource;
          final lastAyahNum =
              (lastSource.tag as MediaItem).extras?['ayahNumber'] as int;

          int nextAyahNum = (lastAyahNum == 0) ? 1 : lastAyahNum + 1;

          if (nextAyahNum <= _currentSurah!.totalAyahs) {
            if (nextAyahNum > _lastAddedAyah) {
              final source = await _resolveAudioSource(
                _currentSurah!,
                nextAyahNum,
              );
              if (_playlist != null) {
                await _playlist!.add(source);
                _lastAddedAyah = nextAyahNum;
              }
            }
          } else {
            if (!_isPrefetchingNext) {
              _prefetchNextSurahInfo();
            }
          }
        }

        _prefetch(_currentSurah!, _currentAyah);
      });
    } finally {
      _isAddingToPlaylist = false;
    }
  }

  Future<void> _sanitizePlaylist() async {
    if (_playlist == null || _playlist!.length < 2) return;

    try {
      for (int i = _playlist!.length - 1; i > 0; i--) {
        final current = _playlist!.children[i] as UriAudioSource;
        final prev = _playlist!.children[i - 1] as UriAudioSource;

        if (current.tag == prev.tag) {
          debugPrint(
            "SANITIZER: Removed duplicate at index $i (Ayah ${current.tag})",
          );
          await _playlist!.removeAt(i);
        }
      }
    } catch (e) {
      debugPrint("Sanitizer warning: $e");
    }
  }

  bool _isPrefetchingNext = false;

  Future<void> _prefetchNextSurahInfo() async {
    if (_currentSurah == null) return;
    _isPrefetchingNext = true;
    try {
      final nextSurahNum = _currentSurah!.number + 1;
      if (nextSurahNum <= 114) {
        debugPrint("Prefetching Next Surah: $nextSurahNum...");
        final api = ApiService();
        await api.fetchSurahDetails(nextSurahNum);
        await _getFileWithLock(1, 1);
        await _getFileWithLock(nextSurahNum, 1);
      }
    } catch (e) {
      debugPrint("Prefetch Warning: $e");
    } finally {
      _isPrefetchingNext = false;
    }
  }

  void _handleSurahCompletion() async {
    debugPrint("Surah Completed.");
    if (_currentSurah == null) return;

    if (_repeatMode == RepeatMode.repeatOne) {
      debugPrint("Repeating Surah...");
      playAyah(_currentSurah!, 1);
    } else if (_repeatMode == RepeatMode.autoNext) {
      playNextSurah();
    } else {
      _player.stop();
    }
  }

  Future<void> _loadAndPlaySurah(int number) async {
    await _requestNotificationPermission();
    final int opId = ++_loadingOperationId;

    try {
      final surahs = await ApiService().fetchSurahs();
      if (opId != _loadingOperationId) return;

      final nextSurah = surahs.firstWhere(
        (s) => s.number == number,
        orElse: () => Surah(
          number: number,
          name: 'Surah $number',
          nameAr: '',
          type: '',
          totalAyahs: 7,
        ),
      );

      _currentSurah = nextSurah;
      _publishCurrentSurah(nextSurah);
      _currentAyah = 1;
      _lastAddedAyah = 0;
      notifyListeners();

      await _playWithBismillahFirst(nextSurah, opId);
    } catch (e) {
      if (opId == _loadingOperationId) {
        debugPrint("Cannot load surah $number: $e");
        _player.stop();
        _isChangingTrack = false;
        notifyListeners();
      }
    }
  }

  Future<void> _playWithBismillahFirst(Surah surah, int opId) async {
    _isChangingTrack = true;
    notifyListeners();

    try {
      await _player.stop();
    } catch (e) {}

    if (opId != _loadingOperationId) return;

    try {
      final List<AudioSource> initialSources = [];

      if (surah.number != 1 && surah.number != 9) {
        final bismillahPath = await _getFileWithLock(1, 1, onlyCheck: true);
        if (opId != _loadingOperationId) return;

        final uri = bismillahPath != null
            ? Uri.parse(bismillahPath)
            : Uri.parse('https://damarjati1323.github.io/audio/001-001.mp3');
        initialSources.add(_audioSource(uri, surah, 0));
      }

      final ayah1Path = await _getFileWithLock(
        surah.number,
        1,
        onlyCheck: true,
      );
      if (opId != _loadingOperationId) return;

      final ayah1Uri = ayah1Path != null
          ? Uri.parse(ayah1Path)
          : Uri.parse(
              'https://damarjati1323.github.io/audio/${surah.number.toString().padLeft(3, '0')}-001.mp3',
            );
      initialSources.add(_audioSource(ayah1Uri, surah, 1));

      _playlist = ConcatenatingAudioSource(children: initialSources);

      try {
        await _player.setAudioSource(_playlist!);
        _lastAddedAyah = 1;
      } catch (e) {
        if (e.toString().contains("Platform player") &&
            e.toString().contains("already exists")) {
          debugPrint("Player race condition detected, retrying...");
          await Future.delayed(const Duration(milliseconds: 100));
          if (opId != _loadingOperationId) return;
          await _player.setAudioSource(_playlist!);
          _lastAddedAyah = 1;
        } else {
          rethrow;
        }
      }

      if (opId != _loadingOperationId) return;

      _isChangingTrack = false;
      _player.play();
      notifyListeners();

      _bufferNextAyahsInBackground(surah, 1, opId);
    } catch (e) {
      if (opId == _loadingOperationId) {
        debugPrint("Error playing surah: $e");
        _isChangingTrack = false;
        notifyListeners();
      }
    }
  }

  Future<AudioSource> _resolveAudioSource(Surah surah, int ayahNum) async {
    final path = await _getFileWithLock(surah.number, ayahNum, onlyCheck: true);

    final fileName =
        '${surah.number.toString().padLeft(3, '0')}-${ayahNum.toString().padLeft(3, '0')}.mp3';
    final uri = path != null
        ? Uri.parse(path)
        : Uri.parse('https://damarjati1323.github.io/audio/$fileName');
    return _audioSource(uri, surah, ayahNum);
  }

  AudioSource _audioSource(Uri uri, Surah surah, int ayahNumber) {
    return AudioSource.uri(
      uri,
      tag: MediaItem(
        id: '${surah.number}-$ayahNumber',
        title: surah.name,
        artist: _qariName,
        album: 'Ayah $ayahNumber',
        extras: {'surahNumber': surah.number, 'ayahNumber': ayahNumber},
      ),
    );
  }

  Future<void> _requestNotificationPermission() async {
    if (_notificationPermissionRequested) return;
    await Permission.notification.request();
    _notificationPermissionRequested = true;
  }

  Future<void> pause() async {
    await _player.pause();
  }

  Future<void> resume() async {
    await _requestNotificationPermission();
    await _player.play();
  }

  Future<void> stop() async {
    await _player.stop();
  }

  Future<void> next() async {
    await skipToNextSurah();
  }

  Future<void> skipToNextSurah() async {
    await _playAdjacentSurah(1);
  }

  Future<void> previous() async {
    await skipToPreviousSurah();
  }

  Future<void> skipToPreviousSurah() async {
    await _playAdjacentSurah(-1);
  }

  Future<void> _prefetch(Surah surah, int startAyah) async {
    for (int i = 1; i <= 5; i++) {
      int targetAyah = startAyah + i;
      if (targetAyah > surah.totalAyahs) break;
      _getFileWithLock(surah.number, targetAyah).then((_) {});
    }
  }

  Future<String?> _getFileWithLock(
    int surahNum,
    int ayahNum, {
    bool onlyCheck = false,
  }) async {
    if (_localPath == null) await init();

    final String fileName =
        '${surahNum.toString().padLeft(3, '0')}-${ayahNum.toString().padLeft(3, '0')}.mp3';

    final lock = _downloadLocks.putIfAbsent(fileName, () => Lock());

    return await lock.synchronized(() async {
      final String localFilePath = '$_localPath/$fileName';
      final File file = File(localFilePath);

      if (await file.exists()) {
        final length = await file.length();
        if (length > 1024) {
          return file.uri.toString();
        } else {
          debugPrint(
            "Corrupt file found ($length bytes): $fileName. Deleting...",
          );
          await file.delete();
        }
      }

      if (onlyCheck) return null;

      final String url = 'https://damarjati1323.github.io/audio/$fileName';
      try {
        await _dio.download(url, localFilePath);

        final length = await file.length();
        if (length <= 1024) {
          debugPrint("Downloaded file too small ($length bytes): $fileName");
        } else {
          MurotalDownloadService().checkSurahCompleteness(surahNum);
        }

        return file.uri.toString();
      } catch (e) {
        debugPrint("Download failed for $url: $e");
        return url;
      }
    });
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _player.dispose();
    super.dispose();
  }
}
