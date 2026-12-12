// The directory's and relay's answers are read only up to their fixed
// sizes (zeconnect MAX_KEYS_LEN; CONNECT §3.1 encapsulated answer).
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:splitz_app/src/connect/mailbox.dart';

void main() {
  group('answers are read up to their fixed size', () {
    http.Client streaming(Stream<List<int>> Function() body) =>
        MockClient.streaming((req, _) async => http.StreamedResponse(body(), 200));
    Future<int> read(http.Client c, int cap) async =>
        (await sendCapped(c, http.Request('GET', Uri.parse('http://x.invalid/')), cap)).bodyBytes.length;

    test('a body of exactly the cap is kept, one byte more reads as empty', () async {
      expect(await read(streaming(() => Stream.value(List.filled(maxKeysLen, 1))), maxKeysLen), maxKeysLen);
      expect(await read(streaming(() => Stream.value(List.filled(maxKeysLen + 1, 1))), maxKeysLen), 0);
      expect(
          await read(streaming(() => Stream.fromIterable([List.filled(4000, 1), List.filled(208, 1)])),
              encapsulatedAnswerLen),
          encapsulatedAnswerLen);
      expect(
          await read(streaming(() => Stream.fromIterable([List.filled(4208, 1), [1]])), encapsulatedAnswerLen),
          0);
    });

    test('an endless body stops being read past the cap', () async {
      var sent = 0;
      final endless = streaming(() => Stream.periodic(Duration.zero, (_) {
            sent++;
            return List.filled(1024, 7);
          }));
      expect(await read(endless, maxKeysLen), 0);
      expect(sent, lessThanOrEqualTo(maxKeysLen ~/ 1024 + 2));
    });
  });
}
