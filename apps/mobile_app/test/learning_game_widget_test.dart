import 'package:feature_learning/feature_learning.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';
import 'package:nurai_mobile/main.dart';

void main() {
  testWidgets(
    'Öğren tab opens daily RLL quiz, animates green/red feedback pages, opens Reader, and toggles notification sheet',
    (WidgetTester tester) async {
      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();

      // Scroll HomePage if needed to verify compact streak card exists
      final homeLearnBtn = find.byKey(const Key('home_open_learning_button'));
      await tester.scrollUntilVisible(
        homeLearnBtn,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(homeLearnBtn, findsOneWidget);

      // Navigate to 5th tab: Öğren
      await tester.tap(find.text('Öğren'));
      await tester.pumpAndSettle();

      expect(find.text('Külliyat Öğren'), findsOneWidget);
      expect(find.byKey(const Key('learning_streak_count_text')), findsOneWidget);
      expect(find.text('0 Günlük Seri'), findsOneWidget);

      // Open Notification Settings bottom sheet and toggle master switch
      await tester.tap(find.byKey(const Key('learning_notification_button')));
      await tester.pumpAndSettle();
      expect(find.text('Günlük Hatırlatma Bildirimleri'), findsOneWidget);
      await tester.tap(find.byKey(const Key('notif_master_switch')));
      await tester.pumpAndSettle();
      final tamamBtn = find.text('Tamam');
      await tester.ensureVisible(tamamBtn);
      await tester.pumpAndSettle();
      await tester.tap(tamamBtn);
      await tester.pumpAndSettle();

      // Start daily 5-question RLL lesson
      final startBtn = find.byKey(const Key('learning_start_daily_button'));
      await tester.ensureVisible(startBtn);
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pumpAndSettle();

      final opt0 = find.byKey(const Key('quiz_option_0'));
      await tester.ensureVisible(opt0);
      await tester.pumpAndSettle();
      expect(opt0, findsOneWidget);
      expect(find.byKey(const Key('quiz_option_1')), findsOneWidget);
      expect(find.byKey(const Key('quiz_option_2')), findsOneWidget);
      expect(find.byKey(const Key('quiz_option_3')), findsOneWidget);

      // Tap first option and wait past 550ms feedback animation
      await tester.tap(opt0);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      final isCorrect =
          find.byKey(const Key('correct_page_next_button')).evaluate().isNotEmpty;
      final isWrong =
          find.byKey(const Key('wrong_page_next_button')).evaluate().isNotEmpty;
      expect(isCorrect || isWrong, isTrue);

      if (isCorrect) {
        expect(find.text('Doğru Bildin!'), findsOneWidget);
        expect(find.byKey(const Key('correct_page_read_button')), findsOneWidget);
      } else {
        expect(find.text('Doğrusunu İnceleyelim'), findsOneWidget);
        expect(find.text('RLL Tekrar Planı'), findsOneWidget);
      }

      // Verify "Külliyatta Oku" opens ReaderPage cleanly
      final readBtn = find.byKey(
        isCorrect
            ? const Key('correct_page_read_button')
            : const Key('wrong_page_read_button'),
      );
      await tester.ensureVisible(readBtn);
      await tester.pumpAndSettle();
      await tester.tap(readBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader_toc_button')), findsOneWidget);

      Navigator.of(tester.element(find.byKey(const Key('reader_toc_button'))))
          .pop();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Completing daily 5-question session updates streak to 1 day on both Öğren tab and Home card without overflow at 320x568',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final locator = MobileBootstrap.createLocator();
      await tester.pumpWidget(RisaleNurAiApp(locator: locator));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Home overflow at 320x568');

      // Open Öğren tab at 320x568
      await tester.tap(find.text('Öğren'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Öğren overflow at 320x568');

      // Start daily 5-question lesson
      final startBtn = find.byKey(const Key('learning_start_daily_button'));
      await tester.scrollUntilVisible(
        startBtn,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(startBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Quiz overflow at 320x568');

      // Answer every question correctly through the real UI & feedback pages
      for (var step = 0; step < 5; step++) {
        final scaffoldFinder = find.byType(Scaffold).last;
        final ctx = tester.element(scaffoldFinder);
        final activeSession = ctx.read<LearningBloc>().state.activeSession;
        expect(
          activeSession,
          isNotNull,
          reason: 'Active session missing at step $step',
        );
        final item = activeSession!.currentItem!;
        final correctIdx = item.question.options
            .indexWhere((o) => o.id == item.question.correctOptionId);
        expect(correctIdx, inInclusiveRange(0, 3));

        final optFinder = find.byKey(Key('quiz_option_$correctIdx'));
        await tester.ensureVisible(optFinder);
        await tester.pumpAndSettle();
        await tester.tap(optFinder);
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pumpAndSettle();

        expect(find.text('Doğru Bildin!'), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Correct page overflow at 320x568',
        );

        final nextBtn = find.byKey(const Key('correct_page_next_button'));
        await tester.ensureVisible(nextBtn);
        await tester.pumpAndSettle();
        await tester.tap(nextBtn);
        await tester.pumpAndSettle();
      }

      // Should land on SessionSummaryPage with 1 Günlük Seri
      expect(find.text('1 Günlük Seri'), findsOneWidget);
      expect(find.byKey(const Key('summary_done_button')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Summary overflow at 320x568');

      await tester.tap(find.byKey(const Key('summary_done_button')));
      await tester.pumpAndSettle();

      // Verify streak = 1 on Öğren tab (scroll back up to hero card after tapping start button earlier)
      final hubScrollable = find.byType(Scrollable).first;
      await tester.drag(hubScrollable, const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('1 Günlük Seri'), findsOneWidget);

      // Verify streak = 1 synced onto HomeStreakCard
      await tester.tap(find.text('Ana Sayfa'));
      await tester.pumpAndSettle();
      final homeStreakText = find.text('1 Günlük Seri');
      await tester.scrollUntilVisible(
        homeStreakText,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(homeStreakText, findsOneWidget);
      expect(find.text('Bugünkü 5 soru tamamlandı ✓'), findsOneWidget);
    },
  );
}
