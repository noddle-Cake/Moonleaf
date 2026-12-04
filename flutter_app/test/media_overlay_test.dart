import 'package:flutter_test/flutter_test.dart';
import 'package:novel_to_epub/reader/media_overlay.dart';
import 'package:novel_to_epub/reader/read_aloud.dart';
import 'package:novel_to_epub/speech/speech_engine.dart';

import 'read_aloud_test.dart' show FakeVoice;

void main() {
  test(
    'SMIL targets resolve relative URLs, clock units, and UTF-16 offsets',
    () {
      final clips = parseOverlay(
        '''<smil><body><seq>
      <par><text src="../ch%201.xhtml#a"/><audio src="ch.m4a" clipEnd="1000ms"/></par>
      <par><text src="../ch%201.xhtml#b"/><audio src="ch.m4a" clipBegin="0:00:01" clipEnd="2.5s"/></par>
      </seq></body></smil>''',
        'Books/media/ch.smil',
        'Books/ch 1.xhtml',
        '🌙. Next.',
        {'a': 0, 'b': 4},
        (p) => p == 'Books/media/ch.m4a',
      );
      expect(clips.map((c) => (c.start, c.end, c.audio)), [
        (0, 3, 'Books/media/ch.m4a'),
        (4, 9, 'Books/media/ch.m4a'),
      ]);
      expect(clips.last.until, const Duration(milliseconds: 2500));
    },
  );
  test(
    'recorded ranges lead into live narration in the next chapter',
    () async {
      final recorded = FakeVoice(), live = FakeVoice();
      final reader = ReadAloud(
        chapters: () => ['One. Two.', 'Three.'],
        engine: () async => live,
        ranges: (i) => i == 0 ? <TextRange>[(start: 0, end: 9)] : null,
        voiceAt: (i, s) => i == 0 ? recorded : null,
      );
      reader.start(0, 5);
      await pumpEventQueue();
      expect(recorded.spoken, ['One. Two.']);
      await recorded.finish();
      expect(live.spoken, ['Three.']);
      await live.finish();
      reader.dispose();
    },
  );
}
