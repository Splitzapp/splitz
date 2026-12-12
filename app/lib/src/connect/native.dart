/// Opens the app's native library (splitz_native: zeconnect and Tor) for
/// this platform and points both of its Dart bindings at it.
library;

import 'dart:ffi';
import 'dart:io';

import '../ffi/splitz_native.dart' as splitz;
import '../ffi/zeconnect_ffi.dart' as zeconnect;

/// iOS links the static library into the Runner executable; Android loads
/// it from the APK's jniLibs; a desktop host (flutter test) opens the path
/// passed as `--dart-define=SPLITZ_LIBRARY=…`.
void loadConnectLibrary() {
  final DynamicLibrary lib;
  if (Platform.isIOS) {
    lib = DynamicLibrary.process();
  } else if (Platform.isAndroid) {
    lib = DynamicLibrary.open('libsplitz_native.so');
  } else {
    const path = String.fromEnvironment('SPLITZ_LIBRARY');
    if (path.isEmpty) {
      throw StateError('SPLITZ_LIBRARY not defined for this platform');
    }
    lib = DynamicLibrary.open(path);
  }
  zeconnect.configureDefaultBindings(dynamicLibrary: lib);
  splitz.configureDefaultBindings(dynamicLibrary: lib);
}
