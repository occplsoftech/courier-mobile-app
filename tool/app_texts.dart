// Lists every text the app may show, as the keys used by lib/core/i18n/marathi.dart: a value put into a text is `{}`.
//
//   dart run tool/app_texts.dart
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// Printed papers, printer commands and the photo stamp stay English; the dictionary itself is not a source.
const _skipped = ['/core/i18n/', '/documents/pdf_documents.dart', '/pod/data/pod_stamp.dart', '/printer/tspl.dart'];

/// Calls whose texts are never shown.
const _notShown = {
  'RegExp',
  'DateFormat',
  'Key',
  'ValueKey',
  'PageStorageKey',
  'debugPrint',
  'startsWith',
  'endsWith',
  'contains',
  'split',
  'replaceAll',
  'replaceFirst',
  'StateError',
  'ArgumentError',
  'UnsupportedError',
  'Method',
  'fromEnvironment',
  'read',
  'write',
  'getString',
  'setString',
  'remove',
  'NumberFormat',
  'currency',
  'padLeft',
  'MethodChannel',
  'Uri',
  'parse',
};

/// Text key → the first file that has it.
Map<String, String> appTexts([String root = 'lib']) {
  final found = <String, String>{};
  final files =
      Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    if (_skipped.any(f.path.contains)) continue;
    parseString(content: f.readAsStringSync(), throwIfDiagnostics: false).unit.accept(_Texts(f.path, found));
  }
  return found;
}

class _Texts extends RecursiveAstVisitor<void> {
  _Texts(this.path, this.found);

  final String path;
  final Map<String, String> found;

  void _add(String key) {
    if (!RegExp('[A-Za-z]{2}').hasMatch(key.replaceAll('{}', ''))) return;
    if (!RegExp(r'^[^a-z]*[A-Z]| ').hasMatch(key)) return; // a lone lowercase word is a field name
    if (RegExp(r'^[A-Z0-9_{}]*_[A-Z0-9_{}]*$|^[/{}]*/|^[a-z]+[A-Z]\w*$|^https?:|^package:').hasMatch(key)) return;
    found.putIfAbsent(key, () => path);
  }

  bool _code(AstNode n) {
    final p = n.parent;
    if (p is Directive || p is IndexExpression || p is Assertion) return true;
    if (p is MapLiteralEntry && p.key == n) return true;
    if (p is BinaryExpression && (p.operator.lexeme == '==' || p.operator.lexeme == '!=')) return true;
    if (p is ConstantPattern || p is SwitchCase) return true;
    if (p is ArgumentList) {
      final call = p.parent;
      final name = switch (call) {
        MethodInvocation() => call.methodName.name,
        InstanceCreationExpression() => call.constructorName.toSource().split('.').first,
        _ => '',
      };
      if (name == 'count' && n is SimpleStringLiteral) {
        _add('{} ${n.value}'); // Fmt.count(3, 'parcel')
        _add('{} ${n.value}s');
      }
      return _notShown.contains(name);
    }
    return false;
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    if (!_code(node)) _add(node.strings.map(_key).join());
    for (final s in node.strings) {
      if (s is StringInterpolation) s.visitChildren(this);
    }
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (!_code(node)) _add(node.value);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    if (!_code(node)) _add(_key(node));
    node.visitChildren(this);
  }

  static String _key(StringLiteral s) => switch (s) {
    SimpleStringLiteral() => s.value,
    StringInterpolation() => s.elements.map((e) => e is InterpolationString ? e.value : '{}').join(),
    AdjacentStrings() => s.strings.map(_key).join(),
  };
}

void main() =>
    appTexts().forEach((k, v) => stdout.writeln('${v.replaceFirst('lib/', '')}\t${k.replaceAll('\n', r'\n')}'));
