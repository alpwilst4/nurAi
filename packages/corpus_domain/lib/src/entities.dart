import 'package:core_domain/core_domain.dart';

/// Explicit speaker role preventing false attribution in letters/quotes.
enum SpeakerRole {
  author,
  recipient,
  quotedPerson,
  quranVerse,
  hadith,
  prayer,
  editorialHeader,
}

/// Action-level license flags derived from signed publisher documentation.
final class RightsFlags {
  const RightsFlags({
    required this.licenseDocRef,
    required this.allowDisplay,
    required this.allowOfflineCopy,
    required this.allowFtsIndex,
    required this.allowVectorIndex,
    required this.allowModelTraining,
    required this.allowAudioSynthesis,
    this.maxShareChars = 500,
  });

  final String licenseDocRef;
  final bool allowDisplay;
  final bool allowOfflineCopy;
  final bool allowFtsIndex;
  final bool allowVectorIndex;
  final bool allowModelTraining;
  final bool allowAudioSynthesis;
  final int maxShareChars;
}

/// Summary of a canonical work with its active edition provenance.
final class WorkSummary {
  const WorkSummary({
    required this.workId,
    required this.canonicalTitle,
    required this.editionId,
    required this.publisherName,
    required this.langCode,
    required this.passageCount,
    this.publicationYear,
    this.licenseDocRef,
  });

  final String workId;
  final String canonicalTitle;
  final String editionId;
  final String publisherName;
  final String langCode;
  final int passageCount;
  final int? publicationYear;
  final String? licenseDocRef;
}

/// Immutable canonical passage loaded strictly from read-only corpus_pack.db.
final class Passage {
  const Passage({
    required this.id,
    required this.editionId,
    required this.workId,
    required this.workTitle,
    required this.publisherName,
    required this.chapterPath,
    required this.seqNo,
    required this.pageRef,
    required this.originalText,
    required this.sha256Utf8,
    required this.speakerRole,
    required this.speakerName,
    this.recipientName,
    this.duplicateClusterId,
  });

  final PassageId id;
  final String editionId;
  final String workId;
  final String workTitle;
  final String publisherName;
  final String chapterPath;
  final int seqNo;
  final String pageRef;
  final String originalText;
  final Sha256Hex sha256Utf8;
  final SpeakerRole speakerRole;
  final String speakerName;
  final String? recipientName;
  final String? duplicateClusterId;
}

/// Verified verbatim quote guaranteed to match corpus UTF-8 SHA-256 hash.
final class VerifiedCitation {
  const VerifiedCitation({
    required this.passage,
    required this.retrievalScore,
  });

  final Passage passage;
  final double retrievalScore;
}

/// Curated life-situation theme bridging modern user stories to Risale-i Nur concepts.
final class SituationTheme {
  const SituationTheme({
    required this.themeCode,
    required this.parentCategory,
    required this.displayTitleTr,
    required this.risaleConcepts,
    required this.triggerKeywordsNormalized,
  });

  final String themeCode;
  final String parentCategory;
  final String displayTitleTr;
  final List<String> risaleConcepts;
  final List<String> triggerKeywordsNormalized;
}

/// Dual-reviewer approved summary card used for 3-4 GB RAM devices and strict fallback.
final class VerifiedBridgeCard {
  const VerifiedBridgeCard({
    required this.cardId,
    required this.themeCode,
    required this.titleTr,
    required this.summaryStrictTr,
    required this.citedPassageIds,
    required this.reviewer1Id,
    required this.reviewer2Id,
    this.isRevoked = false,
  });

  final String cardId;
  final String themeCode;
  final String titleTr;
  final String summaryStrictTr;
  final List<PassageId> citedPassageIds;
  final String reviewer1Id;
  final String reviewer2Id;
  final bool isRevoked;
}

/// Lexicon definition entry separated from original passage text.
final class LexiconEntry {
  const LexiconEntry({
    required this.entryId,
    required this.headword,
    required this.shortGloss,
    required this.sourceLicense,
    this.ottomanScript,
    this.rootOrigin,
    this.contextualNote,
  });

  final String entryId;
  final String headword;
  final String shortGloss;
  final String sourceLicense;
  final String? ottomanScript;
  final String? rootOrigin;
  final String? contextualNote;
}

enum AlignmentRelationType { oneToOne, oneToMany, manyToMany, approximate }

enum AlignmentApprovalStatus { approved, candidate, rejected }

/// Explicitly labeled translation alignment; NEVER merged silently into original text (Section 06.2 & R47).
final class AlignedTranslation {
  const AlignedTranslation({
    required this.alignmentId,
    required this.sourcePassageId,
    required this.targetPassageId,
    required this.targetLangCode,
    required this.targetScriptCode,
    required this.targetText,
    required this.publisherName,
    required this.relationType,
    required this.confidenceScore,
    required this.approvalStatus,
    this.translatorName,
  });

  final String alignmentId;
  final PassageId sourcePassageId;
  final PassageId targetPassageId;
  final String targetLangCode;
  final String targetScriptCode;
  final String targetText;
  final String publisherName;
  final AlignmentRelationType relationType;
  final double confidenceScore;
  final AlignmentApprovalStatus approvalStatus;
  final String? translatorName;

  bool get isRtl =>
      targetScriptCode == 'Arab' ||
      targetLangCode == 'ar' ||
      targetLangCode == 'fa' ||
      targetLangCode == 'ur';
}
