typedef JsonObject = Map<String, dynamic>;

JsonObject asJsonObject(Object? value) {
  if (value == null) {
    return <String, dynamic>{};
  }
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((key, value) => MapEntry(key.toString(), value));
  }
  throw const FormatException('Expected a JSON object.');
}

String jsonString(JsonObject json, String key, [String defaultValue = '']) {
  return json[key] as String? ?? defaultValue;
}

int jsonInt(JsonObject json, String key, [int defaultValue = 0]) {
  return tryJsonInt(json[key]) ?? defaultValue;
}

double jsonDouble(JsonObject json, String key, [double defaultValue = 0]) {
  return tryJsonDouble(json[key]) ?? defaultValue;
}

int? tryJsonInt(Object? value) {
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

double? tryJsonDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

bool jsonBool(JsonObject json, String key, [bool defaultValue = false]) {
  return json[key] as bool? ?? defaultValue;
}

List<dynamic> jsonList(JsonObject json, String key) {
  return json[key] as List<dynamic>? ?? const <dynamic>[];
}

List<String> jsonStringList(JsonObject json, String key) {
  return jsonList(
    json,
    key,
  ).map((value) => value as String).toList(growable: false);
}

List<int> jsonIntList(JsonObject json, String key) {
  return jsonList(
    json,
    key,
  ).map((value) => tryJsonInt(value) ?? 0).toList(growable: false);
}

DateTime? parseRfc3339(Object? value) {
  if (value == null || value == '') {
    return null;
  }
  return DateTime.parse(value as String).toUtc();
}

String? formatRfc3339(DateTime? value) {
  if (value == null) {
    return null;
  }
  final utc = value.toUtc();
  final formatted = utc.toIso8601String();
  if (utc.millisecond == 0 && utc.microsecond == 0) {
    return formatted.replaceFirst('.000Z', 'Z');
  }
  return formatted;
}
