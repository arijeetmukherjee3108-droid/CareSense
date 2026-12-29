import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget buildSubject({
    void Function({String? prompt, String? category, bool attachMeds})? onAskAI,
    DateTime? nowOverride,
  }) {
    return MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(360, 800)),
        child: MedsCalendarScreen(
          onAskAI: onAskAI,
          nowOverride: nowOverride,
        ),
      ),
    );
  }

  testWidgets('Empty state renders Sage Wellness header, adherence card & no duplicate FAB on 360px width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool askAiCalled = false;
    await tester.pumpWidget(
      buildSubject(onAskAI: ({prompt, category, attachMeds = false}) {
        askAiCalled = true;
      }),
    );
    await tester.pumpAndSettle();

    expect(find.text('Medications'), findsOneWidget);
    expect(find.text('Ask AI'), findsOneWidget);
    expect(find.byTooltip('Dose timings'), findsOneWidget);
    expect(find.byIcon(Icons.smart_toy_rounded), findsNothing);

    expect(find.text('Adherence'), findsOneWidget);
    expect(find.text('Get Report'), findsOneWidget);
    expect(find.text('7-day rate'), findsOneWidget);
    expect(find.text('30-day rate'), findsOneWidget);

    expect(find.text("Today's schedule"), findsOneWidget);
    expect(find.text('No doses for this day'), findsOneWidget);
    expect(find.text('Add Prescription'), findsOneWidget); // Only empty-state CTA, no duplicate FAB
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Ask AI'));
    await tester.pump();
    expect(askAiCalled, isTrue);

    // Dose timings sheet opens cleanly
    await tester.tap(find.byTooltip('Dose timings'));
    await tester.pumpAndSettle();
    expect(find.text('Default dose timings'), findsOneWidget);
    expect(find.text('Save timings'), findsOneWidget);
  });

  testWidgets('Scheduled daily med renders Take/Skip and logs Taken cleanly', (
    tester,
  ) async {
    final activeNow = DateTime(2026, 12, 28, 20, 45);
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'slot_times': {'night': '21:00'},
          'meal_timing': 'after_food',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
      ]),
    });

    await tester.pumpWidget(buildSubject(nowOverride: activeNow));
    await tester.pumpAndSettle();

    expect(find.text('Paracetamol'), findsOneWidget);
    expect(find.text('09:00 PM'), findsOneWidget);
    expect(find.text('Take'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    // FAB is shown when medications exist
    expect(find.byType(FloatingActionButton), findsOneWidget);

    await tester.ensureVisible(find.text('Take'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take'));
    await tester.pumpAndSettle();

    expect(find.text('Change'), findsOneWidget);
    expect(
      find.textContaining(RegExp(r'^Taken at \d{2}:\d{2} (AM|PM)$')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Missed dose Take/Skip require confirmation dialog before updating', (
    tester,
  ) async {
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final yIso =
        '${yesterday.year}-${yesterday.month.toString().padLeft(2, '0')}-${yesterday.day.toString().padLeft(2, '0')}';

    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-missed',
          'name': 'Amoxyclav',
          'dosage': '625 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '00:01'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': yIso,
        },
      ]),
    });

    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    expect(find.text('Missed'), findsOneWidget);
    await tester.ensureVisible(find.text('Take'));
    await tester.pumpAndSettle();

    // Tapping Take opens confirmation dialog and Cancel keeps it Missed
    await tester.tap(find.text('Take'));
    await tester.pumpAndSettle();
    expect(find.text('Mark missed dose as taken?'), findsOneWidget);
    expect(find.text('Yes, mark taken'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Missed'), findsOneWidget);

    // Tapping Skip opens confirmation dialog and confirming updates to Skipped
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.text('Mark missed dose as skipped?'), findsOneWidget);
    await tester.tap(find.text('Yes, mark skipped'));
    await tester.pumpAndSettle();
    expect(find.text('Skipped'), findsAtLeastNWidgets(1));
    expect(find.text('Change'), findsOneWidget);
  });

  testWidgets('Upcoming 09:00 PM dose at 10:30 AM disables Take/Skip and cannot log', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-night',
          'name': 'Montelukast',
          'dosage': '10 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'slot_times': {'night': '21:00'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
      ]),
    });

    await tester.pumpWidget(
      buildSubject(nowOverride: DateTime(2026, 12, 28, 10, 30)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Available at 08:30 PM'), findsOneWidget);
    await tester.ensureVisible(find.text('Take'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Take'));
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    // Still locked — not logged as Taken or Skipped
    expect(find.text('Change'), findsNothing);
    expect(find.textContaining('Taken at'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('dose_logs'), isNull);
  });

  testWidgets('Delete medication shows confirmation dialog and removes med + logs only on confirm', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-del',
          'name': 'Azithromycin',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'meal_timing': 'after_meal',
          'duration_days': 3,
          'start_date': '2026-12-28',
        },
      ]),
    });

    await tester.pumpWidget(
      buildSubject(nowOverride: DateTime(2026, 12, 28, 10, 30)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Azithromycin'), findsOneWidget);

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -180));
    await tester.pumpAndSettle();

    // Tapping delete opens confirmation dialog; Cancel preserves medication
    await tester.tap(find.byTooltip('Delete medication'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Azithromycin?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Azithromycin'), findsOneWidget);

    // Confirming Delete removes medication and shows empty state
    await tester.tap(find.byTooltip('Delete medication'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Azithromycin'), findsNothing);
    expect(find.text('No doses for this day'), findsOneWidget);
    expect(find.text('Azithromycin deleted'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('saved_medications') ?? '[]'), isEmpty);
  });

  testWidgets('Dose Timings native clock dial rejects out-of-range PM time for Morning', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Dose timings'));
    await tester.pumpAndSettle();

    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('5:00 AM – 11:59 AM'), findsOneWidget);
    expect(find.text('08:00 AM'), findsOneWidget);

    // Open native circular clock dial for Morning
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();

    expect(find.text('Morning · 5:00 AM – 11:59 AM'), findsOneWidget);

    // Switch AM -> PM (making 08:00 PM, invalid for Morning) and confirm OK
    await tester.tap(find.text('PM'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    // Error banner shown and Morning time remains unchanged at 08:00 AM
    expect(
      find.text('Morning must be between 5:00 AM and 11:59 AM'),
      findsOneWidget,
    );
    expect(find.text('08:00 AM'), findsOneWidget);
  });

  testWidgets('Retroactively marking a missed dose as taken shows plain Taken without timestamp', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 28, 12, 25);
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-late',
          'name': 'Dolo 650',
          'dosage': '650 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:20'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
      ]),
    });

    await tester.pumpWidget(buildSubject(nowOverride: now));
    await tester.pumpAndSettle();

    expect(find.text('Missed'), findsOneWidget);
    await tester.ensureVisible(find.text('Take'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes, mark taken'));
    await tester.pumpAndSettle();

    expect(find.text('Taken'), findsAtLeastNWidgets(1));
    expect(find.textContaining('Taken at'), findsNothing);
    expect(find.text('Change'), findsOneWidget);
  });

  testWidgets('Locked 4-day-old dose shows lock icon and opens Dose locked popup on tap', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 28, 12, 0); // Sunday of week starting Dec 27
    // Pick Dec 23 (5 days ago) in the previous week via swipe
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-old',
          'name': 'Pantoprazole',
          'dosage': '40 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'meal_timing': 'before_meal',
          'duration_days': 10,
          'start_date': '2026-12-20',
        },
      ]),
      'dose_logs': jsonEncode([
        {
          'id': 'log-old-taken',
          'medication_id': 'med-old',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2026-12-22T08:00:00+05:30',
          'logged_at': '2026-12-22T08:05:00+05:30',
          'taken_at': '2026-12-22T08:05:00+05:30',
        },
      ]),
    });

    await tester.pumpWidget(buildSubject(nowOverride: now));
    await tester.pumpAndSettle();

    // Fling right on the week strip to move to the previous week (Dec 20 - Dec 26)
    await tester.fling(find.text('Wed'), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();

    // Select Dec 23 (5 days ago, untouched -> locked Missed)
    await tester.tap(find.text('23'));
    await tester.pumpAndSettle();

    expect(find.text('Missed'), findsAtLeastNWidgets(1));
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);

    await tester.ensureVisible(find.text('Take'));
    await tester.pumpAndSettle();

    // Tapping disabled Take pill opens the Dose locked dialog
    await tester.tap(find.text('Take'));
    await tester.pumpAndSettle();
    expect(find.text('Dose locked'), findsOneWidget);
    expect(
      find.text("It's been more than 3 days, so this dose can't be changed."),
      findsOneWidget,
    );
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(find.text('Dose locked'), findsNothing);

    // Tapping disabled Skip pill also opens Dose locked dialog
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.text('Dose locked'), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();

    // Switch to Dec 22 (already logged Taken, 6 days ago -> lock icon replaces Change)
    await tester.tap(find.text('22'));
    await tester.pumpAndSettle();
    expect(find.text('Change'), findsNothing);
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.lock_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Dose locked'), findsOneWidget);
  });

  testWidgets('MedFocusTarget switches to target date, scrolls Night medicine into view, and clears highlight', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 28, 12, 0);
    SharedPreferences.setMockInitialValues({
      'saved_medications': jsonEncode([
        {
          'id': 'med-morn',
          'name': 'MorningMed',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
        {
          'id': 'med-aft',
          'name': 'AfternoonMed',
          'dosage': '250 mg',
          'schedule_type': 'daily',
          'slot_doses': {'afternoon': '1'},
          'slot_times': {'afternoon': '13:30'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
        {
          'id': 'med-eve',
          'name': 'EveningMed',
          'dosage': '100 mg',
          'schedule_type': 'daily',
          'slot_doses': {'evening': '1'},
          'slot_times': {'evening': '18:00'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
        {
          'id': 'med-night',
          'name': 'NightFocusMed',
          'dosage': '10 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'slot_times': {'night': '21:00'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
      ]),
    });

    await tester.pumpWidget(buildSubject(nowOverride: now));
    await tester.pumpAndSettle();

    // Switch calendar away from today (select Dec 29)
    await tester.tap(find.text('29'));
    await tester.pumpAndSettle();
    expect(find.text("Today's schedule"), findsNothing);

    // Send a MedFocusTarget pointing to NightFocusMed on today (Dec 28)
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)),
          child: MedsCalendarScreen(
            nowOverride: now,
            focusTarget: MedFocusTarget(
              medicationId: 'med-night',
              slotKey: 'night',
              date: now,
              requestId: 1,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // Switched back to Today and NightFocusMed row is highlighted
    expect(find.text("Today's schedule"), findsOneWidget);
    final highlightedContainer = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('NightFocusMed'),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    final boxDeco = highlightedContainer.decoration as BoxDecoration;
    expect(boxDeco.color, const Color(0xFFECEFD9));
    expect((boxDeco.border as Border).top.color, const Color(0xFF4D6B4B));

    // Wait past the 1400ms timer so highlight clears cleanly with no pending timers
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pumpAndSettle();
    final clearedContainer = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('NightFocusMed'),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    expect((clearedContainer.decoration as BoxDecoration).color, const Color(0xFFFAFBF7));
  });
}
