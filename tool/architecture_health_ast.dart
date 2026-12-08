// Audit-only parser, uses the analyzer already locked by Flutter tooling.
// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

Iterable<AstNode> walk(AstNode n) sync* {
  yield n;
  for (final child in n.childEntities.whereType<AstNode>()) {
    yield* walk(child);
  }
}

void main() {
  final files =
      Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.dart') &&
                !f.path.endsWith('.g.dart') &&
                !f.path.endsWith('.freezed.dart'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final result = <Object>[];
  for (final file in files) {
    final content = file.readAsStringSync();
    final parsed = parseString(
      content: content,
      path: file.path,
      throwIfDiagnostics: false,
    );
    final unit = parsed.unit;
    int line(int offset) => parsed.lineInfo.getLocation(offset).lineNumber;
    final deps = <Object>[];
    for (final d in unit.directives.whereType<NamespaceDirective>()) {
      for (final uri in [d.uri, ...d.configurations.map((c) => c.uri)]) {
        deps.add({
          'uri': uri.stringValue,
          'line': line(uri.offset),
          'kind': d is ImportDirective ? 'import' : 'export',
          'conditional': uri != d.uri,
        });
      }
    }
    final classes = <Object>[];
    final methods = <Object>[];
    for (final n in walk(unit)) {
      if (n is ClassDeclaration) {
        classes.add({
          'name': n.namePart.toSource().split(RegExp(r'[<( ]')).first,
          'line': line(n.offset),
          'end': line(n.end - 1),
          'extends': n.extendsClause?.superclass.toSource(),
        });
      }
      FunctionBody? body;
      String? name;
      if (n is MethodDeclaration) {
        body = n.body;
        name = n.name.lexeme;
      } else if (n is FunctionDeclaration) {
        body = n.functionExpression.body;
        name = n.name.lexeme;
      } else if (n is ConstructorDeclaration) {
        body = n.body;
        name = n.name?.lexeme ?? '<constructor>';
      }
      if (body == null || body is EmptyFunctionBody) continue;
      AstNode? owner = n.parent;
      while (owner != null &&
          owner is! ClassDeclaration &&
          owner is! EnumDeclaration &&
          owner is! ExtensionDeclaration &&
          owner is! MixinDeclaration &&
          owner is! ExtensionTypeDeclaration) {
        owner = owner.parent;
      }
      final ownerName = owner is ClassDeclaration
          ? owner.namePart.toSource().split(RegExp(r'[<( ]')).first
          : null;
      int decisions = 1;
      for (final v in walk(body)) {
        if (v is IfStatement ||
            v is IfElement ||
            v is ForStatement ||
            v is ForElement ||
            v is WhileStatement ||
            v is DoStatement ||
            v is ConditionalExpression ||
            v is CatchClause ||
            v is SwitchCase ||
            v is SwitchPatternCase ||
            v is SwitchExpressionCase) {
          decisions++;
        }
        if (v is BinaryExpression &&
            ['&&', '||', '??'].contains(v.operator.lexeme)) {
          decisions++;
        }
      }
      final tokens = <String>[];
      var token = body.beginToken;
      while (true) {
        tokens.add(token.lexeme);
        if (identical(token, body.endToken) ||
            token.next == null ||
            token.isEof) {
          break;
        }
        token = token.next!;
      }
      methods.add({
        'name': name,
        'class': ownerName,
        'line': line(n.offset),
        'end': line(n.end - 1),
        'complexity': decisions,
        'tokens': tokens,
      });
    }
    result.add({
      'file': file.path.replaceAll(Platform.pathSeparator, '/'),
      'lines': const LineSplitter().convert(content).length,
      'errors': parsed.errors.map((e) => e.toString()).toList(),
      'deps': deps,
      'classes': classes,
      'methods': methods,
    });
  }
  stdout.write(jsonEncode(result));
}
