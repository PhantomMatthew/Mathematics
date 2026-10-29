import 'json_utils.dart';

class TokenPair {
  const TokenPair({
    required this.accessToken,
    this.accessTokenTtlS = 0,
    required this.refreshToken,
    this.refreshTokenTtlS = 0,
    this.user,
    this.savedAtEpochSec = 0,
  });

  factory TokenPair.fromJson(JsonObject json) {
    return TokenPair(
      accessToken: json['access_token'] as String,
      accessTokenTtlS: jsonInt(json, 'access_token_ttl_s'),
      refreshToken: json['refresh_token'] as String,
      refreshTokenTtlS: jsonInt(json, 'refresh_token_ttl_s'),
      user: json['user'] == null
          ? null
          : User.fromJson(asJsonObject(json['user'])),
      savedAtEpochSec: jsonInt(json, 'saved_at_epoch_s'),
    );
  }

  static const int _accessValiditySkewSec = 60;

  final String accessToken;
  final int accessTokenTtlS;
  final String refreshToken;
  final int refreshTokenTtlS;
  final User? user;
  final int savedAtEpochSec;

  bool isAccessValid(int nowEpochSec) {
    return savedAtEpochSec > 0 &&
        accessTokenTtlS > 0 &&
        nowEpochSec <
            savedAtEpochSec + accessTokenTtlS - _accessValiditySkewSec;
  }

  TokenPair copyWith({
    String? accessToken,
    int? accessTokenTtlS,
    String? refreshToken,
    int? refreshTokenTtlS,
    User? user,
    int? savedAtEpochSec,
  }) {
    return TokenPair(
      accessToken: accessToken ?? this.accessToken,
      accessTokenTtlS: accessTokenTtlS ?? this.accessTokenTtlS,
      refreshToken: refreshToken ?? this.refreshToken,
      refreshTokenTtlS: refreshTokenTtlS ?? this.refreshTokenTtlS,
      user: user ?? this.user,
      savedAtEpochSec: savedAtEpochSec ?? this.savedAtEpochSec,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'access_token': accessToken,
      'access_token_ttl_s': accessTokenTtlS,
      'refresh_token': refreshToken,
      'refresh_token_ttl_s': refreshTokenTtlS,
      'user': user?.toJson(),
      'saved_at_epoch_s': savedAtEpochSec,
    };
  }
}

class User {
  User({
    required this.id,
    this.phone = '',
    this.nickname = '',
    this.grade = 0,
    this.avatarUrl = '',
    this.avatarKey = '',
    DateTime? createdAt,
  }) : createdAt = createdAt?.toUtc();

  factory User.fromJson(JsonObject json) {
    return User(
      id: json['id'] as String,
      phone: jsonString(json, 'phone'),
      nickname: jsonString(json, 'nickname'),
      grade: jsonInt(json, 'grade'),
      avatarUrl: jsonString(json, 'avatar_url'),
      avatarKey: jsonString(json, 'avatar_key'),
      createdAt: parseRfc3339(json['created_at']),
    );
  }

  final String id;
  final String phone;
  final String nickname;
  final int grade;
  final String avatarUrl;
  final String avatarKey;
  final DateTime? createdAt;

  User copyWith({
    String? id,
    String? phone,
    String? nickname,
    int? grade,
    String? avatarUrl,
    String? avatarKey,
    DateTime? createdAt,
  }) {
    return User(
      id: id ?? this.id,
      phone: phone ?? this.phone,
      nickname: nickname ?? this.nickname,
      grade: grade ?? this.grade,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      avatarKey: avatarKey ?? this.avatarKey,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'phone': phone,
      'nickname': nickname,
      'grade': grade,
      'avatar_url': avatarUrl,
      'avatar_key': avatarKey,
      'created_at': formatRfc3339(createdAt),
    };
  }
}
