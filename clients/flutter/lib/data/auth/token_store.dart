import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/json_utils.dart';

import 'token_store_base.dart';

export 'token_store_base.dart';

class SecureTokenStore implements TokenStore {
  SecureTokenStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String storageKey = 'auth_tokens';

  final FlutterSecureStorage _storage;

  @override
  Future<TokenPair?> load() async {
    final value = await _storage.read(key: storageKey);
    if (value == null) {
      return null;
    }
    return TokenPair.fromJson(asJsonObject(jsonDecode(value)));
  }

  @override
  Future<void> save(TokenPair tokens) {
    return _storage.write(key: storageKey, value: jsonEncode(tokens.toJson()));
  }

  @override
  Future<void> clear() {
    return _storage.delete(key: storageKey);
  }
}
