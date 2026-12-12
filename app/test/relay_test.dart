import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute;

const hash = '00112233445566778899aabbccddeeff00112233445566778899AABBCCDDEEFF';

void main() {
  // Every URL rule holds for both URL fields of the route (CONNECT §2).
  final fields = <String, String Function(String, {bool debug, bool android})>{
    'relay': (d, {debug = false, android = false}) => chooseRoute(
      relay: d,
      ohttpRelay: 'https://o.example',
      keysHash: hash,
      debug: debug,
      android: android,
    ).relay,
    'ohttpRelay': (d, {debug = false, android = false}) => chooseRoute(
      relay: 'https://relay.example',
      ohttpRelay: d,
      keysHash: hash,
      debug: debug,
      android: android,
    ).ohttpRelay,
  };
  for (final MapEntry(key: field, value: pick) in fields.entries) {
    group(field, () {
      test('release refuses a missing relay', () {
        expect(() => pick(''), throwsStateError);
        expect(() => pick('   '), throwsStateError);
        expect(() => pick('', android: true), throwsStateError);
      });

      test('release refuses a relay that is not https', () {
        for (final r in [
          'http://relay.example',
          'HTTP://relay.example',
          'relay.example',
          'ftp://x',
          'https:/x',
        ]) {
          expect(() => pick(r), throwsStateError, reason: r);
        }
      });

      // The lists core/tests/encoding.rs `offer_relay_must_be_https` holds.
      const refused = [
        'ftp://x',
        'https://',
        'relay.example',
        'https://a b',
        'https:///path',
        'https://:443',
        'https://:443/x',
        'https://?q',
        'https://#f',
        'https://user@relay.example',
        'https://relay.example:',
        'https://relay.example:0',
        'https://relay.example:65536',
        'https://relay.example:80a',
        'https://[::1',
        'https://[]',
        'https://[::1]x',
        'https://a:b:c',
        r'https://relay.example\@evil',
        'https://relay.example\u007f',
      ];
      const accepted = [
        'https://relay.example/path',
        'https://relay.example:8443',
        'https://relay.example:65535/a/b',
        'https://[::1]:8787',
        'https://[2001:db8::1]',
        'https://10.0.0.2:8787/',
        'https://r.example:8443/p?q=1',
        'https://relay.example?x=1',
        'https://relay.example/#f',
        'https://relay.example/a@b',
      ];
      // The directory is an origin (CONNECT §2, check_origin): these of
      // [accepted] carry a path, query or fragment and are refused there.
      const origins = [
        'https://relay.example:8443',
        'https://[::1]:8787',
        'https://[2001:db8::1]',
      ];
      final withPath = [for (final r in accepted) if (!origins.contains(r)) r, 'https://relay.example/'];

      test('release refuses an https relay with no host', () {
        for (final r in [
          'https://',
          'https:///path',
          'https://:443',
          'https://?q',
        ]) {
          expect(relayShaped(r, http: false), isFalse, reason: r);
          expect(() => pick(r), throwsStateError, reason: r);
        }
      });

      test('every relay the core refuses is refused, in release and debug', () {
        for (final r in refused) {
          expect(relayShaped(r, http: true), isFalse, reason: r);
          expect(() => pick(r), throwsStateError, reason: r);
          expect(() => pick(r, debug: true), throwsStateError, reason: r);
          expect(
            () => offerUrl(field, r, debug: true),
            throwsStateError,
            reason: r,
          );
        }
      });

      test('every relay the core accepts is accepted; http only in debug', () {
        for (final r in field == 'relay' ? origins : accepted) {
          expect(relayShaped(r, http: false), isTrue, reason: r);
          expect(pick(r), r);
        }
        expect(relayShaped('http://relay.example', http: false), isFalse);
        expect(relayShaped('http://relay.example', http: true), isTrue);
      });

      if (field == 'relay') {
        test('the directory with a path, query, fragment or lone / is refused '
            'in release, debug and the offer', () {
          for (final r in withPath) {
            expect(relayShaped(r, http: true, origin: true), isFalse, reason: r);
            expect(relayShaped(r, http: true), isTrue, reason: r);
            expect(() => pick(r), throwsStateError, reason: r);
            expect(() => pick(r, debug: true), throwsStateError, reason: r);
            expect(() => offerUrl(field, r, debug: true), throwsStateError, reason: r);
          }
        });
      } else {
        test('the OHTTP relay keeps its path', () {
          for (final r in withPath) {
            expect(pick(r), r);
            expect(offerUrl(field, r, debug: true), r);
          }
        });
      }

      test('release accepts an https relay, trimmed', () {
        expect(pick('https://relay.example'), 'https://relay.example');
        expect(pick(' https://relay.example\n'), 'https://relay.example');
      });

      test('debug uses a given URL, else the host mailbox per platform', () {
        expect(
          pick('http://192.168.1.5:8787', debug: true),
          'http://192.168.1.5:8787',
        );
        final (host, emulator) = field == 'relay'
            ? ('http://127.0.0.1:8787', 'http://10.0.2.2:8787')
            : ('http://127.0.0.1:8788/', 'http://10.0.2.2:8788/');
        expect(pick('', debug: true), host);
        expect(pick('', debug: true, android: true), emulator);
      });

      test('the offer names the app\'s own URL unless told otherwise', () {
        expect(offerUrl(field, ''), own[field]);
        expect(offerUrl(field, '  '), own[field]);
      });

      test('release refuses an offer URL other than its own', () {
        final o = own[field]!;
        for (final r in [
          'https://other.example',
          '$o/',
          'http://${o.substring(8)}',
          o.toUpperCase(),
        ]) {
          expect(() => offerUrl(field, r), throwsStateError, reason: r);
        }
        expect(offerUrl(field, ' $o '), o);
      });

      test(
        'debug takes a LAN URL for the wallet, and refuses what is not an http(s) URL with a host',
        () {
          expect(
            offerUrl(field, 'http://192.168.1.8:8797', debug: true),
            'http://192.168.1.8:8797',
          );
          expect(
            offerUrl(field, 'https://dev.example', debug: true),
            'https://dev.example',
          );
          for (final r in [
            '192.168.1.8:8797',
            'ftp://x',
            'http://',
            'http:/x',
            'http:///x',
          ]) {
            expect(
              () => offerUrl(field, r, debug: true),
              throwsStateError,
              reason: r,
            );
          }
        },
      );
    });
  }

  test('the offer keeps the app\'s key hash and only the URLs it was told', () {
    final o = chooseOfferRoute(
      relay: 'http://192.168.1.8:8787',
      ohttpRelay: '',
      route: base,
      debug: true,
    );
    expect(
      (o.relay, o.ohttpRelay, o.keysHash),
      ('http://192.168.1.8:8787', base.ohttpRelay, base.keysHash),
    );
  });

  test('the key hash is 64 hex digits in every build', () {
    final h = parseKeysHash(' $hash\n');
    expect(h.length, 32);
    expect((h.first, h[16], h.last), (0x00, 0x00, 0xff));
    for (final bad in [
      '',
      hash.substring(1),
      '${hash}0',
      '${hash.substring(0, 63)}g',
      '${hash.substring(0, 31)} ${hash.substring(32)}',
    ]) {
      expect(() => parseKeysHash(bad), throwsStateError, reason: bad);
      expect(
        () => chooseRoute(
          relay: '',
          ohttpRelay: '',
          keysHash: bad,
          debug: true,
          android: false,
        ),
        throwsStateError,
        reason: 'debug $bad',
      );
    }
  });
}

final base = MailboxRoute(
  relay: 'https://relay.example',
  ohttpRelay: 'https://o.example',
  keysHash: parseKeysHash(hash),
);
const own = {
  'relay': 'https://relay.example',
  'ohttpRelay': 'https://o.example',
};

String offerUrl(String field, String d, {bool debug = false}) {
  final o = chooseOfferRoute(
    relay: field == 'relay' ? d : '',
    ohttpRelay: field == 'ohttpRelay' ? d : '',
    route: debug
        ? MailboxRoute(
            relay: 'http://127.0.0.1:8787',
            ohttpRelay: 'http://127.0.0.1:8788/',
            keysHash: base.keysHash,
          )
        : base,
    debug: debug,
  );
  return field == 'relay' ? o.relay : o.ohttpRelay;
}
