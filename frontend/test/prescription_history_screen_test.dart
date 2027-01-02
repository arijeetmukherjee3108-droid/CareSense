import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  late Directory tempDir;
  late File tempImage;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cs_rx_hist_test_');
    tempImage = File('${tempDir.path}/rx.png');
    await tempImage.writeAsBytes(_kTinyPng);

    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_prescriptions'): jsonEncode([
        {
          'date': '2026-12-31T06:13:00.000Z',
          'imagePath': tempImage.path,
          'medicines': [
            {
              'id': 'rx-1',
              'name': 'Paracetamol',
              'dosage': '500 mg',
              'slot_doses': {'morning': '1', 'afternoon': '1'},
            },
            {
              'id': 'rx-2',
              'name': 'Cetirizine',
              'dosage': null,
              'slot_doses': {'evening': '1'},
            },
            {
              'id': 'rx-3',
              'name': 'Pantoprazole',
              'dosage': '40 mg',
              'slot_doses': {'morning': '1'},
            },
            {
              'id': 'rx-4',
              'name': 'Montelukast',
              'dosage': 'null',
              'slot_doses': {'night': '1'},
            },
            {
              'id': 'rx-5',
              'name': 'Vitamin D3',
              'dosage': '1000 IU',
              'frequency': 'OD',
            },
          ],
        },
      ]),
      UserStorage.key('saved_medications'): jsonEncode([
        {'id': 'rx-1', 'name': 'Paracetamol', 'schedule_type': 'daily'},
        {'id': 'rx-2', 'name': 'Cetirizine', 'schedule_type': 'daily'},
      ]),
    });
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
      'collapsed card shows 3 chips + "+2 more", taps to expand ledger, opens full-screen image viewer & confirms deletes',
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
    expect(find.textContaining('5 medicines'), findsOneWidget);
    // Collapsed chips preview (3 visible + "+2 more")
    expect(find.text('+2 more'), findsOneWidget);
    expect(find.text('Paracetamol'), findsAtLeastNWidgets(1));
    expect(find.byIcon(Icons.zoom_in_rounded), findsOneWidget);
    // Never renders literal "null"
    expect(find.textContaining('null'), findsNothing);

    // Tap thumbnail to open full-screen InteractiveViewer modal
    await tester.tap(find.byTooltip('View prescription image'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byTooltip('Close viewer'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);

    // Tap card to expand ledger view
    await tester.tap(find.textContaining('5 medicines'));
    await tester.pumpAndSettle();
    expect(find.text('Morning: 1, Afternoon: 1'), findsOneWidget);
    expect(find.text('Evening: 1'), findsOneWidget);
    expect(find.text('500 mg'), findsOneWidget);
    expect(find.text('View full prescription'), findsOneWidget);
    expect(find.textContaining('null'), findsNothing);

    // Clear all requires confirmation
    await tester.tap(find.byTooltip('Clear all prescriptions'));
    await tester.pumpAndSettle();
    expect(find.text('Clear all prescriptions?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Single delete requires confirmation & cascades saved_medications removal
    await tester.tap(find.byTooltip('Delete prescription'));
    await tester.pumpAndSettle();
    expect(find.text('Delete prescription?'), findsOneWidget);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    final remaining = jsonDecode(prefs.getString(UserStorage.key('saved_medications')) ?? '[]') as List;
    expect(remaining, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
