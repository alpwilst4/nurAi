import 'dart:math';

import 'entities.dart';

/// Full Recursive Language Learning (RLL) + SM-2/FSRS-inspired SRS scheduler.
///
/// Three reinforcing loops:
/// 1. Expanding spaced-repetition intervals (1d -> 3d -> 7d -> 14d+ -> 180d) so
///    mastered questions are not repeatedly shown.
/// 2. Intra-session re-queue: missed questions return 2–3 cards later in the same
///    session (max 2 retries per card) and are scheduled again in 12 hours.
/// 3. Recursive spiral scaffolding: missing a Tier 3 ("Burada ne anlatılmak istenmiş?")
///    card marks the concept as needing remediation so Tier 1 (lexical) & Tier 2 (theme)
///    prerequisites are surfaced first, before returning to Tier 3.
final class RecursiveLearningScheduler {
  const RecursiveLearningScheduler();

  static const int maxIntraSessionRetries = 2;
  static const Duration recentCorrectCooldown = Duration(hours: 6);
  static const Duration missedCardRequeueDelay = Duration(hours: 12);

  /// Computes updated per-question SRS progress after an attempt.
  QuestionProgress recordAttempt(
    QuestionProgress? existing, {
    required LearningQuestion question,
    required bool isCorrect,
    required DateTime nowUtc,
  }) {
    final primaryConcept = question.conceptKeys.isNotEmpty
        ? question.conceptKeys.first
        : question.themeCode;

    final prevReps = existing?.repetitions ?? 0;
    final prevLapses = existing?.lapses ?? 0;
    final prevEase = existing?.easeFactor ?? 2.5;
    final prevInterval = existing?.intervalDays ?? 0;
    final prevMastery = existing?.masteryLevel ?? 0;

    if (isCorrect) {
      final int nextInterval;
      if (prevReps == 0) {
        nextInterval = 1;
      } else if (prevReps == 1) {
        nextInterval = 3;
      } else if (prevReps == 2) {
        nextInterval = 7;
      } else {
        final base = prevInterval < 7 ? 7 : prevInterval;
        nextInterval = (base * prevEase).round().clamp(7, 180);
      }

      return QuestionProgress(
        questionId: question.questionId,
        tier: question.tier,
        conceptKey: primaryConcept,
        repetitions: prevReps + 1,
        lapses: prevLapses,
        easeFactor: (prevEase + 0.10).clamp(1.3, 2.8),
        intervalDays: nextInterval,
        masteryLevel: (prevMastery + 1).clamp(0, 5),
        dueAtUtc: nowUtc.add(Duration(days: nextInterval)),
        lastReviewedAtUtc: nowUtc,
        lastWasCorrect: true,
      );
    }

    return QuestionProgress(
      questionId: question.questionId,
      tier: question.tier,
      conceptKey: primaryConcept,
      repetitions: 0,
      lapses: prevLapses + 1,
      easeFactor: (prevEase - 0.25).clamp(1.3, 2.8),
      intervalDays: 1,
      masteryLevel: (prevMastery - 1).clamp(0, 5),
      dueAtUtc: nowUtc.add(missedCardRequeueDelay),
      lastReviewedAtUtc: nowUtc,
      lastWasCorrect: false,
    );
  }

  /// Updates recursive concept mastery state, triggering or clearing spiral remediation.
  ({ConceptMastery mastery, bool triggeredSpiralRemediation})
      updateConceptMastery(
    ConceptMastery? existing, {
    required LearningQuestion question,
    required bool isCorrect,
    required DateTime nowUtc,
  }) {
    final conceptKey = question.conceptKeys.isNotEmpty
        ? question.conceptKeys.first
        : question.themeCode;

    var tier1 = existing?.tier1Mastered ?? false;
    var tier2 = existing?.tier2Mastered ?? false;
    var tier3 = existing?.tier3Mastered ?? false;
    var needsRemediation = existing?.needsRemediation ?? false;
    var targetTier = existing?.remediationTargetTier;
    var triggeredSpiral = false;

    if (isCorrect) {
      switch (question.tier) {
        case QuestionTier.lexicalAnchor:
          tier1 = true;
          if (needsRemediation && targetTier == QuestionTier.lexicalAnchor) {
            if (!tier2) {
              targetTier = QuestionTier.themeContext;
            } else {
              needsRemediation = false;
              targetTier = null;
            }
          }
        case QuestionTier.themeContext:
          tier2 = true;
          if (needsRemediation &&
              (targetTier == QuestionTier.themeContext ||
                  targetTier == QuestionTier.lexicalAnchor)) {
            needsRemediation = false;
            targetTier = null;
          }
        case QuestionTier.deepComprehension:
          tier3 = true;
          needsRemediation = false;
          targetTier = null;
      }
    } else {
      switch (question.tier) {
        case QuestionTier.deepComprehension:
          tier3 = false;
          needsRemediation = true;
          targetTier = QuestionTier.lexicalAnchor;
          triggeredSpiral = true;
        case QuestionTier.themeContext:
          tier2 = false;
          needsRemediation = true;
          targetTier = QuestionTier.lexicalAnchor;
        case QuestionTier.lexicalAnchor:
          tier1 = false;
          needsRemediation = true;
          targetTier = QuestionTier.lexicalAnchor;
      }
    }

    return (
      mastery: ConceptMastery(
        conceptKey: conceptKey,
        themeCode: question.themeCode,
        tier1Mastered: tier1,
        tier2Mastered: tier2,
        tier3Mastered: tier3,
        needsRemediation: needsRemediation,
        remediationTargetTier: targetTier,
        updatedAtUtc: nowUtc,
      ),
      triggeredSpiralRemediation: triggeredSpiral,
    );
  }

