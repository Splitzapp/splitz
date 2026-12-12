// A build that is not a debug build refuses a native library compiled for
// development.
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

void main() {
  const dev = BuildInfo(devRelay: true, debugAssertions: true);
  const devRelayOnly = BuildInfo(devRelay: true, debugAssertions: false);
  const unoptimised = BuildInfo(devRelay: false, debugAssertions: true);
  const clean = BuildInfo(devRelay: false, debugAssertions: false);

  test('a release build refuses a dev-relay library', () {
    expect(() => requireReleaseLibrary(debug: false, info: dev), throwsStateError);
    expect(() => requireReleaseLibrary(debug: false, info: devRelayOnly), throwsStateError);
  });

  test('a release build refuses an unoptimised library', () {
    expect(() => requireReleaseLibrary(debug: false, info: unoptimised), throwsStateError);
  });

  test('a release build runs on a release library; a debug build on any', () {
    requireReleaseLibrary(debug: false, info: clean);
    for (final i in [dev, devRelayOnly, unoptimised, clean]) {
      requireReleaseLibrary(debug: true, info: i);
    }
  });

  test('the host test library reports the dev build it is', () {
    loadConnectLibrary();
    final info = buildInfo();
    expect(info.devRelay, isTrue);
    expect(info.debugAssertions, isTrue);
    expect(() => requireReleaseLibrary(debug: false, info: info), throwsStateError);
  });
}
