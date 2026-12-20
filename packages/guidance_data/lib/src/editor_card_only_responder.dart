import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

/// LSP Implementation #1: Zero-generative-LLM responder for 3-4 GB RAM devices,
/// thermal/battery stress, and automatic safe fallback when LLM verification fails.
final class EditorCardOnlyResponder implements GroundedResponderPort {
  const EditorCardOnlyResponder({
    this.defaultReason = 'device_profile_or_safe_source_mode',
  });

  final String defaultReason;

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    return Success<GroundedAnswer, DomainFailure>(
      EditorCardOnlyAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        editorCards: request.approvedEditorCards,
        degradationReason: defaultReason,
        boundaryNotice: request.boundaryNotice,
        responseIntent: request.responseIntent,
        responseArchetype: request.responseArchetype,
      ),
    );
  }
}
