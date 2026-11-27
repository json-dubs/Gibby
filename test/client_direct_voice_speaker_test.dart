// Client-direct playback: direct wire wins, relay is the floor, stop cancels.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/controllers/hands_free_conversation_controller.dart';
import 'package:hermes_android/core/services/client_direct_voice.dart';
import 'package:hermes_android/core/services/client_direct_voice_speaker.dart';
import 'package:hermes_android/core/services/hands_free_speech.dart';
import 'package:hermes_android/core/services/relay_speech_text.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeSink implements DirectVoiceAudioSink {
  Uint8List? played;
  Completer<HandsFreeSpeechOutcome>? active;
  @override
  Future<HandsFreeSpeechOutcome> play(Uint8List bytes) async {
    played = bytes;
    active = Completer();
    return active!.future;
  }

  @override
  Future<void> stop() async {
    if (active != null && !active!.isCompleted) {
      active!.complete(HandsFreeSpeechOutcome.canceled);
    }
  }
}

class _FakeSpeaker implements VoiceReplySpeaker {
  var calls = 0;
  var stopped = 0;
  @override
  Future<bool> prepare() async => true;
  @override
  Future<HandsFreeSpeechOutcome> speak(
    String text, {
    required bool Function() isCurrent,
  }) async {
    calls++;
    return HandsFreeSpeechOutcome.completed;
  }

  @override
  Future<void> stop() async => stopped++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VoiceClientConfigStore store;
  late _FakeSink sink;
  late _FakeSpeaker fallback;
  late ClientDirectVoiceReplySpeaker speaker;

  setUp(() {
    store = VoiceClientConfigStore(
      fetchConfig: () async => {
        'ok': true,
        'stt': {'mode': 'relay'},
        'tts': {
          'mode': 'direct',
          'wire': 'openai-speech',
          'provider': 'openai',
          'base_url': 'https://tts.invalid/v1',
          'api_key': 'fixture-key',
          'model': 'gpt-4o-mini-tts',
          'voice': 'alloy',
        },
      },
      httpClient: MockClient((_) async => http.Response('direct-mp3', 200)),
    );
    sink = _FakeSink();
    fallback = _FakeSpeaker();
    speaker = ClientDirectVoiceReplySpeaker(
      store: store,
      scopeKey: 'test',
      fallback: fallback,
      sink: sink,
    );
  });

  tearDown(() {
    store.dispose();
  });

