import 'json_utils.dart';

class CompetitionLevel {
  const CompetitionLevel({
    this.code = '',
    this.name = '',
    this.sortOrder = 0,
    this.stages = const <String>[],
  });

  factory CompetitionLevel.fromJson(JsonObject json) => CompetitionLevel(
    code: jsonString(json, 'code'),
    name: jsonString(json, 'name'),
    sortOrder: jsonInt(json, 'sort_order'),
    stages: jsonStringList(json, 'stages'),
  );

  final String code;
  final String name;
  final int sortOrder;
  final List<String> stages;
}

class CompetitionTrack {
  const CompetitionTrack({
    required this.id,
    this.subjectId = 0,
    this.code = '',
    this.name = '',
    this.levels = const <CompetitionLevel>[],
    this.sortOrder = 0,
    this.version = '',
    this.reviewStatus = '',
    this.joined = false,
  });

  factory CompetitionTrack.fromJson(JsonObject json) => CompetitionTrack(
    id: jsonInt(json, 'id'),
    subjectId: jsonInt(json, 'subject_id'),
    code: jsonString(json, 'code'),
    name: jsonString(json, 'name'),
    levels: jsonList(json, 'levels')
        .map((value) => CompetitionLevel.fromJson(asJsonObject(value)))
        .toList(growable: false),
    sortOrder: jsonInt(json, 'sort_order'),
    version: jsonString(json, 'version'),
    reviewStatus: jsonString(json, 'review_status'),
    joined: jsonBool(json, 'joined'),
  );

  final int id;
  final int subjectId;
  final String code;
  final String name;
  final List<CompetitionLevel> levels;
  final int sortOrder;
  final String version;
  final String reviewStatus;
  final bool joined;
}

class CompetitionAccess {
  const CompetitionAccess({this.allowed = false, this.reason = ''});

  factory CompetitionAccess.fromJson(JsonObject json) => CompetitionAccess(
    allowed: jsonBool(json, 'allowed'),
    reason: jsonString(json, 'reason'),
  );

  final bool allowed;
  final String reason;
}

class CompetitionTrackPage {
  const CompetitionTrackPage({this.tracks = const [], required this.access});

  factory CompetitionTrackPage.fromJson(JsonObject json) =>
      CompetitionTrackPage(
        tracks: jsonList(json, 'tracks')
            .map((value) => CompetitionTrack.fromJson(asJsonObject(value)))
            .toList(growable: false),
        access: CompetitionAccess.fromJson(asJsonObject(json['access'])),
      );

  final List<CompetitionTrack> tracks;
  final CompetitionAccess access;
}

class CompetitionNode {
  const CompetitionNode({
    required this.id,
    this.code = '',
    this.subjectId = 0,
    this.trackId = 0,
    this.parentId,
    this.name = '',
    this.level = 0,
    this.sortOrder = 0,
    this.competitionLevel = '',
    this.summary = '',
  });

  factory CompetitionNode.fromJson(JsonObject json) => CompetitionNode(
    id: jsonInt(json, 'id'),
    code: jsonString(json, 'code'),
    subjectId: jsonInt(json, 'subject_id'),
    trackId: jsonInt(json, 'track_id'),
    parentId: tryJsonInt(json['parent_id']),
    name: jsonString(json, 'name'),
    level: jsonInt(json, 'level'),
    sortOrder: jsonInt(json, 'sort_order'),
    competitionLevel: jsonString(json, 'competition_level'),
    summary: jsonString(json, 'summary'),
  );

  final int id;
  final String code;
  final int subjectId;
  final int trackId;
  final int? parentId;
  final String name;
  final int level;
  final int sortOrder;
  final String competitionLevel;
  final String summary;
}

class CompetitionEdge {
  const CompetitionEdge({
    required this.id,
    this.fromKp = 0,
    this.toKp = 0,
    this.type = '',
    this.weight = 0,
    this.fromName = '',
    this.toName = '',
    this.crossesCurriculum = false,
  });

