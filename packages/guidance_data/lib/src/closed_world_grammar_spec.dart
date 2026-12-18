import 'package:core_domain/core_domain.dart';

/// Generates token-level grammar constraints (llama.cpp GBNF & LiteRT JSON Schema)
/// dynamically restricting `cited_passage_ids` to the EXACT retrieved canonical IDs.
/// This makes it mathematically impossible for a 2B/4B model to sample a fabricated ID token.
final class ClosedWorldGrammarSpec {
  const ClosedWorldGrammarSpec._();

  static String buildDynamicGbnf({
    required List<PassageId> allowedPassageIds,
    required List<String> allowedThemeCodes,
  }) {
    if (allowedPassageIds.isEmpty) {
      throw ArgumentError('allowedPassageIds must not be empty');
    }

    final passageIdRule = allowedPassageIds
        .map((id) => '"\\"${_escapeGbnfLiteral(id.value)}\\""')
        .join(' | ');

    final themeRule = allowedThemeCodes.isEmpty
        ? 'string'
        : allowedThemeCodes
            .map((code) => '"\\"${_escapeGbnfLiteral(code)}\\""')
            .join(' | ');

    return '''
root ::= "{" ws "\\"detected_theme_codes\\"" ws ":" ws theme-array "," ws "\\"claims\\"" ws ":" ws claim-array "," ws "\\"abstain\\"" ws ":" ws boolean ws "}"
theme-array ::= "[" ws (theme-id ("," ws theme-id)*)? ws "]"
theme-id ::= $themeRule
claim-array ::= "[" ws (claim ("," ws claim){0,3})? ws "]"
claim ::= "{" ws "\\"claim_type\\"" ws ":" ws claim-type "," ws "\\"text\\"" ws ":" ws safe-string "," ws "\\"cited_passage_ids\\"" ws ":" ws passage-id-array "," ws "\\"contains_personal_verdict\\"" ws ":" ws boolean ws "}"
claim-type ::= "\\"passage_summary\\"" | "\\"lexical_gloss\\"" | "\\"situation_bridge\\""
passage-id-array ::= "[" ws passage-id ("," ws passage-id){0,2} ws "]"
passage-id ::= $passageIdRule
boolean ::= "true" | "false"
safe-string ::= "\\"" [^"\\\\\\n\\r]{10,280} "\\""
string ::= "\\"" [^"\\\\\\n\\r]{1,64} "\\""
ws ::= [ \\t\\n]*
''';
  }

  static Map<String, Object?> buildStrictJsonSchema({
    required List<PassageId> allowedPassageIds,
    required List<String> allowedThemeCodes,
  }) {
    return <String, Object?>{
      'type': 'object',
      'additionalProperties': false,
      'required': <String>['detected_theme_codes', 'claims', 'abstain'],
      'properties': <String, Object?>{
        'detected_theme_codes': <String, Object?>{
          'type': 'array',
          'maxItems': 3,
          'items': allowedThemeCodes.isEmpty
              ? <String, Object?>{'type': 'string'}
              : <String, Object?>{
                  'type': 'string',
                  'enum': allowedThemeCodes,
                },
        },
        'claims': <String, Object?>{
          'type': 'array',
          'maxItems': 4,
          'items': <String, Object?>{
            'type': 'object',
            'additionalProperties': false,
            'required': <String>[
              'claim_type',
              'text',
              'cited_passage_ids',
              'contains_personal_verdict',
            ],
            'properties': <String, Object?>{
              'claim_type': <String, Object?>{
                'type': 'string',
                'enum': <String>[
                  'passage_summary',
                  'lexical_gloss',
                  'situation_bridge',
                ],
              },
              'text': <String, Object?>{
                'type': 'string',
                'minLength': 10,
                'maxLength': 280,
              },
              'cited_passage_ids': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 3,
                'items': <String, Object?>{
                  'type': 'string',
                  'enum': allowedPassageIds
                      .map((e) => e.value)
                      .toList(growable: false),
                },
              },
              'contains_personal_verdict': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        'abstain': <String, Object?>{'type': 'boolean'},
      },
    };
  }

  static String _escapeGbnfLiteral(String input) {
    return input.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  }
}