  /// Selects a balanced, diverse session queue applying RLL priority rules:
  /// 1. Overdue/lapsed cards (excluding recently answered-correct cards).
  /// 2. Spiral remediation prerequisites (Tier 1 / Tier 2 for struggling Tier 3 concepts).
  /// 3. Unseen cards targeting balanced tier mix (at least 2 deep comprehension when available).
  List<SessionQueueItem> selectSessionQuestions({
    required List<LearningQuestion> pool,
    required Map<String, QuestionProgress> progressById,
    required Map<String, ConceptMastery> masteryByConcept,
    required LearningSessionMode mode,
    required DateTime nowUtc,
    int targetCount = 5,
    int seed = 0,
  }) {
    if (pool.isEmpty) return const <SessionQueueItem>[];

    final rng = Random(seed);
    final goal = targetCount.clamp(1, pool.length);

    bool isRecentlyCorrect(LearningQuestion q) {
      final p = progressById[q.questionId];
      if (p == null || !p.lastWasCorrect || p.lastReviewedAtUtc == null) {
        return false;
      }
      return nowUtc.difference(p.lastReviewedAtUtc!) < recentCorrectCooldown;
    }

    final remediationConcepts = <String>{
      for (final entry in masteryByConcept.entries)
        if (entry.value.needsRemediation) entry.key,
    };

    bool matchesRemediation(LearningQuestion q) {
      if (q.tier == QuestionTier.deepComprehension) return false;
      for (final key in q.conceptKeys) {
        if (remediationConcepts.contains(key)) return true;
      }
      return remediationConcepts.contains(q.themeCode);
    }

    if (mode == LearningSessionMode.reviewMistakes) {
      final ranked = pool.toList()
        ..sort((a, b) {
          final pa = progressById[a.questionId];
          final pb = progressById[b.questionId];
          final scoreA = (pa?.lapses ?? 0) * 10 - (pa?.masteryLevel ?? 0) * 2 +
              ((pa?.lastWasCorrect ?? true) ? 0 : 15);
          final scoreB = (pb?.lapses ?? 0) * 10 - (pb?.masteryLevel ?? 0) * 2 +
              ((pb?.lastWasCorrect ?? true) ? 0 : 15);
          return scoreB.compareTo(scoreA);
        });
      return _finalizeQueue(ranked.take(goal).toList(), seed: seed);
    }

    final eligible = pool.where((q) => !isRecentlyCorrect(q)).toList();
    final workingPool = eligible.length >= goal ? eligible : pool.toList();

    final overdueOrStruggling = <LearningQuestion>[];
    final spiralPrereqs = <LearningQuestion>[];
    final unseenTier3 = <LearningQuestion>[];
    final unseenTier2 = <LearningQuestion>[];
    final unseenTier1 = <LearningQuestion>[];
    final other = <LearningQuestion>[];

    for (final q in workingPool) {
      final p = progressById[q.questionId];
      if (p != null && (p.isDue(nowUtc) || p.isStruggling)) {
        overdueOrStruggling.add(q);
      } else if (matchesRemediation(q)) {
        spiralPrereqs.add(q);
      } else if (p == null) {
        switch (q.tier) {
          case QuestionTier.deepComprehension:
            unseenTier3.add(q);
          case QuestionTier.themeContext:
            unseenTier2.add(q);
          case QuestionTier.lexicalAnchor:
            unseenTier1.add(q);
        }
      } else {
        other.add(q);
      }
    }

    // Prioritize most lapsed and most overdue first.
    overdueOrStruggling.sort((a, b) {
      final pa = progressById[a.questionId]!;
      final pb = progressById[b.questionId]!;
      final struggleCmp =
          (pb.isStruggling ? 1 : 0).compareTo(pa.isStruggling ? 1 : 0);
      if (struggleCmp != 0) return struggleCmp;
      final dueCmp = pa.dueAtUtc.compareTo(pb.dueAtUtc);
      if (dueCmp != 0) return dueCmp;
      return pb.lapses.compareTo(pa.lapses);
    });

    // Prefer Tier 1 before Tier 2 inside spiral remediation.
    spiralPrereqs.sort((a, b) => a.tier.levelNumber.compareTo(b.tier.levelNumber));

    unseenTier3.shuffle(rng);
    unseenTier2.shuffle(rng);
    unseenTier1.shuffle(rng);
    other.sort((a, b) {
      final da = progressById[a.questionId]?.dueAtUtc ?? nowUtc;
      final db = progressById[b.questionId]?.dueAtUtc ?? nowUtc;
      return da.compareTo(db);
    });

    final selected = <LearningQuestion>[];
    final usedIds = <String>{};
    final usedPassages = <String>{};

    bool tryAdd(LearningQuestion q, {bool allowSamePassage = false}) {
      if (selected.length >= goal) return false;
      if (usedIds.contains(q.questionId)) return false;
      if (!allowSamePassage && usedPassages.contains(q.passage.id.value)) {
        return false;
      }
      selected.add(q);
      usedIds.add(q.questionId);
      usedPassages.add(q.passage.id.value);
      return true;
    }

    // 1. Reserve up to 2–3 slots for due / struggling cards (RLL retention).
    final maxDueSlots = mode == LearningSessionMode.dailyRll ? 3 : 2;
    for (final q in overdueOrStruggling) {
      if (selected.length >= maxDueSlots) break;
      tryAdd(q);
    }

    // 2. Surface spiral remediation prerequisites (Tier 1/2) right after due cards.
    final maxSpiralSlots = min(goal - selected.length, 2);
    var spiralAdded = 0;
    for (final q in spiralPrereqs) {
      if (spiralAdded >= maxSpiralSlots) break;
      if (tryAdd(q)) spiralAdded++;
    }

    // 3. Ensure at least 2 Tier 3 ("Burada ne anlatılmak istenmiş?") questions when available.
    int countTier3() =>
        selected.where((q) => q.tier == QuestionTier.deepComprehension).length;
    for (final q in unseenTier3) {
      if (countTier3() >= 2 || selected.length >= goal) break;
      tryAdd(q);
    }

    // 4. Fill remaining with balanced tier variety (Tier 1 -> Tier 2 -> Tier 3 -> others).
    final balancedSources = <List<LearningQuestion>>[
      unseenTier1,
      unseenTier2,
      unseenTier3,
      overdueOrStruggling,
      spiralPrereqs,
      other,
    ];
    for (final source in balancedSources) {
      for (final q in source) {
        if (selected.length >= goal) break;
        tryAdd(q);
      }
    }

    // 5. Fallback pass allowing duplicate passages only if pool has fewer distinct passages than goal.
    if (selected.length < goal) {
      for (final source in balancedSources) {
        for (final q in source) {
          if (selected.length >= goal) break;
          tryAdd(q, allowSamePassage: true);
        }
      }
    }

    return _finalizeQueue(selected, seed: seed);
  }

