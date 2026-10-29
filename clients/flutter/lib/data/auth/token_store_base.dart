import 'dart:convert';

import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/json_utils.dart';

abstract interface class TokenStore {
  Future<TokenPair?> load();

  Future<void> save(TokenPair tokens);

  Future<void> clear();
}

class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([TokenPair? tokens]) {
    if (tokens != null) {
      _value = jsonEncode(tokens.toJson());
    }
  }

  String? _value;

  @override
  Future<TokenPair?> load() async {
    final value = _value;
    if (value == null) {
      return null;
    }
    return TokenPair.fromJson(asJsonObject(jsonDecode(value)));
  }

  @override
  Future<void> save(TokenPair tokens) async {
    _value = jsonEncode(tokens.toJson());
  }

  @override
  Future<void> clear() async {
    _value = null;
  }
}
