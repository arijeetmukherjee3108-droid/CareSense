import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/home_screen.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Empty state renders clean 4-block Home screen with illustrations & chips', (tester) async {
    bool openedMeds = false;
    bool openedProfile = false;
    String? chatPrompt;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet Mukherjee',
            nowOverride: DateTime(2026, 12, 27, 15, 30),
            doseItemsOverride: const [],
            profileOverride: const {
              'blood_group': 'A+',
              'drug_allergies': ['Penicillin'],
            },
            onProfileTap: () => openedProfile = true,
            onOpenMeds: () => openedMeds = true,
            onOpenChat: ({prompt, attachMeds = false}) => chatPrompt = prompt ?? 'open',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Clean single-row Header (no micro-row wordmark or date pill)
    expect(find.text('CareSense'), findsNothing);
    expect(find.text('Sun, 27 Dec'), findsNothing);
    expect(find.text('Good afternoon,'), findsOneWidget);
    expect(find.text('Arijeet'), findsOneWidget);
    expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);

    // Block 1: Empty Meds Status Card
    expect(find.text('No medicines scheduled'), findsOneWidget);
    expect(find.text('Open Meds →'), findsOneWidget);

    // Block 2: Two Core Tool Cards
    expect(find.text('Scan Prescription'), findsOneWidget);
    expect(find.text('Skin Spot Check'), findsOneWidget);
    expect(find.text('Scan →'), findsOneWidget);
    expect(find.text('Check →'), findsOneWidget);

    // Block 3: Health Question Card + Topic Chips
    expect(find.text('Have a health question?'), findsOneWidget);
    expect(find.text('Ask CareSense anything...'), findsOneWidget);
    expect(find.text('Drug interactions'), findsOneWidget);
    expect(find.text('Side effects'), findsOneWidget);
    expect(find.text('Explain a report'), findsOneWidget);

    // Block 4: Compact Health Profile Strip (scroll down inside ListView)
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Health Profile'), findsOneWidget);
    expect(find.text('Blood group A+ · 1 allergy saved'), findsOneWidget);

    // Scroll back up to top for header/card tap checks
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();

    // Removed AI clichés must not exist
    expect(find.text('CARESENSE AI · OCR + GEMINI'), findsNothing);
    expect(find.text('Grad-CAM · Instant'), findsNothing);

    await tester.tap(find.text('Open Meds →'));
    expect(openedMeds, isTrue);

    await tester.ensureVisible(find.text('Drug interactions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Drug interactions'));
    expect(chatPrompt, isNotNull);

    await tester.ensureVisible(find.text('AM').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('AM').first);
    expect(openedProfile, isTrue);

    // Scroll back up to top (header is always anchored!)
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();

    // Reminders bell opens caught-up modal bottom sheet
    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();
    expect(
      find.text("You're all caught up — no pending reminders"),
      findsOneWidget,
    );
  });

  testWidgets('Up Next card marks due dose taken and transitions to All caught up for today', (tester) async {
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Dolo 650',
        dosage: '650 mg',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        status: 'pending',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Ananya',
            nowOverride: DateTime(2026, 12, 27, 9, 51),
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('DUE NOW'), findsOneWidget);
    expect(find.text('Dolo 650'), findsOneWidget);
    expect(find.text('Mark taken'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Add blood group & allergies'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mark taken'));
    await tester.pump();

    expect(find.text("TODAY'S MEDS"), findsOneWidget);
    expect(find.text('All caught up for today'), findsOneWidget);
    expect(find.text('1 of 1 doses taken'), findsOneWidget);
  });

  testWidgets('At 9:51 AM, snoozed 8:00 AM dose takes priority over 9:00 PM dose and stays in dock badge', (tester) async {
    int? lastBadgeCount;
    final items = [
      ScheduledDoseItem(
        medicationId: 'm-morning',
        name: 'Amoxyclav',
        dosage: '625 mg',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        status: 'snoozed',
        snoozedUntil: DateTime(2026, 12, 27, 10, 6),
      ),
      ScheduledDoseItem(
        medicationId: 'm-night',
        name: 'Montelukast',
        dosage: '10 mg',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 21, 0),
        status: 'pending',
      ),
    ];

    final now = DateTime(2026, 12, 27, 9, 51);
    expect(countActionableDoses(items, now: now), 2);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: now,
            doseItemsOverride: items,
            profileOverride: const {},
            onPendingCountChanged: (c) => lastBadgeCount = c,
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('SNOOZED · 10:06 AM'), findsOneWidget);
    expect(find.text('Amoxyclav'), findsOneWidget);
    expect(find.text('Mark taken'), findsOneWidget);
    expect(lastBadgeCount, 2);

    // High-contrast #1F2B21 button fill
    final btn = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
    expect(
      btn.style?.backgroundColor?.resolve({}),
      const Color(0xFF1F2B21),
    );
  });

  testWidgets('When next dose is >30m away, Mark taken is hidden and missed earlier chip shows', (tester) async {
    final items = [
      ScheduledDoseItem(
        medicationId: 'm-morning',
        name: 'Amoxyclav',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 27, 8, 0),
        status: 'pending', // >2h overdue at 10:30 AM -> missed
      ),
      ScheduledDoseItem(
        medicationId: 'm-night',
        name: 'Montelukast',
        dosage: '10 mg',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 21, 0),
        status: 'pending',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: DateTime(2026, 12, 27, 10, 30),
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('UP NEXT'), findsOneWidget);
    expect(find.text('1 missed earlier'), findsOneWidget);
    expect(find.text('Montelukast'), findsOneWidget);
    expect(find.text('Mark taken'), findsNothing);
    expect(find.text('View schedule →'), findsOneWidget);
  });

  testWidgets('Two medicines at same slot render grouped title and Log doses CTA when due', (tester) async {
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'dgec',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 21, 0),
        status: 'pending',
      ),
      ScheduledDoseItem(
        medicationId: 'm2',
        name: 'jssoaj',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 21, 0),
        status: 'pending',
      ),
    ];

    // Upcoming (>30m away): grouped preview with View schedule →
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: DateTime(2026, 12, 27, 15, 0),
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('dgec + 1 more'), findsOneWidget);
    expect(find.text('09:00 PM · Night'), findsOneWidget);
    expect(find.text('dgec, jssoaj'), findsOneWidget);
    expect(find.text('View schedule →'), findsOneWidget);
    expect(find.text('Mark taken'), findsNothing);

    // Within 30m of slot: shows Log doses → instead of Mark taken
    bool openedMeds = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: DateTime(2026, 12, 27, 20, 45),
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () => openedMeds = true,
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('dgec + 1 more'), findsOneWidget);
    expect(find.text('Log doses →'), findsOneWidget);
    expect(find.text('Mark taken'), findsNothing);

    // Tapping Log doses → opens Quick-Log bottom sheet (does NOT leave Home)
    await tester.tap(find.text('Log doses →'));
    await tester.pumpAndSettle();
    expect(openedMeds, isFalse);
    expect(find.text('09:00 PM · Night'), findsWidgets);
    expect(find.text('0 of 2 logged'), findsOneWidget);
    expect(find.text('Take'), findsNWidgets(2));
    expect(find.text('Skip'), findsNWidgets(2));
    expect(find.text('Mark all taken'), findsOneWidget);

    // Log the first dose right inside the sheet -> moves into LOGGED · 1 section
    await tester.tap(find.text('Take').first);
    await tester.pumpAndSettle();
    expect(find.text('LOGGED · 1'), findsOneWidget);
    expect(find.text('Taken'), findsOneWidget);
    expect(find.text('1 of 2 logged'), findsOneWidget);
    expect(find.text('Mark all taken'), findsNothing);

    // Close sheet and tap Schedule → to navigate to Meds tab
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Schedule →'));
    expect(openedMeds, isTrue);
  });

  testWidgets('Quick-Log sheet Mark all taken logs remaining slot doses and updates Home', (tester) async {
    int? lastBadgeCount;
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Dolo 650',
        dosage: '650 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'pending',
      ),
      ScheduledDoseItem(
        medicationId: 'm2',
        name: 'Pantocid',
        dosage: '40 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'pending',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: DateTime(2026, 12, 27, 13, 5),
            doseItemsOverride: items,
            profileOverride: const {},
            onPendingCountChanged: (c) => lastBadgeCount = c,
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(lastBadgeCount, 2);
    await tester.tap(find.text('Log doses →'));
    await tester.pumpAndSettle();

    expect(find.text('Mark all taken'), findsOneWidget);
    await tester.tap(find.text('Mark all taken'));
    await tester.pumpAndSettle();

    expect(find.text('All caught up for today'), findsOneWidget);
    expect(find.text('2 of 2 doses taken'), findsOneWidget);
    expect(lastBadgeCount, 0);
  });

  testWidgets('Quick-Log sheet sorts pending first, groups LOGGED doses, and has zero overflow at 360px dark mode', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Already Taken 1',
        dosage: '500 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'taken',
      ),
      ScheduledDoseItem(
        medicationId: 'm2',
        name: 'Already Skipped',
        dosage: '10 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'skipped',
      ),
      ScheduledDoseItem(
        medicationId: 'm3',
        name: 'Pending Alpha',
        dosage: '650 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'pending',
      ),
      ScheduledDoseItem(
        medicationId: 'm4',
        name: 'Pending Beta Syrup',
        dosage: '5 ml',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:00',
        time12: '01:00 PM',
        scheduledFor: DateTime(2026, 12, 27, 13, 0),
        status: 'pending',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: DateTime(2026, 12, 27, 13, 5),
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Log doses →'));
    await tester.pumpAndSettle();

    expect(find.text('01:00 PM · Afternoon'), findsWidgets);
    expect(find.text('2 of 4 logged'), findsOneWidget);
    expect(find.text('LOGGED · 2'), findsOneWidget);
    expect(find.text('Mark all taken'), findsOneWidget);

    // Pending dose renders above logged dose
    final pendingDy = tester.getTopLeft(find.text('Pending Alpha')).dy;
    final loggedDy = tester.getTopLeft(find.text('Already Taken 1')).dy;
    expect(pendingDy, lessThan(loggedDy));
    expect(tester.takeException(), isNull);

    // Logging both pending doses shows the All done inline state
    await tester.tap(find.text('Take').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take').first);
    await tester.pumpAndSettle();
    expect(find.text('All doses logged'), findsOneWidget);
    expect(find.text('All done for this slot'), findsOneWidget);
    expect(find.text('LOGGED · 4'), findsOneWidget);
    expect(find.text('Mark all taken'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets("Today's Reminders sheet displays distinct status pills and Open full schedule button", (tester) async {
    bool openedMeds = false;
    final now = DateTime(2026, 12, 28, 12, 30);
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Pantoprazole',
        dosage: '40 mg',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 28, 8, 0),
        status: 'pending', // >2h overdue -> Missed
      ),
      ScheduledDoseItem(
        medicationId: 'm2',
        name: 'Metformin',
        dosage: '500 mg',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '12:45',
        time12: '12:45 PM',
        scheduledFor: DateTime(2026, 12, 28, 12, 45),
        status: 'pending', // within 30m -> Due
      ),
      ScheduledDoseItem(
        medicationId: 'm3',
        name: 'Vitamin D',
        slot: 'evening',
        slotLabel: 'Evening',
        doseAmount: '1',
        time24: '18:00',
        time12: '06:00 PM',
        scheduledFor: DateTime(2026, 12, 28, 18, 0),
        status: 'taken',
      ),
      ScheduledDoseItem(
        medicationId: 'm4',
        name: 'Montelukast',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 28, 21, 0),
        status: 'pending', // >30m away -> Upcoming
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: now,
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () => openedMeds = true,
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();

    expect(find.text("Today's Reminders"), findsOneWidget);
    expect(
      find.text('Mon, Dec 28 · 1 missed, 1 due, 1 upcoming'),
      findsOneWidget,
    );
    expect(find.text('Missed'), findsOneWidget);
    expect(find.text('Due'), findsOneWidget);
    expect(find.text('Taken'), findsOneWidget);
    expect(find.text('Upcoming'), findsOneWidget);

    // Missed row uses cross icon with Light Mode rose-blush tile and crimson icon
    final missedCloseIcon = tester.widget<Icon>(find.byIcon(Icons.close_rounded).last);
    expect(missedCloseIcon.size, 19);
    expect(missedCloseIcon.color, const Color(0xFFB91C1C));
    final missedTileLight = tester.widget<Container>(
      find.ancestor(of: find.byIcon(Icons.close_rounded).last, matching: find.byType(Container)).first,
    );
    final missedLightDeco = missedTileLight.decoration as BoxDecoration;
    expect(missedLightDeco.color, const Color(0xFFFDECEC));

    expect(find.text('08:00 AM · Morning · 1 tablet'), findsOneWidget);
    expect(find.text('Open full schedule'), findsOneWidget);

    await tester.tap(find.text('Open full schedule'));
    await tester.pumpAndSettle();
    expect(openedMeds, isTrue);
  });

  testWidgets("Today's Reminders Missed row uses Dark Mode cross icon tile styling", (tester) async {
    final now = DateTime(2026, 12, 28, 12, 30);
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Pantoprazole',
        dosage: '40 mg',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 28, 8, 0),
        status: 'pending', // >2h overdue -> Missed
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: now,
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();

    // Find the 38x38 icon tile containing Icons.close_rounded inside the Missed row
    final missedRow = find.ancestor(
      of: find.text('Pantoprazole'),
      matching: find.byType(Row),
    ).first;
    final closeFinder = find.descendant(
      of: missedRow,
      matching: find.byIcon(Icons.close_rounded),
    );
    expect(closeFinder, findsOneWidget);
    final closeIcon = tester.widget<Icon>(closeFinder);
    expect(closeIcon.size, 19);
    expect(closeIcon.color, const Color(0xFFF87171));

    final tile = tester.widget<Container>(
      find.ancestor(of: closeFinder, matching: find.byType(Container)).first,
    );
    final deco = tile.decoration as BoxDecoration;
    expect(deco.color, const Color(0xFF2D191C));
    expect((deco.border as Border).top.color, const Color(0xFF52272D));
    expect((deco.border as Border).top.width, 1.0);
  });

  testWidgets('Home Up Next card, missed earlier chip, and reminder sheet row emit exact MedFocusTarget', (tester) async {
    MedFocusTarget? lastTarget;
    int plainOpens = 0;
    final now = DateTime(2026, 12, 28, 10, 30);
    final items = [
      ScheduledDoseItem(
        medicationId: 'm-morning',
        name: 'Amoxyclav',
        slot: 'morning',
        slotLabel: 'Morning',
        doseAmount: '1',
        time24: '08:00',
        time12: '08:00 AM',
        scheduledFor: DateTime(2026, 12, 28, 8, 0),
        status: 'pending', // missed at 10:30 AM
      ),
      ScheduledDoseItem(
        medicationId: 'm-night',
        name: 'Montelukast',
        dosage: '10 mg',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 28, 21, 0),
        status: 'pending',
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: now,
            doseItemsOverride: items,
            profileOverride: const {},
            onProfileTap: () {},
            onOpenMeds: () => plainOpens++,
            onOpenMedsTarget: (t) => lastTarget = t,
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tapping Up Next card targets Montelukast / night
    await tester.tap(find.text('View schedule →'));
    expect(lastTarget?.medicationId, 'm-night');
    expect(lastTarget?.slotKey, 'night');
    expect(lastTarget?.requestId, 1);

    // Tapping 1 missed earlier chip targets Amoxyclav / morning with new requestId
    await tester.tap(find.text('1 missed earlier'));
    expect(lastTarget?.medicationId, 'm-morning');
    expect(lastTarget?.slotKey, 'morning');
    expect(lastTarget?.requestId, 2);

    // Tapping a specific row in Today's Reminders targets that exact row
    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Amoxyclav').last);
    await tester.pumpAndSettle();
    expect(lastTarget?.medicationId, 'm-morning');
    expect(lastTarget?.slotKey, 'morning');
    expect(lastTarget?.requestId, 3);
    expect(plainOpens, 0);

    // Tapping Open full schedule opens Meds normally without a focus target
    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open full schedule'));
    await tester.pumpAndSettle();
    expect(plainOpens, 1);
    expect(lastTarget?.requestId, 3);
  });

  testWidgets('Expired 1:30 PM snoozed dose does not hijack Home hero card at 7:45 PM', (tester) async {
    int? lastBadgeCount;
    final now = DateTime(2026, 12, 28, 19, 45);
    final items = [
      ScheduledDoseItem(
        medicationId: 'm-aft',
        name: 'Combiflam',
        slot: 'afternoon',
        slotLabel: 'Afternoon',
        doseAmount: '1',
        time24: '13:30',
        time12: '01:30 PM',
        scheduledFor: DateTime(2026, 12, 28, 13, 30),
        status: 'snoozed',
        snoozedUntil: DateTime(2026, 12, 28, 13, 45), // expired long before 7:45 PM
      ),
      ScheduledDoseItem(
        medicationId: 'm-night',
        name: 'Montelukast',
        dosage: '10 mg',
        slot: 'night',
        slotLabel: 'Night',
        doseAmount: '1',
        time24: '21:00',
        time12: '09:00 PM',
        scheduledFor: DateTime(2026, 12, 28, 21, 0),
        status: 'pending',
      ),
    ];

    expect(countActionableDoses(items, now: now), 1);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeDashboard(
            displayNameOverride: 'Arijeet',
            nowOverride: now,
            doseItemsOverride: items,
            profileOverride: const {},
            onPendingCountChanged: (c) => lastBadgeCount = c,
            onProfileTap: () {},
            onOpenMeds: () {},
            onOpenChat: ({prompt, attachMeds = false}) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('UP NEXT'), findsOneWidget);
    expect(find.text('Montelukast'), findsOneWidget);
    expect(find.text('1 missed earlier'), findsOneWidget);
    expect(find.textContaining('SNOOZED'), findsNothing);
    expect(lastBadgeCount, 1);

    // Reminders sheet also labels the expired snoozed dose as Missed
    await tester.tap(find.byIcon(Icons.notifications_none_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Missed'), findsOneWidget);
    expect(find.text('Snoozed'), findsNothing);
  });
}