  /// Inserts a missed question 2–3 cards ahead inside the active session (max 2 retries).
  ({List<SessionQueueItem> queue, bool inserted}) insertIntraSessionRetry({
    required List<SessionQueueItem> currentQueue,
    required int currentIndex,
    required SessionQueueItem missedItem,
    int seed = 0,
  }) {
    if (missedItem.retryCount >= maxIntraSessionRetries) {
      return (queue: currentQueue, inserted: false);
    }

    final reshuffled = shuffleOptions(
      missedItem.question,
      seed: seed ^ (missedItem.retryCount + 1) * 7919,
    );
    final retryItem = SessionQueueItem(
      question: reshuffled,
      isRetry: true,
      retryCount: missedItem.retryCount + 1,
    );

    final updated = List<SessionQueueItem>.from(currentQueue);
    final insertAt = min(updated.length, currentIndex + 3);
    updated.insert(insertAt, retryItem);
    return (queue: updated, inserted: true);
  }

  /// Deterministically shuffles the 4 A/B/C/D options while preserving `correctOptionId`.
  LearningQuestion shuffleOptions(LearningQuestion question, {int seed = 0}) {
    final copy = List<QuestionOption>.from(question.options);
    copy.shuffle(Random(seed ^ question.questionId.hashCode));
    return question.copyWithOptions(copy);
  }

  List<SessionQueueItem> _finalizeQueue(
    List<LearningQuestion> selected, {
    required int seed,
  }) {
    return <SessionQueueItem>[
      for (var i = 0; i < selected.length; i++)
        SessionQueueItem(
          question: shuffleOptions(selected[i], seed: seed + i * 31),
          isRetry: false,
          retryCount: 0,
        ),
    ];
  }
}
