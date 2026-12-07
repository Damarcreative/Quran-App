import 'package:flutter_test/flutter_test.dart';
import 'package:first/services/quran_audio_duration_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late QuranAudioDurationService durations;

  setUpAll(() async {
    durations = await QuranAudioDurationService.load();
  });

  test('uses the full duration for Al-Fatihah and At-Tawbah', () {
    expect(durations.durationForTrack(1), const Duration(milliseconds: 46121));
    expect(
      durations.durationForTrack(9),
      const Duration(milliseconds: 3617902),
    );
  });

  test('counts Al-Fatihah ayah 1 as a separate basmala for other surahs', () {
    expect(
      durations.durationForTrack(2),
      const Duration(milliseconds: 7255282),
    );
    expect(
      durations.positionForTrack(2, 0, const Duration(seconds: 3)),
      const Duration(seconds: 3),
    );
    expect(
      durations.positionForTrack(2, 1, Duration.zero),
      const Duration(milliseconds: 6031),
    );
  });

  test('keeps ayah positions within the full surah timeline', () {
    expect(
      durations.positionForTrack(1, 2, Duration.zero),
      const Duration(milliseconds: 6031),
    );
    expect(durations.positionForTrack(9, 1, Duration.zero), Duration.zero);
    expect(
      durations.positionForTrack(9, 2, Duration.zero),
      const Duration(milliseconds: 15052),
    );
  });
}