  factory CompetitionEdge.fromJson(JsonObject json) => CompetitionEdge(
    id: jsonInt(json, 'id'),
    fromKp: jsonInt(json, 'from_kp'),
    toKp: jsonInt(json, 'to_kp'),
    type: jsonString(json, 'type'),
    weight: jsonDouble(json, 'weight'),
    fromName: jsonString(json, 'from_name'),
    toName: jsonString(json, 'to_name'),
    crossesCurriculum: jsonBool(json, 'crosses_curriculum'),
  );

  final int id;
  final int fromKp;
  final int toKp;
  final String type;
  final double weight;
  final String fromName;
  final String toName;
  final bool crossesCurriculum;
}

class CompetitionTree {
  const CompetitionTree({
    required this.track,
    this.nodes = const [],
    this.edges = const [],
  });

  factory CompetitionTree.fromJson(JsonObject json) => CompetitionTree(
    track: CompetitionTrack.fromJson(asJsonObject(json['track'])),
    nodes: jsonList(json, 'nodes')
        .map((value) => CompetitionNode.fromJson(asJsonObject(value)))
        .toList(growable: false),
    edges: jsonList(json, 'edges')
        .map((value) => CompetitionEdge.fromJson(asJsonObject(value)))
        .toList(growable: false),
  );

  final CompetitionTrack track;
  final List<CompetitionNode> nodes;
  final List<CompetitionEdge> edges;
}

class CompetitionTag {
  const CompetitionTag({
    required this.id,
    this.code = '',
    this.facet = '',
    this.subjectId = 0,
    this.trackId = 0,
    this.name = '',
    this.organizer = '',
    this.stages = const <String>[],
    this.whitelistYears = const <int>[],
    this.visibility = '',
    this.origin = '',
    this.sortOrder = 0,
    this.deprecated = false,
  });

  factory CompetitionTag.fromJson(JsonObject json) => CompetitionTag(
    id: jsonInt(json, 'id'),
    code: jsonString(json, 'code'),
    facet: jsonString(json, 'facet'),
    subjectId: jsonInt(json, 'subject_id'),
    trackId: jsonInt(json, 'track_id'),
    name: jsonString(json, 'name'),
    organizer: jsonString(json, 'organizer'),
    stages: jsonStringList(json, 'stages'),
    whitelistYears: jsonIntList(json, 'whitelist_years'),
    visibility: jsonString(json, 'visibility'),
    origin: jsonString(json, 'origin'),
    sortOrder: jsonInt(json, 'sort_order'),
    deprecated: jsonBool(json, 'deprecated'),
  );

  final int id;
  final String code;
  final String facet;
  final int subjectId;
  final int trackId;
  final String name;
  final String organizer;
  final List<String> stages;
  final List<int> whitelistYears;
  final String visibility;
  final String origin;
  final int sortOrder;
  final bool deprecated;
}

class CompetitionTagPage {
  const CompetitionTagPage({this.tags = const [], this.nextCursor = ''});

  factory CompetitionTagPage.fromJson(JsonObject json) => CompetitionTagPage(
    tags: jsonList(json, 'tags')
        .map((value) => CompetitionTag.fromJson(asJsonObject(value)))
        .toList(growable: false),
    nextCursor: jsonString(json, 'next_cursor'),
  );

  final List<CompetitionTag> tags;
  final String nextCursor;
}

class RichTextContent {
  const RichTextContent({this.text = '', this.latex = ''});

  factory RichTextContent.fromJson(JsonObject json) => RichTextContent(
    text: jsonString(json, 'text'),
    latex: jsonString(json, 'latex'),
  );

  final String text;
  final String latex;

  JsonObject toJson() => {'text': text, 'latex': latex};
}

class ContentCodeBlock {
  const ContentCodeBlock({
    this.language = '',
    this.source = '',
    this.caption = '',
  });

  factory ContentCodeBlock.fromJson(JsonObject json) => ContentCodeBlock(
    language: jsonString(json, 'language'),
    source: jsonString(json, 'source'),
    caption: jsonString(json, 'caption'),
  );

  final String language;
  final String source;
  final String caption;
}

class ContentRubricItem {
  const ContentRubricItem({this.point = '', this.score = 0});

  factory ContentRubricItem.fromJson(JsonObject json) => ContentRubricItem(
    point: jsonString(json, 'point'),
    score: jsonDouble(json, 'score'),
  );

