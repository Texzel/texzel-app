/// The part of JSON Schema the relay protocol's schemas use (texzel-server `protocol/schemas/`, written by pydantic), enough to run every shared fixture
/// through the same schemas the server and the firmware check. Not a general validator: a keyword it does not know throws, so a schema that grows
/// one is noticed here instead of passing unchecked.
class SchemaCheck {
  SchemaCheck(this.root);

  final Map<String, dynamic> root;

  static const _known = {
    r'$defs', r'$id', r'$ref', 'additionalProperties', 'anyOf', 'const', 'default', 'description', 'discriminator', 'enum', 'exclusiveMinimum', 'items',
    'maxItems', 'maxLength', 'maximum', 'minItems', 'minLength', 'minimum', 'oneOf', 'pattern', 'properties', 'required', 'title', 'type',
  };

  /// The problems found, one line each; empty means the value fits.
  List<String> check(Object? value) {
    final out = <String>[];
    _walk(root, value, r'$', out);
    return out;
  }

  Map<String, dynamic> _resolve(String ref) {
    var node = root as Object?;
    for (final part in ref.substring(2).split('/')) {
      node = (node as Map)[part];
    }
    return node as Map<String, dynamic>;
  }

  void _walk(Map<String, dynamic> schema, Object? v, String at, List<String> out) {
    for (final k in schema.keys) {
      if (!_known.contains(k)) throw StateError('schema keyword not handled: $k at $at');
    }
    if (schema.containsKey(r'$ref')) {
      _walk(_resolve(schema[r'$ref'] as String), v, at, out);
      // pydantic puts a description next to a $ref; nothing else is checked there
      return;
    }
    if (schema.containsKey('anyOf')) {
      final options = [for (final s in schema['anyOf'] as List) _try(s as Map<String, dynamic>, v, at)];
      if (!options.any((o) => o.isEmpty)) out.add('$at: fits none of the options (${options.map((o) => o.first).join(' | ')})');
      return;
    }
    if (schema.containsKey('oneOf')) {
      final options = schema['oneOf'] as List;
      final disc = schema['discriminator'] as Map<String, dynamic>?;
      if (disc != null && v is Map) {
        final name = v[disc['propertyName']];
        final target = (disc['mapping'] as Map<String, dynamic>?)?[name];
        if (target == null) {
          out.add('$at: ${disc['propertyName']} is ${name == null ? 'missing' : '"$name"'}, which this message does not have');
          return;
        }
        _walk(_resolve(target as String), v, at, out);
        return;
      }
      final fits = [for (final s in options) _try(s as Map<String, dynamic>, v, at)].where((o) => o.isEmpty).length;
      if (fits != 1) out.add('$at: fits $fits of the options, not one');
      return;
    }
    if (schema.containsKey('const') && v != schema['const']) {
      out.add('$at: must be ${schema['const']}');
      return;
    }
    if (schema.containsKey('enum') && !(schema['enum'] as List).contains(v)) {
      out.add('$at: $v is not one of ${schema['enum']}');
      return;
    }
    final type = schema['type'];
    if (type != null && !_isType(type as String, v)) {
      out.add('$at: expected $type, got ${v.runtimeType}');
      return;
    }
    if (v is num) {
      if (schema['minimum'] != null && v < (schema['minimum'] as num)) out.add('$at: $v is below ${schema['minimum']}');
      if (schema['maximum'] != null && v > (schema['maximum'] as num)) out.add('$at: $v is above ${schema['maximum']}');
      if (schema['exclusiveMinimum'] != null && v <= (schema['exclusiveMinimum'] as num)) out.add('$at: $v is not above ${schema['exclusiveMinimum']}');
    }
    if (v is String) {
      if (schema['minLength'] != null && v.length < (schema['minLength'] as int)) out.add('$at: shorter than ${schema['minLength']}');
      if (schema['maxLength'] != null && v.length > (schema['maxLength'] as int)) out.add('$at: longer than ${schema['maxLength']}');
      if (schema['pattern'] != null && !RegExp(schema['pattern'] as String).hasMatch(v)) out.add('$at: does not match ${schema['pattern']}');
    }
    if (v is List) {
      if (schema['minItems'] != null && v.length < (schema['minItems'] as int)) out.add('$at: fewer than ${schema['minItems']} items');
      if (schema['maxItems'] != null && v.length > (schema['maxItems'] as int)) out.add('$at: more than ${schema['maxItems']} items');
      final items = schema['items'];
      if (items is Map<String, dynamic>) {
        for (var i = 0; i < v.length; i++) {
          _walk(items, v[i], '$at[$i]', out);
        }
      }
    }
    if (v is Map) {
      final props = (schema['properties'] as Map<String, dynamic>?) ?? const {};
      for (final r in (schema['required'] as List?) ?? const []) {
        if (!v.containsKey(r)) out.add('$at: $r is missing');
      }
      for (final e in v.entries) {
        final p = props[e.key];
        if (p == null) {
          if (schema['additionalProperties'] == false) out.add('$at: ${e.key} is not a field of this message');
        } else {
          _walk(p as Map<String, dynamic>, e.value, '$at.${e.key}', out);
        }
      }
    }
  }

  List<String> _try(Map<String, dynamic> s, Object? v, String at) {
    final out = <String>[];
    _walk(s, v, at, out);
    return out;
  }

  static bool _isType(String type, Object? v) {
    switch (type) {
      case 'object':
        return v is Map;
      case 'array':
        return v is List;
      case 'string':
        return v is String;
      case 'boolean':
        return v is bool;
      case 'integer':
        return v is int;
      case 'number':
        return v is num;
      case 'null':
        return v == null;
    }
    throw StateError('schema type not handled: $type');
  }
}
