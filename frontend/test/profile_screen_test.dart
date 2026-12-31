import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart' show themeNotifier;
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/screens/profile_screen.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  late String todayIso;

  setUp(() {
    final now = DateTime.now();
    todayIso =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    themeNotifier.value = ThemeMode.light;
    SharedPreferences.setMockInitialValues({
      'screening_history': jsonEncode([
        {
          'prediction': 'nv',
          'confidence': 0.999,
          'riskTier': 'Low/Moderate',
          'date': now.toIso8601String(),
          'heatmapBase64': base64Encode(_kTinyPng),
        },
        {
          'prediction': 'mel',
          'confidence': 0.82,
          'riskTier': 'High',
          'date': now.toIso8601String(),
        },
      ]),
      'saved_medications': jsonEncode([
        {
          'id': 'med-1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
          'start_date': todayIso,
          'duration_days': 5,
        },
        {
          'id': 'med-1', // duplicate ID should not be double-counted
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1', 'night': '1'},
          'start_date': todayIso,
          'duration_days': 5,
        },
        {
          'id': 'med-2',
          'name': 'Vitamin D3',
          'dosage': '1000 IU',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': todayIso,
          'duration_days': null,
        },
        {
          'id': 'med-sos', // SOS should not count toward active daily meds
          'name': 'Ibuprofen',
          'dosage': '400 mg',
          'schedule_type': 'as_needed',
          'start_date': todayIso,
        },
        {
          'id': 'med-expired',
          'name': 'OldCourse',
          'dosage': '250 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2020-01-01',
          'duration_days': 5,
        },
      ]),
      'saved_prescriptions': jsonEncode([
        {
          'date': now.toIso8601String(),
          'medicines': [
            {
              'id': 'med-1',
              'name': 'Pantoprazole',
              'dosage': null,
              'slot_doses': {'morning': '1'},
            },
            {
              'id': 'med-2',
              'name': 'Amoxicillin',
              'dosage': 'null',
              'frequency': '1-0-1',
            },
          ],
        },
      ]),
      'profile_date_of_birth': '2007-08-31',
      'profile_biological_sex': 'Male',
      'profile_phone_number': '9876543210',
    });
  });

  testWidgets(
      'hero card has single Edit profile entry, no Health Profile strip/row, accurate deduplicated Active Meds count',
      (tester) async {
    tester.view.physicalSize = const Size(360, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool openedMeds = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Arijeet Mukherjee',
          emailOverride: 'arijeet@example.com',
          remindersEnabledOverride: true,
          onOpenMeds: () => openedMeds = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Edit profile'), findsOneWidget);
    // Duplicate Health Profile strip/row and Screening History row removed
    expect(find.text('View'), findsNothing);
    expect(find.text('Health Profile'), findsNothing);
    expect(find.text('Screening History'), findsNothing);
    expect(find.text('Prescription History'), findsOneWidget);
    expect(find.text('Dark Mode'), findsOneWidget);
    expect(find.text('9876543210'), findsNothing);

    // Toggle Dark Mode switch (second Switch in Preferences) and verify ThemeMode + persistence
    final switches = find.byType(Switch);
    expect(switches, findsNWidgets(2));
    expect(themeNotifier.value, ThemeMode.light);
    await tester.tap(switches.at(1));
    await tester.pumpAndSettle();
    expect(themeNotifier.value, ThemeMode.dark);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('is_dark_mode'), isTrue);

    // Toggle Medication Reminders switch OFF then ON and verify persistence
    expect(tester.widget<Switch>(switches.at(0)).value, isTrue);
    await tester.tap(switches.at(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(prefs.getBool(NotificationService.remindersEnabledKey), isFalse);
    expect(find.text('Medication reminders paused'), findsOneWidget);

    await tester.tap(switches.at(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(prefs.getBool(NotificationService.remindersEnabledKey), isTrue);
    expect(find.text('Medication reminders enabled'), findsOneWidget);
    await tester.pumpAndSettle();

    // Active Meds dynamically updates on both delete (2 -> 0) and add (0 -> 1)
    expect(find.text('2'), findsNWidgets(2));
    await prefs.setString('saved_medications', jsonEncode([]));
    SyncService.syncCompletedTick.value++;
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);

    await prefs.setString(
      'saved_medications',
      jsonEncode([
        {
          'id': 'med-new',
          'name': 'Cetirizine',
          'dosage': '10 mg',
          'schedule_type': 'daily',
          'slot_doses': {'night': '1'},
          'start_date': todayIso,
          'duration_days': 7,
        },
      ]),
    );
    SyncService.syncCompletedTick.value++;
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);

    // Active Meds tile jumps straight to Meds tab
    await tester.tap(find.text('Active Meds'));
    await tester.pumpAndSettle();
    expect(openedMeds, isTrue);
  });

  testWidgets(
      'Delete My Data requires typing DELETE before enabling destructive button',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Rohan',
          emailOverride: 'rohan@example.com',
          remindersEnabledOverride: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Delete My Data'));
    await tester.tap(find.text('Delete My Data'));
    await tester.pumpAndSettle();

    final deleteBtn = find.widgetWithText(ElevatedButton, 'Delete Permanently');
    expect(deleteBtn, findsOneWidget);
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'DEL');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'delete');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(deleteBtn).onPressed, isNotNull);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Edit profile opens ProfileEditScreen', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Ananya',
          emailOverride: 'ananya@example.com',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditScreen), findsOneWidget);
  });

  testWidgets(
      'Screening History renders editorial cards, risk pills, thumbnails, and confirms before deleting',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
    expect(find.text('99.9% match'), findsOneWidget);
    expect(find.text('Melanoma'), findsOneWidget);
    expect(find.text('High Risk'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget); // heatmapBase64 thumbnail fallback
    expect(find.byIcon(Icons.biotech_outlined), findsOneWidget); // placeholder for no image

    // Single delete requires confirmation
    await tester.tap(find.byTooltip('Delete screening').first);
    await tester.pumpAndSettle();
    expect(find.text('Delete screening?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Melanocytic Nevus'), findsOneWidget);

    // Clear all requires confirmation
    await tester.tap(find.byTooltip('Clear all screenings'));
    await tester.pumpAndSettle();
    expect(find.text('Clear all screenings?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
  });

  testWidgets(
      'Prescription History never renders null dosage and confirms before deleting',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionHistoryScreen()),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('null'), findsNothing);

    // Tap card to expand ledger view and verify schedule pills (no null dosage)
    await tester.tap(find.textContaining('2 medicines'));
    await tester.pumpAndSettle();
    expect(find.text('Morning: 1'), findsOneWidget);
    expect(find.text('1-0-1'), findsOneWidget);
    expect(find.textContaining('null'), findsNothing);

    // Single delete requires confirmation
    await tester.tap(find.byTooltip('Delete prescription'));
    await tester.pumpAndSettle();
    expect(find.text('Delete prescription?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Pantoprazole'), findsAtLeastNWidgets(1));

    // Clear all requires confirmation
    await tester.tap(find.byTooltip('Clear all prescriptions'));
    await tester.pumpAndSettle();
    expect(find.text('Clear all prescriptions?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Pantoprazole'), findsAtLeastNWidgets(1));

    // Confirming delete cascades removal of associated saved_medications
    await tester.tap(find.byTooltip('Delete prescription'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    final remainingMeds = jsonDecode(prefs.getString('saved_medications') ?? '[]') as List;
    final remainingIds = remainingMeds.map((m) => (m as Map)['id']).toSet();
    expect(remainingIds.contains('med-1'), isFalse);
    expect(remainingIds.contains('med-2'), isFalse);
  });
}
