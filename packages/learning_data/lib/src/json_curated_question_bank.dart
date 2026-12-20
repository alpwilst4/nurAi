import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:learning_domain/learning_domain.dart';

/// Loads and validates copyright-clean curated question templates from JSON.
/// Never stores raw corpus passage text; only `passage_id` references.
final class JsonCuratedQuestionBank implements CuratedQuestionBankPort {
  JsonCuratedQuestionBank({
    required Future<String> Function() jsonLoader,
  }) : _jsonLoader = jsonLoader;

  factory JsonCuratedQuestionBank.fromJsonString(String rawJson) {
    return JsonCuratedQuestionBank(
      jsonLoader: () async => rawJson,
    );
  }

  /// Built-in legally clean synthetic question bank matching `SyntheticCorpusRepository`
  /// and `starter_corpus_pack.db` so headless tests and minimal installs always work.
  factory JsonCuratedQuestionBank.defaultSynthetic() {
    return JsonCuratedQuestionBank(
      jsonLoader: () async => jsonEncode(<String, Object?>{
        'schema_version': 1,
        'questions': _defaultSyntheticQuestions,
      }),
    );
  }

  final Future<String> Function() _jsonLoader;
  List<CuratedQuestionTemplate>? _cached;

  @override
  Future<Result<List<CuratedQuestionTemplate>, DomainFailure>>
      loadTemplates() async {
    final cached = _cached;
    if (cached != null) {
      return Success<List<CuratedQuestionTemplate>, DomainFailure>(cached);
    }
    try {
      final raw = await _jsonLoader();
      final decoded = jsonDecode(raw);
      final List<dynamic> list;
      if (decoded is Map<String, dynamic> && decoded['questions'] is List) {
        list = decoded['questions'] as List<dynamic>;
      } else if (decoded is List) {
        list = decoded;
      } else {
        return const FailureResult<List<CuratedQuestionTemplate>, DomainFailure>(
          CorpusNotFoundFailure('Curated question bank JSON has invalid root.'),
        );
      }

      final templates = <CuratedQuestionTemplate>[];
      final seenIds = <String>{};

      for (final item in list) {
        if (item is! Map<String, dynamic>) continue;
        final parsed = _parseTemplate(item);
        if (parsed == null) continue;
        if (!seenIds.add(parsed.questionId)) continue;
        templates.add(parsed);
      }

      _cached = List<CuratedQuestionTemplate>.unmodifiable(templates);
      return Success<List<CuratedQuestionTemplate>, DomainFailure>(_cached!);
    } catch (e) {
      return FailureResult<List<CuratedQuestionTemplate>, DomainFailure>(
        CorpusNotFoundFailure('Failed to parse curated question bank: $e'),
      );
    }
  }

  static CuratedQuestionTemplate? _parseTemplate(Map<String, dynamic> map) {
    final questionId = (map['question_id'] as String?)?.trim() ?? '';
    final passageId = (map['passage_id'] as String?)?.trim() ?? '';
    final workId = (map['work_id'] as String?)?.trim() ?? '';
    final themeCode = (map['theme_code'] as String?)?.trim() ?? '';
    final promptTr = (map['prompt_tr'] as String?)?.trim() ?? '';
    final correctOptionId = (map['correct_option_id'] as String?)?.trim() ?? '';
    final explanationTr = (map['explanation_tr'] as String?)?.trim() ?? '';

    if (questionId.isEmpty ||
        passageId.isEmpty ||
        workId.isEmpty ||
        promptTr.isEmpty ||
        correctOptionId.isEmpty ||
        explanationTr.isEmpty) {
      return null;
    }

    final rawOptions = map['options'];
    if (rawOptions is! List || rawOptions.length != 4) return null;
    final options = <QuestionOption>[];
    final optionIds = <String>{};
    for (final rawOpt in rawOptions) {
      if (rawOpt is! Map<String, dynamic>) return null;
      final optId = (rawOpt['id'] as String?)?.trim() ?? '';
      final textTr = (rawOpt['text_tr'] as String?)?.trim() ?? '';
      if (optId.isEmpty || textTr.isEmpty || !optionIds.add(optId)) {
        return null;
      }
      options.add(QuestionOption(id: optId, textTr: textTr));
    }
    if (!optionIds.contains(correctOptionId)) return null;

    final rawConcepts = map['concept_keys'];
    final concepts = <String>[
      if (rawConcepts is List)
        for (final c in rawConcepts)
          if (c is String && c.trim().isNotEmpty) c.trim(),
    ];

    final tierRaw = (map['tier'] as String?)?.trim() ?? 'deep_comprehension';
    final tier = switch (tierRaw) {
      'lexical_anchor' => QuestionTier.lexicalAnchor,
      'theme_context' => QuestionTier.themeContext,
      _ => QuestionTier.deepComprehension,
    };

    final difficulty = ((map['difficulty'] as num?)?.toInt() ?? 2).clamp(1, 3);

    return CuratedQuestionTemplate(
      questionId: questionId,
      passageId: PassageId(passageId),
      workId: workId,
      themeCode: themeCode.isEmpty ? 'genel_kavramlar' : themeCode,
      conceptKeys: concepts.isNotEmpty ? concepts : <String>[themeCode],
      tier: tier,
      promptTr: promptTr,
      options: options,
      correctOptionId: correctOptionId,
      explanationTr: explanationTr,
      difficulty: difficulty,
    );
  }

