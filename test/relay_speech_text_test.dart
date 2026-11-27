import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/relay_speech_text.dart';

void main() {
  group('cleanForSpeech', () {
    test('drops emphasis, headings, bullets and backticks', () {
      const input = '# Title\n\n**Bold** and *italic* with `code`.\n- one\n- two';
      expect(cleanForSpeech(input), 'Title\n\nBold and italic with code.\none\ntwo'
          .replaceAll('\n\n', '\n'));
    });

    test('keeps link labels, drops urls and code fences', () {
      const input = 'See [the docs](https://example.com/x) now.\n'
          '```\nrm -rf /\n```\nVisit https://example.com today.';
      final out = cleanForSpeech(input);
      expect(out.contains('the docs'), isTrue);
      expect(out.contains('example.com'), isFalse);
      expect(out.contains('rm -rf'), isFalse);
      expect(out.contains('Visit'), isTrue);
    });

    test('empty and whitespace input stay empty', () {
      expect(cleanForSpeech('   \n  '), '');
    });
  });

  group('splitForSpeech', () {
    test('short text is one piece', () {
      expect(splitForSpeech('Hello there.'), ['Hello there.']);
    });

    test('empty text is no pieces', () {
      expect(splitForSpeech('  '), isEmpty);
    });

    test('first piece is short and ends on a sentence', () {
      final text = List.filled(12, 'This is a fairly ordinary sentence.').join(' ');
      final pieces = splitForSpeech(text);
      expect(pieces.length, greaterThan(1));
      expect(pieces.first.length, lessThanOrEqualTo(160));
      expect(pieces.first.endsWith('.'), isTrue);
    });

    test('no piece exceeds the limit and no words are lost', () {
      final text = List.generate(80, (i) => 'Sentence number $i ends here.').join(' ');
      final pieces = splitForSpeech(text, maxChars: 200, firstMaxChars: 90);
      for (final p in pieces) {
        expect(p.length, lessThanOrEqualTo(200));
      }
      expect(pieces.join(' ').replaceAll(RegExp(r'\s+'), ' '),
          text.replaceAll(RegExp(r'\s+'), ' '));
    });

    test('a long unbroken run is still cut', () {
      final text = 'x' * 1000;
      final pieces = splitForSpeech(text, maxChars: 300, firstMaxChars: 100);
      expect(pieces.every((p) => p.length <= 300), isTrue);
      expect(pieces.join().length, 1000);
    });
  });

  group('audioBytesFromSpeakBody', () {
    String body(Object? url, {Object? ok = true}) =>
        jsonEncode({'ok': ok, 'data_url': url});

    test('decodes a valid audio data url', () {
      final bytes = audioBytesFromSpeakBody(
        body('data:audio/mpeg;base64,${base64Encode([1, 2, 3, 4])}'),
      );
      expect(bytes, [1, 2, 3, 4]);
    });

    test('rejects not-ok, non-audio, empty, and malformed payloads', () {
      expect(audioBytesFromSpeakBody(body('data:audio/mpeg;base64,AQID', ok: false)), isNull);
      expect(audioBytesFromSpeakBody(body('data:text/html;base64,AQID')), isNull);
      expect(audioBytesFromSpeakBody(body('data:audio/mpeg;base64,')), isNull);
      expect(audioBytesFromSpeakBody(body('data:audio/mpeg,AQID')), isNull);
      expect(audioBytesFromSpeakBody(body(null)), isNull);
      expect(audioBytesFromSpeakBody('not json'), isNull);
      expect(audioBytesFromSpeakBody('[]'), isNull);
    });
  });
}
