import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart' show chooseHttpRoute;
import 'package:splitz_app/src/tor_route.dart';

void main() {
  test('a release build routes over Tor, a debug build direct', () {
    expect(chooseHttpRoute(debug: false), isA<TorRoute>());
    expect(chooseHttpRoute(debug: true), isNot(isA<TorRoute>()));
  });
}
