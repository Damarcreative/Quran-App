import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

class QuranAudioDurationService {
  QuranAudioDurationService._(this._surahs);

  static const String _assetPath = 'assets/murotal_durations.json';
  final Map<int, SurahAudioDuration> _surahs;

  static Future<QuranAudioDurationService> load() async {
    final jsonString = await rootBundle.loadString(_assetPath);
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map<String, dynamic> || decoded['surahs'] is! Map) {
      throw const FormatException('Invalid murotal duration asset format.');
    }

    final rawSurahs = decoded['surahs'] as Map;
    final surahs = <int, SurahAudioDuration>{};
    for (var surahNumber = 1; surahNumber <= 114; surahNumber++) {
      final rawSurah = rawSurahs['$surahNumber'];
      if (rawSurah is! Map) {
        throw FormatException('Missing duration data for surah $surahNumber.');
      }

      final ayahCount = rawSurah['ayah_count'];
      final totalMs = rawSurah['total_ms'];
      final rawAyahDurations = rawSurah['ayah_durations_ms'];
      if (ayahCount is! int || totalMs is! int || rawAyahDurations is! List) {
        throw FormatException('Invalid duration data for surah $surahNumber.');
      }

      if (rawAyahDurations.any((duration) => duration is! int)) {
        throw FormatException('Invalid ayah duration for surah $surahNumber.');
      }
      final ayahDurationsMs = rawAyahDurations.cast<int>();
      if (ayahDurationsMs.length != ayahCount ||
          ayahDurationsMs.any((duration) => duration <= 0) ||
          ayahDurationsMs.fold<int>(0, (sum, duration) => sum + duration) !=
              totalMs) {
        throw FormatException(
          'Inconsistent ayah durations for surah $surahNumber.',
        );
      }

      surahs[surahNumber] = SurahAudioDuration(
        totalMs: totalMs,
        ayahDurationsMs: List.unmodifiable(ayahDurationsMs),
      );
    }

    return QuranAudioDurationService._(Map.unmodifiable(surahs));
  }

  Duration durationForTrack(int surahNumber) {
    final surah = _surah(surahNumber);
    final basmalaDuration = _hasSeparateBasmala(surahNumber)
        ? _surah(1).durationForAyah(1)
        : Duration.zero;
    return basmalaDuration + surah.totalDuration;
  }

  Duration positionForTrack(
    int surahNumber,
    int ayahNumber,
    Duration ayahPosition,
  ) {
    final surah = _surah(surahNumber);
    if (ayahNumber == 0) {
      final basmalaDuration = _surah(1).durationForAyah(1);
      return _clamp(ayahPosition, Duration.zero, basmalaDuration);
    }

    final ayahStart = surah.positionBeforeAyah(ayahNumber);
    final basmalaDuration = _hasSeparateBasmala(surahNumber)
        ? _surah(1).durationForAyah(1)
        : Duration.zero;
    final ayahDuration = surah.durationForAyah(ayahNumber);
    final position =
        basmalaDuration +
        ayahStart +
        _clamp(ayahPosition, Duration.zero, ayahDuration);
    return _clamp(position, Duration.zero, durationForTrack(surahNumber));
  }

  Duration _clamp(Duration value, Duration minimum, Duration maximum) {
    if (value < minimum) return minimum;
    if (value > maximum) return maximum;
    return value;
  }

  bool _hasSeparateBasmala(int surahNumber) =>
      surahNumber != 1 && surahNumber != 9;

  SurahAudioDuration _surah(int surahNumber) {
    final surah = _surahs[surahNumber];
    if (surah == null) {
      throw RangeError.range(surahNumber, 1, 114, 'surahNumber');
    }
    return surah;
  }
}

class SurahAudioDuration {
  const SurahAudioDuration({
    required this.totalMs,
    required this.ayahDurationsMs,
  });

  final int totalMs;
  final List<int> ayahDurationsMs;

  Duration get totalDuration => Duration(milliseconds: totalMs);

  Duration durationForAyah(int ayahNumber) {
    if (ayahNumber < 1 || ayahNumber > ayahDurationsMs.length) {
      throw RangeError.range(
        ayahNumber,
        1,
        ayahDurationsMs.length,
        'ayahNumber',
      );
    }
    return Duration(milliseconds: ayahDurationsMs[ayahNumber - 1]);
  }

  Duration positionBeforeAyah(int ayahNumber) {
    if (ayahNumber < 1 || ayahNumber > ayahDurationsMs.length) {
      throw RangeError.range(
        ayahNumber,
        1,
        ayahDurationsMs.length,
        'ayahNumber',
      );
    }
    final elapsedMs = ayahDurationsMs
        .take(ayahNumber - 1)
        .fold<int>(0, (sum, duration) => sum + duration);
    return Duration(milliseconds: elapsedMs);
  }
}
