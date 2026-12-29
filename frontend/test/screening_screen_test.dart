import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/result_screen.dart';
import 'package:frontend/screens/screening_screen.dart';
import 'package:frontend/widgets/squishy_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('computeAgeFromDob calculates exact age and clamps 1..120', () {
    final now = DateTime(2026, 12, 28);
    expect(computeAgeFromDob('2000-12-28', now: now), 26);
    expect(computeAgeFromDob('2000-12-29', now: now), 25);
    expect(computeAgeFromDob('2026-12-20', now: now), 1);
    expect(computeAgeFromDob('1880-01-01', now: now), 120);
    expect(computeAgeFromDob('invalid', now: now), isNull);
    expect(computeAgeFromDob(null, now: now), isNull);
  });

  test('mapBiologicalSexToScreeningGender maps profile values cleanly', () {
    expect(mapBiologicalSexToScreeningGender('Male'), 'Male');
    expect(mapBiologicalSexToScreeningGender('female'), 'Female');
    expect(mapBiologicalSexToScreeningGender('Other'), 'Others');
    expect(mapBiologicalSexToScreeningGender('Others'), 'Others');
    expect(mapBiologicalSexToScreeningGender(''), isNull);
    expect(mapBiologicalSexToScreeningGender(null), isNull);
  });

  testWidgets(
      'compact Add spot photo card opens sheet, plain Analyze Image CTA, zero overflows at 360px',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: ScreeningScreen()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Skin Spot Check'), findsOneWidget);
    expect(find.text('Upload spot photo'), findsOneWidget);
    expect(
      find.text('Take a photo or choose from gallery'),
      findsOneWidget,
    );
    expect(find.text('Tap to upload'), findsOneWidget);
    expect(find.byIcon(Icons.add_a_photo_outlined), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    expect(find.byIcon(Icons.auto_awesome_outlined), findsNothing);
    expect(find.text('Analyze Image'), findsOneWidget);

    // Sticky CTA stays disabled until a photo is chosen.
    final disabledCta = find.ancestor(
      of: find.text('Analyze Image'),
      matching: find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.button == true,
      ),
    );
    expect(
      tester.widget<Semantics>(disabledCta.first).properties.enabled,
      isFalse,
    );

    // Tapping the dashed upload box opens the Scan Prescription-style sheet.
    await tester.tap(find.text('Tap to upload'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Use a clear, well-lit close-up photo so the spot is easy to inspect.',
      ),
      findsOneWidget,
    );
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Use camera'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Pick from photos'), findsOneWidget);
    Navigator.of(tester.element(find.text('Take photo'))).pop();
    await tester.pumpAndSettle();

    // Body Location opens a compact scrollable sheet with check indicator.
    await tester.ensureVisible(find.text('Abdomen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abdomen'));
    await tester.pumpAndSettle();
    final sheetList = find.byType(ListView);
    await tester.scrollUntilVisible(
      find.text('Scalp'),
      120,
      scrollable: find.descendant(
        of: sheetList,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('Scalp'));
    await tester.pumpAndSettle();
    expect(find.text('Scalp'), findsOneWidget);
  });

  testWidgets(
      'numeric Age stepper supports profile prefill, buttons, and direct typing',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dob = DateTime(DateTime.now().year - 24, 1, 1);
    final dobIso =
        '${dob.year}-${dob.month.toString().padLeft(2, '0')}-${dob.day.toString().padLeft(2, '0')}';

    SharedPreferences.setMockInitialValues({
      'user_profile_local': jsonEncode({
        'date_of_birth': dobIso,
        'biological_sex': 'Female',
      }),
    });

    await tester.pumpWidget(const MaterialApp(home: ScreeningScreen()));
    await tester.pumpAndSettle();

    final expectedAge = computeAgeFromDob(dobIso)!;
    expect(find.text('From profile'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '$expectedAge',
    );
    expect(find.text('yrs'), findsOneWidget);

    // Stepper + / - buttons update value cleanly and morph badge From profile -> Custom -> From profile.
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '${expectedAge + 1}',
    );
    expect(find.text('Custom'), findsOneWidget);
    expect(find.text('From profile'), findsNothing);

    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '$expectedAge',
    );
    expect(find.text('From profile'), findsOneWidget);

    // Direct numeric typing clamps to 1..120 on submit.
    await tester.enterText(find.byType(TextField), '150');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '120',
    );

    // Gender remains editable after prefill.
    await tester.tap(find.text('Others'));
    await tester.pumpAndSettle();
    final othersCheck = find.descendant(
      of: find.ancestor(
        of: find.text('Others'),
        matching: find.byType(AnimatedContainer),
      ),
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(othersCheck, findsOneWidget);
  });

  testWidgets('vertical drag scrolls cleanly without triggering card stuck squish',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: ScreeningScreen()));
    await tester.pumpAndSettle();

    final scrollView = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(scrollView.physics, isA<ClampingScrollPhysics>());
    expect(
      scrollView.keyboardDismissBehavior,
      ScrollViewKeyboardDismissBehavior.onDrag,
    );

    // Drag upward starting right on Spot Details card.
    final start = tester.getCenter(find.text('Spot Details'));
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 120));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  test('formatScreeningErrorMessage handles 503 and SCREENING_DISABLED cleanly', () {
    expect(
      formatScreeningErrorMessage(
        503,
        jsonEncode({
          'code': 'SCREENING_DISABLED',
          'detail': 'Skin Spot Check is disabled in cloud preview mode.',
        }),
      ),
      kScreeningDisabledUserMessage,
    );
    expect(
      formatScreeningErrorMessage(503, 'Service Unavailable'),
      kScreeningDisabledUserMessage,
    );
    expect(
      formatScreeningErrorMessage(
        400,
        jsonEncode({'code': 'SCREENING_DISABLED'}),
      ),
      kScreeningDisabledUserMessage,
    );
    expect(formatScreeningErrorMessage(500, 'oops'), 'Server Error: 500');
  });

  testWidgets('ResultScreen renders HAM10000 research preview pill with zero overflows',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: ResultScreen(
          prediction: 'nv',
          confidence: 0.91,
          riskTier: 'Low/Moderate',
          message: 'Experimental screening support only.',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text(
        'Research preview · Trained on HAM10000 dermoscopic images (not validated for phone photos).',
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.science_outlined), findsOneWidget);
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
    expect(find.text('BENIGN'), findsOneWidget);
  });

  testWidgets(
      'SquishExclusion prevents parent SquishyCard from squishing on inner control tap',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SquishyCard(
            key: ValueKey('outer-card'),
            pressedScale: 0.986,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Header'),
                SquishExclusion(
                  child: SizedBox(
                    width: 120,
                    height: 44,
                    child: Center(child: Text('Inner Control')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final outerScaleFinder = find.descendant(
      of: find.byKey(const ValueKey('outer-card')),
      matching: find.byType(ScaleTransition),
    );

    // Pressing inside SquishExclusion keeps outer scale at 1.0.
    final innerGesture = await tester.startGesture(
      tester.getCenter(find.text('Inner Control')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.widget<ScaleTransition>(outerScaleFinder).scale.value, 1.0);
    await innerGesture.up();
    await tester.pumpAndSettle();

    // Pressing outside SquishExclusion squishes outer card.
    final headerGesture = await tester.startGesture(
      tester.getCenter(find.text('Header')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      tester.widget<ScaleTransition>(outerScaleFinder).scale.value,
      lessThan(1.0),
    );
    await headerGesture.up();
    await tester.pumpAndSettle();
  });
}
