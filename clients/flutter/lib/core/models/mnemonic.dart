import 'json_utils.dart';

class MnemonicLine {
  const MnemonicLine({
    required this.text,
    required this.meaning,
    this.formulaAnchors = const [],
  });

  factory MnemonicLine.fromJson(JsonObject json) => MnemonicLine(
    text: jsonString(json, 'text'),
    meaning: jsonString(json, 'meaning'),
    formulaAnchors: jsonStringList(json, 'formula_anchors'),
  );

  final String text;
  final String meaning;
  final List<String> formulaAnchors;

  JsonObject toJson() => {
    'text': text,
    'meaning': meaning,
    if (formulaAnchors.isNotEmpty) 'formula_anchors': formulaAnchors,
  };
}

class MnemonicRecallCard {
  const MnemonicRecallCard({
    required this.kind,
    required this.cue,
    required this.answer,
  });

  factory MnemonicRecallCard.fromJson(JsonObject json) => MnemonicRecallCard(
    kind: jsonString(json, 'kind'),
    cue: jsonString(json, 'cue'),
    answer: jsonString(json, 'answer'),
  );

  final String kind;
  final String cue;
  final String answer;

  JsonObject toJson() => {'kind': kind, 'cue': cue, 'answer': answer};
}

class MnemonicBody {
  const MnemonicBody({
    required this.title,
    required this.strategy,
    required this.lines,
    required this.cautions,
    required this.recallCards,
    required this.sourceContext,
    this.aiAssistance,
  });

  factory MnemonicBody.fromJson(JsonObject json) => MnemonicBody(
    title: jsonString(json, 'title'),
    strategy: jsonString(json, 'strategy'),
    lines: jsonList(
      json,
      'lines',
    ).map((item) => MnemonicLine.fromJson(asJsonObject(item))).toList(),
    cautions: jsonStringList(json, 'cautions'),
    recallCards: jsonList(
      json,
      'recall_cards',
    ).map((item) => MnemonicRecallCard.fromJson(asJsonObject(item))).toList(),
    sourceContext: asJsonObject(json['source_context']),
    aiAssistance: json['ai_assistance'] == null
        ? null
        : asJsonObject(json['ai_assistance']),
  );

  final String title;
  final String strategy;
  final List<MnemonicLine> lines;
  final List<String> cautions;
  final List<MnemonicRecallCard> recallCards;
  final JsonObject sourceContext;
  final JsonObject? aiAssistance;

  JsonObject toJson() => {
    'title': title,
    'strategy': strategy,
    'lines': lines.map((line) => line.toJson()).toList(),
    'cautions': cautions,
    'recall_cards': recallCards.map((card) => card.toJson()).toList(),
    'source_context': sourceContext,
    if (aiAssistance != null) 'ai_assistance': aiAssistance,
  };
}

class MnemonicContent {
  const MnemonicContent({
    required this.body,
    required this.sourceTitle,
    required this.license,
    this.id = '',
    this.status = '',
    this.sourceUrl = '',
    this.changeNote = '',
  });

  factory MnemonicContent.fromJson(JsonObject json) => MnemonicContent(
    id: jsonString(json, 'id'),
    status: jsonString(json, 'status'),
    body: MnemonicBody.fromJson(asJsonObject(json['mnemonic'])),
    sourceTitle: jsonString(json, 'source_title'),
    sourceUrl: jsonString(json, 'source_url'),
    license: jsonString(json, 'license'),
    changeNote: jsonString(json, 'change_note'),
  );

  final String id;
  final String status;
  final MnemonicBody body;
  final String sourceTitle;
  final String sourceUrl;
  final String license;
  final String changeNote;

  JsonObject toJson() => {
    'mnemonic': body.toJson(),
    'source_title': sourceTitle,
    if (sourceUrl.isNotEmpty) 'source_url': sourceUrl,
    'license': license,
    if (changeNote.isNotEmpty) 'change_note': changeNote,
  };
}
