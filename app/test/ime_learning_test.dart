// Every text field on a screen keeps what is typed out of the keyboard's
// learning: names, amounts, codes and addresses are all bill data
// (docs/THREAT-MODEL.md §1).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The text fields in [source] whose arguments do not set
/// `enableIMEPersonalizedLearning: false`, by line.
List<int> fieldsLearning(String source) {
  final open = RegExp(r'\b(TextField|TextFormField|CupertinoTextField)\(');
  final lines = <int>[];
  for (final m in open.allMatches(source)) {
    var depth = 1;
    var i = m.end;
    while (depth > 0 && i < source.length) {
      final c = source[i];
      if (c == '(') depth++;
      if (c == ')') depth--;
      i++;
    }
    final args = source.substring(m.end, i);
    if (!RegExp(r'enableIMEPersonalizedLearning:\s*false').hasMatch(args)) {
      lines.add('\n'.allMatches(source.substring(0, m.start)).length + 1);
    }
  }
  return lines;
}

void main() {
  test('the check finds a field that learns and passes one that does not', () {
    expect(fieldsLearning('TextField(key: k, controller: c)'), [1]);
    expect(fieldsLearning('x\nTextFormField(\n  onChanged: (v) => f(v),\n)'), [2]);
    expect(fieldsLearning('TextField(enableIMEPersonalizedLearning: true)'), [1]);
    expect(fieldsLearning('TextField(enableIMEPersonalizedLearning: false, key: k)'), isEmpty);
    expect(fieldsLearning('TextField(\n  decoration: InputDecoration(hintText: f(1)),\n'
        '  enableIMEPersonalizedLearning: false,\n)'), isEmpty);
  });

  test('no text field under lib/ui learns from what is typed', () {
    final files = Directory('lib/ui')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
    expect(files, isNotEmpty);
    var fields = 0;
    final learning = <String>[];
    for (final f in files) {
      final source = f.readAsStringSync();
      fields += RegExp(r'\b(TextField|TextFormField|CupertinoTextField)\(').allMatches(source).length;
      learning.addAll(fieldsLearning(source).map((l) => '${f.path}:$l'));
    }
    expect(fields, greaterThan(0), reason: 'the scan reached no field');
    expect(learning, isEmpty);
  });
}
