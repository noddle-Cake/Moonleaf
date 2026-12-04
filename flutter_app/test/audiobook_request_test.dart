import 'package:flutter_test/flutter_test.dart';
import 'package:novel_to_epub/library/audiobook_jobs.dart';
import 'package:novel_to_epub/library/library_store.dart';

void main() {
  test('a persisted request reconnects to its original HTTPS job', () {
    final job = AudioJob(
      'epub:a',
      'a.epub',
      'job',
      'https://render.example:8445',
      'xtts-v2',
      'ollama',
      'digest',
    );
    final restored = AudioJob.fromJson(job.toJson());
    expect(restored.toJson(), job.toJson());
    expect(narratorUri(restored.server).resolve('/v1/jobs/job').port, 8445);
    for (final address in [
      'http://render',
      'https://user@render',
      'https://render/book',
    ]) {
      expect(() => narratorUri(address), throwsFormatException);
    }
  });

  test(
    'recording and plain versions keep one library identity across updates',
    () {
      final plain = LibraryNovel(
        url: 'book',
        title: 'Book',
        author: '',
        firstChapter: '',
        addedAt: DateTime(2026),
        epub: 'book.epub',
        chapterCount: 3,
      );
      expect(LibraryNovel.fromJson(plain.toJson()).readingFile, plain.epub);
      final audio = LibraryNovel.fromJson(
        plain
            .copyWith(
              audioFile: 'recorded.epub',
              recordedChapters: 3,
              progress: 0.4,
            )
            .toJson(),
      );
      expect(audio.readingFile, 'recorded.epub');
      expect(audio.copyWith(chapterCount: 4).readingFile, plain.epub);
      final restored = audio.copyWith(clearAudio: true);
      expect(restored.readingFile, plain.epub);
      expect(restored.url, audio.url);
      expect(restored.progress, 0.4);
    },
  );
}
