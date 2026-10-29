import 'json_utils.dart';

class MistakeContent {
  const MistakeContent({
    this.stemText = '',
    this.stemLatex = '',
    this.images = const <String>[],
    this.options = const <ChoiceOption>[],
    this.answer = '',
    this.myAnswer = '',
    this.analysis = '',
    this.noteImages = const <String>[],
  });

  factory MistakeContent.fromJson(JsonObject json) {
    return MistakeContent(
      stemText: jsonString(json, 'stem_text'),
      stemLatex: jsonString(json, 'stem_latex'),
      images: jsonStringList(json, 'images'),
      options: jsonList(json, 'options')
          .map((value) => ChoiceOption.fromJson(asJsonObject(value)))
          .toList(growable: false),
      answer: jsonString(json, 'answer'),
      myAnswer: jsonString(json, 'my_answer'),
      analysis: jsonString(json, 'analysis'),
      noteImages: jsonStringList(json, 'note_images'),
    );
  }

  final String stemText;
  final String stemLatex;
  final List<String> images;
  final List<ChoiceOption> options;
  final String answer;
  final String myAnswer;
  final String analysis;
  final List<String> noteImages;

  MistakeContent copyWith({
    String? stemText,
    String? stemLatex,
    List<String>? images,
    List<ChoiceOption>? options,
    String? answer,
    String? myAnswer,
    String? analysis,
    List<String>? noteImages,
  }) {
    return MistakeContent(
      stemText: stemText ?? this.stemText,
      stemLatex: stemLatex ?? this.stemLatex,
      images: images ?? this.images,
      options: options ?? this.options,
      answer: answer ?? this.answer,
      myAnswer: myAnswer ?? this.myAnswer,
      analysis: analysis ?? this.analysis,
      noteImages: noteImages ?? this.noteImages,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'stem_text': stemText,
      'stem_latex': stemLatex,
      'images': images,
      'options': options.map((option) => option.toJson()).toList(),
      'answer': answer,
      'my_answer': myAnswer,
      'analysis': analysis,
      'note_images': noteImages,
    };
  }
}

class ChoiceOption {
  const ChoiceOption({required this.key, this.text = ''});

  factory ChoiceOption.fromJson(JsonObject json) {
    return ChoiceOption(
      key: json['key'] as String,
      text: jsonString(json, 'text'),
    );
  }

  final String key;
  final String text;

  ChoiceOption copyWith({String? key, String? text}) {
    return ChoiceOption(key: key ?? this.key, text: text ?? this.text);
  }

  JsonObject toJson() {
    return <String, dynamic>{'key': key, 'text': text};
  }
}

class Mistake {
  Mistake({
    required this.id,
    this.subjectId = 0,
    this.content = const MistakeContent(),
    this.mastery = 'UNMASTERED',
    this.ocrStatus = 'NONE',
    this.source = '',
    this.difficulty = 0,
    this.tagIds = const <String>[],
    this.kpIds = const <int>[],
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? archivedAt,
  }) : createdAt = createdAt?.toUtc(),
       updatedAt = updatedAt?.toUtc(),
       archivedAt = archivedAt?.toUtc();

  factory Mistake.fromJson(JsonObject json) {
    return Mistake(
      id: json['id'] as String,
      subjectId: jsonInt(json, 'subject_id'),
      content: MistakeContent.fromJson(asJsonObject(json['content'])),
      mastery: jsonString(json, 'mastery', 'UNMASTERED'),
      ocrStatus: jsonString(json, 'ocr_status', 'NONE'),
      source: jsonString(json, 'source'),
      difficulty: jsonInt(json, 'difficulty'),
      tagIds: jsonStringList(json, 'tag_ids'),
      kpIds: jsonIntList(json, 'kp_ids'),
      createdAt: parseRfc3339(json['created_at']),
      updatedAt: parseRfc3339(json['updated_at']),
      archivedAt: parseRfc3339(json['archived_at']),
    );
  }

  final String id;
  final int subjectId;
  final MistakeContent content;
  final String mastery;
  final String ocrStatus;
  final String source;
  final int difficulty;
  final List<String> tagIds;
  final List<int> kpIds;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? archivedAt;

  bool get isArchived => archivedAt != null;

  Mistake withArchivedAt(DateTime? value) {
    return Mistake(
      id: id,
      subjectId: subjectId,
      content: content,
      mastery: mastery,
      ocrStatus: ocrStatus,
      source: source,
      difficulty: difficulty,
      tagIds: tagIds,
      kpIds: kpIds,
      createdAt: createdAt,
      updatedAt: updatedAt,
      archivedAt: value,
    );
  }

  /// Keeps [archivedAt]; use [withArchivedAt] to change it.
  Mistake copyWith({
    String? id,
    int? subjectId,
    MistakeContent? content,
    String? mastery,
    String? ocrStatus,
    String? source,
    int? difficulty,
    List<String>? tagIds,
    List<int>? kpIds,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Mistake(
      id: id ?? this.id,
      subjectId: subjectId ?? this.subjectId,
      content: content ?? this.content,
      mastery: mastery ?? this.mastery,
      ocrStatus: ocrStatus ?? this.ocrStatus,
      source: source ?? this.source,
      difficulty: difficulty ?? this.difficulty,
      tagIds: tagIds ?? this.tagIds,
      kpIds: kpIds ?? this.kpIds,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      archivedAt: archivedAt,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'subject_id': subjectId,
      'content': content.toJson(),
      'mastery': mastery,
      'ocr_status': ocrStatus,
      'source': source,
      'difficulty': difficulty,
      'tag_ids': tagIds,
      'kp_ids': kpIds,
      'created_at': formatRfc3339(createdAt),
      'updated_at': formatRfc3339(updatedAt),
      'archived_at': formatRfc3339(archivedAt),
    };
  }
}

class MistakePage {
  const MistakePage({required this.items, this.nextCursor = ''});

  final List<Mistake> items;
  final String nextCursor;
}

class Tag {
  Tag({
    required this.id,
    this.userId,
    this.name = '',
    this.type = 'CUSTOM',
    this.sortOrder = 0,
    this.mistakeCount,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : createdAt = createdAt?.toUtc(),
       updatedAt = updatedAt?.toUtc();

  factory Tag.fromJson(JsonObject json) {
    return Tag(
      id: json['id'] as String,
      userId: json['user_id'] as String?,
      name: jsonString(json, 'name'),
      type: jsonString(json, 'type', 'CUSTOM'),
      sortOrder: jsonInt(json, 'sort_order'),
      mistakeCount: tryJsonInt(json['mistake_count']),
      createdAt: parseRfc3339(json['created_at']),
      updatedAt: parseRfc3339(json['updated_at']),
    );
  }

  final String id;
  final String? userId;
  final String name;
  final String type;
  final int sortOrder;

  /// Mistakes carrying the tag; null when not computed.
  final int? mistakeCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isSystem => userId == null;

  Tag copyWith({
    String? id,
    String? userId,
    String? name,
    String? type,
    int? sortOrder,
    int? mistakeCount,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Tag(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      type: type ?? this.type,
      sortOrder: sortOrder ?? this.sortOrder,
      mistakeCount: mistakeCount ?? this.mistakeCount,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  JsonObject toJson() {
    return <String, dynamic>{
      'id': id,
      'user_id': userId,
      'name': name,
      'type': type,
      'sort_order': sortOrder,
      'created_at': formatRfc3339(createdAt),
      'updated_at': formatRfc3339(updatedAt),
    };
  }
}