  final String point;
  final double score;
}

class ContentProblemPart {
  const ContentProblemPart({
    this.label = '',
    this.prompt = const RichTextContent(),
    this.answerType = '',
    this.options = const <String>[],
    this.answer = '',
    this.solution = '',
    this.maxScore = 0,
    this.rubric = const <ContentRubricItem>[],
  });

  factory ContentProblemPart.fromJson(JsonObject json) => ContentProblemPart(
    label: jsonString(json, 'label'),
    prompt: RichTextContent.fromJson(asJsonObject(json['prompt'])),
    answerType: jsonString(json, 'answer_type'),
    options: jsonStringList(json, 'options'),
    answer: jsonString(json, 'answer'),
    solution: jsonString(json, 'solution'),
    maxScore: jsonDouble(json, 'max_score'),
    rubric: jsonList(json, 'rubric')
        .map((value) => ContentRubricItem.fromJson(asJsonObject(value)))
        .toList(growable: false),
  );

  final String label;
  final RichTextContent prompt;
  final String answerType;
  final List<String> options;
  final String answer;
  final String solution;
  final double maxScore;
  final List<ContentRubricItem> rubric;
}

class ContentProposedTag {
  const ContentProposedTag({this.key = '', this.facet = '', this.name = ''});

  factory ContentProposedTag.fromJson(JsonObject json) => ContentProposedTag(
    key: jsonString(json, 'key'),
    facet: jsonString(json, 'facet'),
    name: jsonString(json, 'name'),
  );

  final String key;
  final String facet;
  final String name;
}

class ContentProblem {
  const ContentProblem({
    this.title = '',
    this.stem = const RichTextContent(),
    this.codeBlocks = const <ContentCodeBlock>[],
    this.images = const <String>[],
    this.parts = const <ContentProblemPart>[],
    this.kpIds = const <int>[],
    this.competitionLevel = '',
    this.stages = const <String>[],
    this.difficulty = 0,
    this.tagIds = const <int>[],
    this.proposedTags = const <ContentProposedTag>[],
    this.provenance = const <String, dynamic>{},
    this.rights = const <String, dynamic>{},
  });

  factory ContentProblem.fromJson(JsonObject json) => ContentProblem(
    title: jsonString(json, 'title'),
    stem: RichTextContent.fromJson(asJsonObject(json['stem'])),
    codeBlocks: jsonList(json, 'code_blocks')
        .map((value) => ContentCodeBlock.fromJson(asJsonObject(value)))
        .toList(growable: false),
    images: jsonStringList(json, 'images'),
    parts: jsonList(json, 'parts')
        .map((value) => ContentProblemPart.fromJson(asJsonObject(value)))
        .toList(growable: false),
    kpIds: jsonIntList(json, 'kp_ids'),
    competitionLevel: jsonString(json, 'competition_level'),
    stages: jsonStringList(json, 'stages'),
    difficulty: jsonInt(json, 'difficulty'),
    tagIds: jsonIntList(json, 'tag_ids'),
    proposedTags: jsonList(json, 'proposed_tags')
        .map((value) => ContentProposedTag.fromJson(asJsonObject(value)))
        .toList(growable: false),
    provenance: asJsonObject(json['provenance']),
    rights: asJsonObject(json['rights']),
  );

  final String title;
  final RichTextContent stem;
  final List<ContentCodeBlock> codeBlocks;
  final List<String> images;
  final List<ContentProblemPart> parts;
  final List<int> kpIds;
  final String competitionLevel;
  final List<String> stages;
  final int difficulty;
  final List<int> tagIds;
  final List<ContentProposedTag> proposedTags;
  final JsonObject provenance;
  final JsonObject rights;
}

class ContentPaperItem {
  const ContentPaperItem({this.contentId = '', this.revision = 0});

  factory ContentPaperItem.fromJson(JsonObject json) => ContentPaperItem(
    contentId: jsonString(json, 'content_id'),
    revision: jsonInt(json, 'revision'),
  );

  final String contentId;
  final int revision;
}

class ContentPaperSection {
  const ContentPaperSection({
    this.title = '',
    this.items = const <ContentPaperItem>[],
  });

