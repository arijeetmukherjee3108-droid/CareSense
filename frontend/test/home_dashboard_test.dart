import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/home_screen.dart';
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
    await tester.pump();

    // Sculpted Header
    expect(find.text('CareSense'), findsWidgets);
    expect(find.text('Sun, 27 Dec'), findsOneWidget);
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

    // Block 4: Compact Health Profile Strip (scroll down inside CustomScrollView)
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Health Profile'), findsOneWidget);
    expect(find.text('Blood group A+ · 1 allergy saved'), findsOneWidget);

    // Scroll back up to top for header/card tap checks
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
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

    // Scroll back up to top so the sculpted header bell is visible
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pumpAndSettle();

    // Reminders bell opens caught-up modal bottom sheet
    await tester.tap(find.byIcon(Icons.notifications_none_rounded));
    await tester.pumpAndSettle();
    expect(
      find.text("You're all caught up — no pending reminders"),
      findsOneWidget,
    );
  });

  testWidgets('Up Next card marks dose taken and transitions to All caught up', (tester) async {
    final items = [
      ScheduledDoseItem(
        medicationId: 'm1',
        name: 'Dolo 650',
        dosage: '650 mg',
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
            displayNameOverride: 'Ananya',
            nowOverride: DateTime(2026, 12, 27, 15, 30),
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

    expect(find.text('UP NEXT'), findsOneWidget);
    expect(find.text('Dolo 650'), findsOneWidget);
    expect(find.text('Mark taken'), findsOneWidget);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('Add blood group & allergies'), findsOneWidget);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mark taken'));
    await tester.pump();

    expect(find.text("TODAY'S MEDS"), findsOneWidget);
    expect(find.text('All caught up'), findsOneWidget);
    expect(find.text('1 of 1 doses taken'), findsOneWidget);
  });
}