  test('a configured provider synthesises locally, no relay call', () async {
    final future = speaker.speak('Hello.', isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    expect(sink.played, isNotNull);
    expect(fallback.calls, 0);
    sink.active!.complete(HandsFreeSpeechOutcome.completed);
    expect(await future, HandsFreeSpeechOutcome.completed);
  });

  test('a relay config delegates to the existing speaker', () async {
    store.clear();
    final relayStore = VoiceClientConfigStore(
      fetchConfig: () async => {
        'ok': true,
        'stt': {'mode': 'relay'},
        'tts': {'mode': 'relay'},
      },
      httpClient: MockClient((_) async => http.Response('', 200)),
    );
    addTearDown(relayStore.dispose);
    final relaySpeaker = ClientDirectVoiceReplySpeaker(
      store: relayStore,
      scopeKey: 'test',
      fallback: fallback,
      sink: sink,
    );
    expect(
      await relaySpeaker.speak('Hello.', isCurrent: () => true),
      HandsFreeSpeechOutcome.completed,
    );
    expect(fallback.calls, 1);
    expect(sink.played, isNull);
  });

  test(
    'a warmed relay answer speaks without asking the gateway again',
    () async {
      var fetches = 0;
      final relayStore = VoiceClientConfigStore(
        fetchConfig: () async {
          fetches++;
          return null; // An older backend answers 404: relay.
        },
        httpClient: MockClient((_) async => http.Response('', 200)),
      );
      addTearDown(relayStore.dispose);
      final relaySpeaker = ClientDirectVoiceReplySpeaker(
        store: relayStore,
        scopeKey: 'test',
        fallback: fallback,
        sink: sink,
      );
      relaySpeaker.warm();
      await Future<void>.delayed(Duration.zero);
      expect(fetches, 1);

      expect(
        await relaySpeaker.speak('Hello.', isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(
        await relaySpeaker.speak('Again.', isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(fetches, 1);
      expect(fallback.calls, 2);
    },
  );

  test('stop cancels playback and the delegate', () async {
    final future = speaker.speak('Hello.', isCurrent: () => true);
    await Future<void>.delayed(Duration.zero);
    await speaker.stop();
    expect(await future, HandsFreeSpeechOutcome.canceled);
    expect(fallback.stopped, 1);
  });

  group('Hermes host voice (/api/audio/speak relay)', () {
    late _InstantSink instant;
    late _TextFallback phone;
    final createdStores = <VoiceClientConfigStore>[];

    VoiceClientConfigStore relayStore(
      Future<Uint8List?> Function(String text)? synth,
    ) {
      final created = VoiceClientConfigStore(
        // Edge and other host-only providers report relay mode: no direct wire.
        fetchConfig: () async => {
          'ok': true,
          'stt': {'mode': 'relay'},
          'tts': {'mode': 'relay'},
        },
        relaySynthesize: synth,
        httpClient: MockClient((_) async => http.Response('', 200)),
      );
      createdStores.add(created);
      return created;
    }

    ClientDirectVoiceReplySpeaker speakerFor(VoiceClientConfigStore s) =>
        ClientDirectVoiceReplySpeaker(
          store: s,
          scopeKey: 'host-voice',
          fallback: phone,
          sink: instant,
        );

    setUp(() {
      instant = _InstantSink();
      phone = _TextFallback();
    });

    tearDown(() {
      for (final created in createdStores) {
        created.dispose();
      }
      createdStores.clear();
    });

    test('plays the host voice and never touches the phone voice', () async {
      final asked = <String>[];
      final speaker = speakerFor(
        relayStore((text) async {
          asked.add(text);
          return Uint8List.fromList([9, 9]);
        }),
      );
      expect(
        await speaker.speak('Hello there.', isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(asked, ['Hello there.']);
      expect(instant.played.length, 1);
      expect(phone.texts, isEmpty);
    });

    test('markdown is cleaned before it is sent to the host', () async {
      final asked = <String>[];
      final speaker = speakerFor(
        relayStore((text) async {
          asked.add(text);
          return Uint8List.fromList([1]);
        }),
      );
      await speaker.speak('**Hello** `bold`.', isCurrent: () => true);
      expect(asked, ['Hello bold.']);
    });

    test('host unreachable: the phone voice speaks the whole reply', () async {
      final speaker = speakerFor(relayStore((text) async => null));
      expect(
        await speaker.speak('Hello there.', isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(instant.played, isEmpty);
      expect(phone.texts, ['Hello there.']);
    });

    test('host throws: treated as unreachable, never an error', () async {
      final speaker = speakerFor(
        relayStore((text) async => throw StateError('offline')),
      );
      expect(
        await speaker.speak('Hello there.', isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(phone.texts, ['Hello there.']);
    });

    test('a failure part-way: phone speaks only what was not played', () async {
      final text = List.generate(
        30,
        (i) => 'This is sentence number $i of the reply.',
      ).join(' ');
      final pieces = splitForSpeech(cleanForSpeech(text));
      expect(pieces.length, greaterThan(3));
      var calls = 0;
      final speaker = speakerFor(
        relayStore((piece) async {
          calls++;
          return calls <= 2 ? Uint8List.fromList([calls]) : null;
        }),
      );
      expect(
        await speaker.speak(text, isCurrent: () => true),
        HandsFreeSpeechOutcome.completed,
      );
      expect(instant.played.length, 2);
      expect(phone.texts, [pieces.sublist(2).join(' ')]);
    });

    test('stopped mid-reply: no more host calls, no phone voice', () async {
      final text = List.generate(
        30,
        (i) => 'This is sentence number $i of the reply.',
      ).join(' ');
      var current = true;
      instant.onPlay = () => current = false; // the user stops after piece 1
      final speaker = speakerFor(
        relayStore((piece) async => Uint8List.fromList([7])),
      );
      expect(
        await speaker.speak(text, isCurrent: () => current),
        HandsFreeSpeechOutcome.canceled,
      );
      expect(instant.played.length, 1);
      expect(phone.texts, isEmpty);
    });

    test('a direct provider config still wins over the host relay', () async {
      var hostCalls = 0;
      final direct = VoiceClientConfigStore(
        fetchConfig: () async => {
          'ok': true,
          'stt': {'mode': 'relay'},
          'tts': {
            'mode': 'direct',
            'wire': 'openai-speech',
            'provider': 'openai',
            'base_url': 'https://tts.invalid/v1',
            'api_key': 'fixture-key',
            'model': 'gpt-4o-mini-tts',
            'voice': 'alloy',
          },
        },
        relaySynthesize: (text) async {
          hostCalls++;
          return Uint8List.fromList([1]);
        },
        httpClient: MockClient((_) async => http.Response('direct-mp3', 200)),
      );
      createdStores.add(direct);
      final speaker = speakerFor(direct);
      await speaker.speak('Hello.', isCurrent: () => true);
      expect(hostCalls, 0);
      expect(instant.played.length, 1);
    });
  });
}

class _InstantSink implements DirectVoiceAudioSink {
  final played = <Uint8List>[];
  void Function()? onPlay;
  @override
  Future<HandsFreeSpeechOutcome> play(Uint8List bytes) async {
    played.add(bytes);
    onPlay?.call();
    return HandsFreeSpeechOutcome.completed;
  }

  @override
  Future<void> stop() async {}
}

class _TextFallback implements VoiceReplySpeaker {
  final texts = <String>[];
  @override
  Future<bool> prepare() async => true;
  @override
  Future<HandsFreeSpeechOutcome> speak(
    String text, {
    required bool Function() isCurrent,
  }) async {
    texts.add(text);
    return HandsFreeSpeechOutcome.completed;
  }

  @override
  Future<void> stop() async {}
}