  factory ContentPaperSection.fromJson(JsonObject json) => ContentPaperSection(
    title: jsonString(json, 'title'),
    items: jsonList(json, 'items')
        .map((value) => ContentPaperItem.fromJson(asJsonObject(value)))
        .toList(growable: false),
  );

  final String title;
  final List<ContentPaperItem> items;
}

class ContentPaper {
  const ContentPaper({
    this.title = '',
    this.contestTagId = 0,
    this.year = 0,
    this.round = '',
    this.durationMinutes = 0,
    this.stages = const <String>[],
    this.competitionLevel = '',
    this.trackId = 0,
    this.sections = const <ContentPaperSection>[],
    this.instructions = '',
    this.rights = const <String, dynamic>{},
  });

  factory ContentPaper.fromJson(JsonObject json) => ContentPaper(
    title: jsonString(json, 'title'),
    contestTagId: jsonInt(json, 'contest_tag_id'),
    year: jsonInt(json, 'year'),
    round: jsonString(json, 'round'),
    durationMinutes: jsonInt(json, 'duration_minutes'),
    stages: jsonStringList(json, 'stages'),
    competitionLevel: jsonString(json, 'competition_level'),
    trackId: jsonInt(json, 'track_id'),
    sections: jsonList(json, 'sections')
        .map((value) => ContentPaperSection.fromJson(asJsonObject(value)))
        .toList(growable: false),
    instructions: jsonString(json, 'instructions'),
    rights: asJsonObject(json['rights']),
  );

  final String title;
  final int contestTagId;
  final int year;
  final String round;
  final int durationMinutes;
  final List<String> stages;
  final String competitionLevel;
  final int trackId;
  final List<ContentPaperSection> sections;
  final String instructions;
  final JsonObject rights;
}

class ContentDocument {
  const ContentDocument({
    required this.id,
    this.kind = '',
    this.subjectId = 0,
    this.authorId,
    this.revision = 0,
    this.publishedRevision,
    this.status = '',
    this.reviewerId,
    this.reviewNote = '',
    this.origin = '',
    this.problem,
    this.paper,
  });

  factory ContentDocument.fromJson(JsonObject json) => ContentDocument(
    id: jsonString(json, 'id'),
    kind: jsonString(json, 'kind'),
    subjectId: jsonInt(json, 'subject_id'),
    authorId: json['author_id'] as String?,
    revision: jsonInt(json, 'revision'),
    publishedRevision: tryJsonInt(json['published_revision']),
    status: jsonString(json, 'status'),
    reviewerId: json['reviewer_id'] as String?,
    reviewNote: jsonString(json, 'review_note'),
    origin: jsonString(json, 'origin'),
    problem: json['problem'] == null
        ? null
        : ContentProblem.fromJson(asJsonObject(json['problem'])),
    paper: json['paper'] == null
        ? null
        : ContentPaper.fromJson(asJsonObject(json['paper'])),
  );

  final String id;
  final String kind;
  final int subjectId;
  final String? authorId;
  final int revision;
  final int? publishedRevision;
  final String status;
  final String? reviewerId;
  final String reviewNote;
  final String origin;
  final ContentProblem? problem;
  final ContentPaper? paper;

  String get title => problem?.title ?? paper?.title ?? id;
}

class ContentPage {
  const ContentPage({
    this.items = const <ContentDocument>[],
    this.canReview = false,
    this.canManageReviewers = false,
    this.hasMore = false,
    this.nextCursor = '',
  });

  factory ContentPage.fromJson(JsonObject json) => ContentPage(
    items: jsonList(json, 'items')
        .map((value) => ContentDocument.fromJson(asJsonObject(value)))
        .toList(growable: false),
    canReview: jsonBool(json, 'can_review'),
    canManageReviewers: jsonBool(json, 'can_manage_reviewers'),
    hasMore: jsonBool(json, 'has_more'),
    nextCursor: jsonString(json, 'next_cursor'),
  );

  final List<ContentDocument> items;
  final bool canReview;
  final bool canManageReviewers;
  final bool hasMore;
  final String nextCursor;
}
