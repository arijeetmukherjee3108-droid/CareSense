import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/prescription_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Scan Prescription renders dashed upload CTA, 2-col Strength/Duration & Re-scan rule on 360px width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Scan Prescription'), findsOneWidget);
    expect(find.text('Upload prescription'), findsOneWidget);
    expect(find.text('Tap to upload'), findsOneWidget);
    expect(find.byIcon(Icons.add_a_photo_outlined), findsOneWidget);
    expect(find.text('Extract Medications'), findsOneWidget);
    expect(find.text('Review Medications'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Test Notification (10s)'), findsNothing);
    expect(tester.takeException(), isNull);

    // Opening Upload prescription sheet shows the restored 2-column Take photo / Gallery cards
    await tester.tap(find.text('Tap to upload'));
    await tester.pumpAndSettle();
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Use camera'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Pick from photos'), findsOneWidget);
    // Close sheet
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Add a manual medication card -> no Extract or Re-scan button remains
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Extract Medications'), findsNothing);
    expect(find.text('Re-scan photo'), findsNothing);
    expect(find.text('MEDICATION 1'), findsOneWidget);
    expect(find.text('RX #1'), findsNothing);
    expect(find.text('Needs review'), findsNothing);
    expect(find.text('Strength'), findsOneWidget);
    expect(find.text('Duration'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(find.text('Daily'), findsOneWidget);

    // Segmented Scheduled | As needed + 4-column routine tiles + inline amber caption
    expect(find.text('Scheduled'), findsOneWidget);
    expect(find.text('As needed'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('Afternoon'), findsOneWidget);
    expect(find.text('Evening'), findsOneWidget);
    expect(find.text('Night'), findsOneWidget);
    expect(find.text('Pick at least 1'), findsOneWidget);

    // Selecting Morning reveals per-slot quantity field with `tab` suffix
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();
    expect(find.text('Morning dose'), findsOneWidget);
    expect(find.text('tab'), findsOneWidget);
    expect(find.text('Pick at least 1'), findsNothing);

    // Meal timing pill bar
    expect(find.text('Any time'), findsOneWidget);
    expect(find.text('Before meal'), findsOneWidget);
    expect(find.text('With meal'), findsOneWidget);
    expect(find.text('After meal'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Confirm & Save'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(tester.takeException(), isNull);

    // Opening Duration dropdown and selecting Custom reveals Days input
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom').last);
    await tester.pumpAndSettle();
    expect(find.text('Days'), findsOneWidget);

    // Tapping As needed collapses 4-tile grid and shows slim note
    await tester.ensureVisible(find.text('As needed'));
    await tester.tap(find.text('As needed'));
    await tester.pumpAndSettle();
    expect(
      find.text('No scheduled reminders — log whenever needed'),
      findsOneWidget,
    );
    expect(find.text('Morning'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Uploaded photo tap opens zoom viewer; Change photo opens Camera/Gallery sheet only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tmpDir = Directory.systemTemp.createTempSync('rx_preview_test_');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
    final dummyFile = File('${tmpDir.path}/rx.png');
    // Valid 1x1 transparent PNG so Image.file decodes immediately in widget tests.
    dummyFile.writeAsBytesSync(const <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: PrescriptionScreen(initialImage: dummyFile),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tap to zoom'), findsOneWidget);
    expect(find.text('Change photo'), findsOneWidget);

    // 1. Tapping photo preview opens full-screen InteractiveViewer
    await tester.tap(find.byKey(const ValueKey('rx_photo_preview_tap')));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.minScale, 1.0);
    expect(viewer.maxScale, 4.5);
    expect(find.text('Prescription'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);

    // 2. Tapping "Change photo" opens restored 2-card Camera/Gallery sheet WITHOUT opening viewer
    await tester.tap(find.byKey(const ValueKey('rx_change_photo_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Use camera'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Pick from photos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Allergy alert banner, doctor override, edit reset, and save-time gate work cleanly', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      UserStorage.key('user_drug_allergies'): '["Aspirin / NSAIDs"]',
      UserStorage.key('user_health_conditions'): '[]',
    });

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    // Add manual card and select Morning slot so required validation passes
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();

    // Type Combiflam -> polished allergy alert banner appears immediately
    final nameField = find.byType(TextField).first;
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Combiflam');
    await tester.pumpAndSettle();

    expect(find.text('Allergy alert'), findsOneWidget);
    expect(find.text('Aspirin / NSAIDs'), findsOneWidget);
    expect(find.text('My doctor approved this'), findsOneWidget);

    // Tapping Confirm & Save without acknowledging opens Doctor approval needed dialog
    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pumpAndSettle();

    expect(find.text('Doctor approval needed'), findsOneWidget);
    expect(find.text('Combiflam'), findsAtLeastNWidgets(1));
    expect(
      find.text('Conflicts with Aspirin / NSAIDs'),
      findsOneWidget,
    );
    await tester.tap(find.text('Review cards'));
    await tester.pumpAndSettle();

    // Approve on the card -> morphs into crisp acknowledged sage status bar
    await tester.ensureVisible(find.text('My doctor approved this'));
    await tester.tap(find.text('My doctor approved this'));
    await tester.pumpAndSettle();

    expect(find.text('Doctor approved'), findsOneWidget);
    expect(find.text('Okay to save · Flagged for Aspirin / NSAIDs'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    // Editing medicine name to a different conflicting drug resets approval
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Diclofenac');
    await tester.pumpAndSettle();

    expect(find.text('Doctor approved'), findsNothing);
    expect(find.text('My doctor approved this'), findsOneWidget);

    // Confirm & Save without acknowledging opens gate -> Yes, doctor approved proceeds to save
    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pumpAndSettle();
    expect(find.text('Doctor approval needed'), findsOneWidget);
    expect(
      find.text('Conflicts with Aspirin / NSAIDs'),
      findsOneWidget,
    );
    await tester.tap(find.text('Yes, doctor approved'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Doctor approval needed'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsAtLeastNWidgets(0));
  });

  testWidgets('Approving directly on card lets Confirm & Save skip the approval dialog', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      UserStorage.key('user_drug_allergies'): '["Aspirin / NSAIDs"]',
      UserStorage.key('user_health_conditions'): '[]',
    });

    await tester.pumpWidget(
      const MaterialApp(home: PrescriptionScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(TextField).first);
    await tester.enterText(find.byType(TextField).first, 'Combiflam');
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('My doctor approved this'));
    await tester.tap(find.text('My doctor approved this'));
    await tester.pumpAndSettle();
    expect(find.text('Doctor approved'), findsOneWidget);

    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Doctor approval needed'), findsNothing);
  });

  testWidgets('Neutral Obsidian dark mode & live Light/Dark toggle render cleanly at 360px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      UserStorage.key('user_drug_allergies'): '["Aspirin / NSAIDs"]',
      UserStorage.key('user_health_conditions'): '[]',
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
          home: const PrescriptionScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Dark Mode canvas is pure Neutral Obsidian #121215
    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(darkScaffold.backgroundColor, const Color(0xFF121215));

    // Upload sheet renders in Dark Mode without overflow
    await tester.tap(find.text('Tap to upload'));
    await tester.pumpAndSettle();
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Add manual medication card & select Morning + After meal
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Morning'));
    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('After meal'));
    await tester.tap(find.text('After meal'));
    await tester.pumpAndSettle();

    // Selected meal timing chip uses monochrome #F2F3F7 fill with #121215 text
    final afterMealContainer = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('After meal'),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    expect(
      (afterMealContainer.decoration! as BoxDecoration).color,
      const Color(0xFFF2F3F7),
    );
    final afterMealText = tester.widget<Text>(find.text('After meal'));
    expect(afterMealText.style?.color, const Color(0xFF121215));

    // Trigger allergy alert + Doctor approval dialog in Dark Mode
    final nameField = find.byType(TextField).first;
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Combiflam');
    await tester.pumpAndSettle();
    expect(find.text('Allergy alert'), findsOneWidget);

    await tester.ensureVisible(find.text('Confirm & Save'));
    await tester.tap(find.text('Confirm & Save'));
    await tester.pumpAndSettle();
    final darkDialog = tester.widget<Dialog>(find.byType(Dialog));
    expect(darkDialog.backgroundColor, const Color(0xFF1C1D22));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Review cards'));
    await tester.pumpAndSettle();

    // 2. Live switch to Light Mode updates immediately without losing card state
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();

    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(lightScaffold.backgroundColor, const Color(0xFFE5E8CE));
    expect(find.text('Combiflam'), findsOneWidget);
    final lightAfterMealContainer = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('After meal'),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    expect(
      (lightAfterMealContainer.decoration! as BoxDecoration).color,
      const Color(0xFFE7F2EC),
    );
    final lightAfterMealText = tester.widget<Text>(find.text('After meal'));
    expect(lightAfterMealText.style?.color, const Color(0xFF163829));
    expect(tester.takeException(), isNull);
  });
}