  static const List<Map<String, Object?>> _defaultSyntheticQuestions =
      <Map<String, Object?>>[
    <String, Object?>{
      'question_id': 'CUR-SYN-001',
      'passage_id': 'SYN-TR-YEIS-001',
      'work_id': 'SYN-WORK-01',
      'theme_code': 'umutsuzluk_basarisizlik',
      'concept_keys': <String>['yes', 'umit', 'hikmet'],
      'tier': 'deep_comprehension',
      'difficulty': 1,
      'prompt_tr': 'Bu pasajda temel olarak ne anlatılmak istenmiştir?',
      'options': <Map<String, String>>[
        <String, String>{
          'id': 'a',
          'text_tr':
              'Yeis ve ümitsizlik gayreti kıran bir engeldir; zorluklara hikmet ve ümit nazarıyla bakılmalıdır.',
        },
        <String, String>{
          'id': 'b',
          'text_tr':
              'Zorluklar karşısında bütün çalışmayı bırakıp yalnızca sonucun kendiliğinden değişmesini beklemek gerekir.',
        },
        <String, String>{
          'id': 'c',
          'text_tr':
              'İnsan karşılaştığı her sıkıntıda ümitsizliğe kapılarak geçmiş hatalarına odaklanmalıdır.',
        },
        <String, String>{
          'id': 'd',
          'text_tr':
              'Hikmetli bakış açısı yalnızca rahat zamanlarda geçerlidir, imtihan anında anlamını yitirir.',
        },
      ],
      'correct_option_id': 'a',
      'explanation_tr':
          'Pasajda yeis ve ümitsizliğin insanın azmini kıran bir engel olduğu vurgulanır; doğru tutum zorluklara hikmet ve ümit nazarıyla bakmaktır.',
    },
    <String, Object?>{
      'question_id': 'CUR-SYN-002',
      'passage_id': 'SYN-TR-SABR-002',
      'work_id': 'SYN-WORK-01',
      'theme_code': 'umutsuzluk_basarisizlik',
      'concept_keys': <String>['sabir', 'metanet'],
      'tier': 'deep_comprehension',
      'difficulty': 2,
      'prompt_tr':
          'Pasaja göre sabır kuvveti nasıl kullanıldığında darlık hafifler?',
      'options': <Map<String, String>>[
        <String, String>{
          'id': 'a',
          'text_tr':
              'Geçmiş ve gelecek endişelerine dağıtılmayıp bulunulan ana odaklandığında.',
        },
        <String, String>{
          'id': 'b',
          'text_tr':
              'Gelecekte çıkabilecek bütün ihtimalleri şimdiden hesaplayıp kaygılanıldığında.',
        },
        <String, String>{
          'id': 'c',
          'text_tr':
              'Geçmişte yaşanan her sıkıntı sürekli zihinde taze tutulduğunda.',
        },
        <String, String>{
          'id': 'd',
          'text_tr':
              'Sabır yerine şikâyet ederek sıkıntının başkalarına aktarılmasıyla.',
        },
      ],
      'correct_option_id': 'a',
      'explanation_tr':
          'Metinde sabır kuvvetinin geçmişe ve geleceğe dağıtılmayıp bulunulan ana teksif edildiğinde darlığın hafifleyeceği açıkça ifade edilir.',
    },
    <String, Object?>{
      'question_id': 'CUR-SYN-003',
      'passage_id': 'SYN-TR-RIZK-003',
      'work_id': 'SYN-WORK-02',
      'theme_code': 'gecim_rizik_kaygisi',
      'concept_keys': <String>['tevekkul', 'iktisat', 'rizik'],
      'tier': 'deep_comprehension',
      'difficulty': 1,
      'prompt_tr':
          'Bu pasajda tevekkül kavramı hangi doğru çerçeveyle anlatılmıştır?',
      'options': <Map<String, String>>[
        <String, String>{
          'id': 'a',
          'text_tr':
              'İktisat ve çalışma ile sebeplere riayet edip sonucu Rahmete bırakmaktır.',
        },
        <String, String>{
          'id': 'b',
          'text_tr':
              'Sebepleri tamamen reddedip hiçbir gayret göstermeden beklemektir.',
        },
        <String, String>{
          'id': 'c',
          'text_tr':
              'Rızkı yalnızca kendi gücüyle garanti altına almaya çalışıp neticeden kaygılanmaktır.',
        },
        <String, String>{
          'id': 'd',
          'text_tr':
              'İktisadı bırakarak kazancın tamamını anında tüketmektir.',
        },
      ],
      'correct_option_id': 'a',
      'explanation_tr':
          'Pasaj tevekkülün sebepleri bütün bütün reddetmek olmadığını; iktisat ve çalışma ile sebeplere uyup neticeyi Rahmete bırakmak olduğunu belirtir.',
    },
    <String, Object?>{
      'question_id': 'CUR-SYN-004',
      'passage_id': 'SYN-TR-UHUV-004',
      'work_id': 'SYN-WORK-03',
      'theme_code': 'kirginlik_kuskunluk_kin',
      'concept_keys': <String>['uhuvvet', 'insaf'],
      'tier': 'deep_comprehension',
      'difficulty': 2,
      'prompt_tr':
          'Bu pasaja göre kalbe huzur veren tutum aşağıdakilerden hangisidir?',
      'options': <Map<String, String>>[
        <String, String>{
          'id': 'a',
          'text_tr':
              'Kırgınlık ve düşmanlık yerine kardeşlik bağlarını gözetip insaflı davranmak.',
        },
        <String, String>{
          'id': 'b',
          'text_tr':
              'Kırgınlığı uzun süre koruyarak karşı tarafın hatalarını büyütmek.',
        },
        <String, String>{
          'id': 'c',
          'text_tr':
              'Ortak bağları tamamen kesip kendi haklılığını ispatlamaya çalışmak.',
        },
        <String, String>{
          'id': 'd',
          'text_tr':
              'İnsaf ölçüsünü bir kenara bırakıp sert tepki göstermek.',
        },
      ],
      'correct_option_id': 'a',
      'explanation_tr':
          'Metinde kırgınlık ve adavet yerine uhuvvet bağlarını gözetmenin ve insaf ölçüsüyle hareket etmenin kalbe huzur vereceği anlatılır.',
    },
    <String, Object?>{
      'question_id': 'CUR-SYN-005',
      'passage_id': 'SYN-TR-VESV-005',
      'work_id': 'SYN-WORK-04',
      'theme_code': 'vesvese_takinti_suphe',
      'concept_keys': <String>['vesvese', 'ehemmiyet'],
      'tier': 'deep_comprehension',
      'difficulty': 1,
      'prompt_tr': 'Pasajda vesvesenin büyüme ve sönme sebebi neye bağlanır?',
      'options': <Map<String, String>>[
        <String, String>{
          'id': 'a',
          'text_tr':
              'Önem verildikçe büyür; önem vermeyip geçildiğinde küçülür ve kaybolur.',
        },
        <String, String>{
          'id': 'b',
          'text_tr':
              'Üzerinde saatlerce düşünüp tartışıldıkça kendiliğinden yok olur.',
        },
        <String, String>{
          'id': 'c',
          'text_tr':
              'Görmezden gelindikçe mutlaka daha tehlikeli hâle gelir.',
        },
        <String, String>{
          'id': 'd',
          'text_tr':
              'Vesvesenin büyümesi yalnızca dış çevredeki seslere bağlıdır.',
        },
      ],
      'correct_option_id': 'a',
      'explanation_tr':
          'Pasajda vesvesenin ehemmiyet verildikçe büyüdüğü, ehemmiyet vermeyip geçildiğinde ise küçülüp kaybolduğu belirtilir.',
    },
  ];
}
