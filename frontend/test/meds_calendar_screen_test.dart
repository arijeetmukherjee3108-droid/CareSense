import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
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
      UserStorage.key('saved_medications'): jsonEncode([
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
    final fixedNow = DateTime(2026, 12, 28, 12, 0);
    final yesterday = fixedNow.subtract(const Duration(days: 1));
    final yIso =
        '${yesterday.year}-${yesterday.month.toString().padLeft(2, '0')}-${yesterday.day.toString().padLeft(2, '0')}';

    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-missed',
          'name': 'Amoxyclav',
          'dosage': '625 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': yIso,
        },
      ]),
    });

    await tester.pumpWidget(buildSubject(nowOverride: fixedNow));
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
      UserStorage.key('saved_medications'): jsonEncode([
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
    expect(prefs.getString(UserStorage.key('dose_logs')), isNull);
  });

  testWidgets('Delete medication shows confirmation dialog and removes med + logs only on confirm', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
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
    expect(jsonDecode(prefs.getString(UserStorage.key('saved_medications')) ?? '[]'), isEmpty);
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
      UserStorage.key('saved_medications'): jsonEncode([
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
      UserStorage.key('saved_medications'): jsonEncode([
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
      UserStorage.key('dose_logs'): jsonEncode([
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
      UserStorage.key('saved_medications'): jsonEncode([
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
    expect((clearedContainer.decoration as BoxDecoration).color, const Color(0xFFFFFFFF));
  });

  testWidgets('Neutral Obsidian dark mode & live Light/Dark switch render cleanly at 360px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime(2027, 1, 1, 19, 45);
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-taken',
          'name': 'Thyronorm',
          'dosage': '50 mcg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'start_date': '2027-01-01',
        },
        {
          'id': 'med-active',
          'name': 'Dolo 650',
          'dosage': '650 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'slot_times': {'night': '20:00'},
          'start_date': '2027-01-01',
        },
      ]),
      UserStorage.key('dose_logs'): jsonEncode([
        {
          'id': 'log-1',
          'medication_id': 'med-taken',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2027-01-01T08:00:00+05:30',
          'taken_at': '2027-01-01T08:05:00+05:30',
        },
      ]),
    });

    final modeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
    addTearDown(modeNotifier.dispose);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: modeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: MedsCalendarScreen(nowOverride: now),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Dark Mode canvas is #121215
    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, const Color(0xFF121215));
    expect(find.text('Medications'), findsOneWidget);
    expect(find.text('January 2027'), findsOneWidget);

    // Dark Mode medicine cards use standalone #1E2029 surface & #303342 border
    final takenCard = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Thyronorm'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    final takenDeco = takenCard.decoration as BoxDecoration;
    expect(takenDeco.color, const Color(0xFF1E2029));
    expect((takenDeco.border as Border).top.color, const Color(0xFF303342));
    expect(takenDeco.borderRadius, BorderRadius.circular(16));

    // Active Take button uses forest emerald #1E844E (no white slab)
    final takeMaterial = tester.widget<Material>(
      find.ancestor(of: find.text('Take'), matching: find.byType(Material)).first,
    );
    expect(takeMaterial.color, const Color(0xFF1E844E));

    // Active Skip button uses recessed #1F212A (no white slab)
    final skipMaterial = tester.widget<Material>(
      find.ancestor(of: find.text('Skip'), matching: find.byType(Material)).first,
    );
    expect(skipMaterial.color, const Color(0xFF1F212A));
    expect(tester.takeException(), isNull);

    // Live switch to Light Mode updates immediately
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();

    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(lightScaffold.backgroundColor, const Color(0xFFE5E8CE));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dark Mode separates cards in same slot with status rails and inline lock icon', (
    tester,
  ) async {
    final now = DateTime(2027, 1, 1, 19, 45);
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-morn-1',
          'name': 'AlphaTab',
          'dosage': '50 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'start_date': '2026-12-20',
        },
        {
          'id': 'med-morn-2',
          'name': 'BetaTab',
          'dosage': '100 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:30'},
          'start_date': '2026-12-20',
        },
        {
          'id': 'med-morn-3',
          'name': 'GammaTab',
          'dosage': '25 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '09:00'},
          'start_date': '2026-12-20',
        },
      ]),
      UserStorage.key('dose_logs'): jsonEncode([
        {
          'id': 'log-taken-old',
          'medication_id': 'med-morn-1',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2026-12-22T08:00:00+05:30',
          'taken_at': '2026-12-22T08:05:00+05:30',
        },
        {
          'id': 'log-skipped-old',
          'medication_id': 'med-morn-2',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'skipped',
          'scheduled_for': '2026-12-22T08:30:00+05:30',
          'logged_at': '2026-12-22T08:35:00+05:30',
        },
      ]),
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)),
          child: MedsCalendarScreen(nowOverride: now),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Move to previous week and select locked date Dec 22
    await tester.fling(find.text('Fri'), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('22'));
    await tester.pumpAndSettle();

    // All three locked doses (Taken, Skipped, Missed) use inline 12px lock icons only
    final lockIcons = tester.widgetList<Icon>(find.byIcon(Icons.lock_outline_rounded)).toList();
    expect(lockIcons.length, 3);
    for (final icon in lockIcons) {
      expect(icon.size, 12);
    }

    // Standalone dark cards are separated vertically by 10px
    final alphaRect = tester.getRect(
      find.ancestor(of: find.text('AlphaTab'), matching: find.byType(AnimatedContainer)).first,
    );
    final betaRect = tester.getRect(
      find.ancestor(of: find.text('BetaTab'), matching: find.byType(AnimatedContainer)).first,
    );
    expect(betaRect.top - alphaRect.bottom, closeTo(10.0, 0.5));

    // Delete icon uses subtle #7E8190 in Dark Mode
    final deleteIcon = tester.widget<Icon>(find.byIcon(Icons.delete_outline_rounded).first);
    expect(deleteIcon.color, const Color(0xFF7E8190));

    // Status rail colors: Taken #2EB872, Skipped #5A5E70, Missed #E0525E
    final railColors = tester
        .widgetList<Container>(find.byType(Container))
        .where((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).borderRadius == BorderRadius.circular(99) && c.constraints?.maxWidth == 3)
        .map((c) => (c.decoration as BoxDecoration).color)
        .toList();
    expect(railColors, containsAll([
      const Color(0xFF2EB872),
      const Color(0xFF5A5E70),
      const Color(0xFFE0525E),
    ]));

    // Time group counter aligns flush with the right edge of the cards
    final counterRect = tester.getRect(find.byKey(const ValueKey('slot-prog-morning-1 / 3 taken')));
    expect(counterRect.right, closeTo(alphaRect.right, 1.0));
  });

  testWidgets('Light Mode uses standalone #FFFFFF cards with 10px gap, border, shadow, and status rails', (
    tester,
  ) async {
    final now = DateTime(2027, 1, 1, 19, 45);
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-morn-1',
          'name': 'AlphaLight',
          'dosage': '50 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:00'},
          'start_date': '2026-12-20',
        },
        {
          'id': 'med-morn-2',
          'name': 'BetaLight',
          'dosage': '100 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '08:30'},
          'start_date': '2026-12-20',
        },
        {
          'id': 'med-morn-3',
          'name': 'GammaLight',
          'dosage': '25 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'slot_times': {'morning': '09:00'},
          'start_date': '2026-12-20',
        },
      ]),
      UserStorage.key('dose_logs'): jsonEncode([
        {
          'id': 'log-taken-light',
          'medication_id': 'med-morn-1',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'taken',
          'scheduled_for': '2026-12-22T08:00:00+05:30',
          'taken_at': '2026-12-22T08:05:00+05:30',
        },
        {
          'id': 'log-skipped-light',
          'medication_id': 'med-morn-2',
          'slot': 'morning',
          'dose_amount': '1',
          'status': 'skipped',
          'scheduled_for': '2026-12-22T08:30:00+05:30',
          'logged_at': '2026-12-22T08:35:00+05:30',
        },
      ]),
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)),
          child: MedsCalendarScreen(nowOverride: now),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Check Pending/Upcoming rail color (#D4D2C7) and card chrome on today
    final todayCard = tester.widget<AnimatedContainer>(
      find.ancestor(of: find.text('AlphaLight'), matching: find.byType(AnimatedContainer)).first,
    );
    final todayDeco = todayCard.decoration as BoxDecoration;
    expect(todayDeco.color, const Color(0xFFFFFFFF));
    expect((todayDeco.border as Border).top.color, const Color(0xFFE4E2D8));
    expect(todayDeco.borderRadius, BorderRadius.circular(16));
    expect(todayDeco.boxShadow, const [
      BoxShadow(
        color: Color(0x0D18241D),
        blurRadius: 10,
        spreadRadius: 0,
        offset: Offset(0, 3),
      ),
    ]);

    // 10px gap between standalone cards in the same slot
    final alphaRect = tester.getRect(
      find.ancestor(of: find.text('AlphaLight'), matching: find.byType(AnimatedContainer)).first,
    );
    final betaRect = tester.getRect(
      find.ancestor(of: find.text('BetaLight'), matching: find.byType(AnimatedContainer)).first,
    );
    expect(betaRect.top - alphaRect.bottom, closeTo(10.0, 0.5));

    // Switch to Dec 22 to verify Taken (#2D8A56), Skipped (#A8A69C), Missed (#D1434B) rails
    await tester.fling(find.text('Fri'), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('22'));
    await tester.pumpAndSettle();

    final railColors = tester
        .widgetList<Container>(find.byType(Container))
        .where((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).borderRadius == BorderRadius.circular(99) && c.constraints?.maxWidth == 3)
        .map((c) => (c.decoration as BoxDecoration).color)
        .toList();
    expect(railColors, containsAll([
      const Color(0xFF2D8A56),
      const Color(0xFFA8A69C),
      const Color(0xFFD1434B),
    ]));

    // Verify inset rail position (7px from card inner left edge)
    final alphaCardRect = tester.getRect(
      find.ancestor(of: find.text('AlphaLight'), matching: find.byType(AnimatedContainer)).first,
    );
    final firstRailRect = tester.getRect(
      find.descendant(
        of: find.ancestor(of: find.text('AlphaLight'), matching: find.byType(AnimatedContainer)).first,
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).borderRadius == BorderRadius.circular(99) && w.constraints?.maxWidth == 3,
        ),
      ),
    );
    expect(firstRailRect.left - alphaCardRect.left, closeTo(8.0, 0.5)); // 1px border + 7px inset
  });
}
