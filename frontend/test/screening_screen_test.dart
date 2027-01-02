import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/result_screen.dart';
import 'package:frontend/core/user_storage.dart';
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
    expect(mapBiologicalSexToScreeningGender('Other'), 'Other');
    expect(mapBiologicalSexToScreeningGender('Others'), 'Other');
    expect(mapBiologicalSexToScreeningGender(''), isNull);
    expect(mapBiologicalSexToScreeningGender(null), isNull);
  });

  testWidgets(
      'unboxed research caption, streamlined Upload spot photo card & sheet, zero overflows at 360px',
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
      find.text('Tap to take a photo or choose from gallery'),
      findsOneWidget,
    );
    // Redundant nested "Tap to upload" pill button removed.
    expect(find.text('Tap to upload'), findsNothing);
    // No profile saved -> neutral default without "From profile" label.
    expect(find.text('From profile'), findsNothing);
    expect(find.text('30 yrs'), findsOneWidget);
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

    // Tapping anywhere on the upload card opens the Scan Prescription-style sheet.
    await tester.tap(find.text('Upload spot photo'));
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

    // Body Location row opens a clean flat scrollable sheet with check indicator.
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
      'inline Age stepper & Gender switcher support profile prefill, buttons, and age dialog',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dob = DateTime(DateTime.now().year - 24, 1, 1);
    final dobIso =
        '${dob.year}-${dob.month.toString().padLeft(2, '0')}-${dob.day.toString().padLeft(2, '0')}';

    SharedPreferences.setMockInitialValues({
      UserStorage.key('profile_cache'): jsonEncode({
        'date_of_birth': dobIso,
        'biological_sex': 'Female',
      }),
    });

    await tester.pumpWidget(const MaterialApp(home: ScreeningScreen()));
    await tester.pumpAndSettle();

    final expectedAge = computeAgeFromDob(dobIso)!;
    expect(find.text('From profile'), findsOneWidget);
    expect(find.text('$expectedAge yrs'), findsOneWidget);

    // Stepper + / - buttons update value cleanly and toggle From profile -> Adjusted -> From profile.
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pumpAndSettle();
    expect(find.text('${expectedAge + 1} yrs'), findsOneWidget);
    expect(find.text('Adjusted'), findsOneWidget);
    expect(find.text('From profile'), findsNothing);

    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.pumpAndSettle();
    expect(find.text('$expectedAge yrs'), findsOneWidget);
    expect(find.text('From profile'), findsOneWidget);

    // Tapping age label opens quick numeric dialog and clamps to 1..120.
    await tester.tap(find.text('$expectedAge yrs'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '150');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('120 yrs'), findsOneWidget);
    expect(find.text('Adjusted'), findsOneWidget);

    // Gender remains editable via segmented switcher after prefill.
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    final otherSegment = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Other'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect(
      (otherSegment.decoration as BoxDecoration).color,
      const Color(0xFF18241D),
    );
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

  testWidgets(
      'ScreeningScreen Dark Mode palette, picker sheets & live Light/Dark toggle render cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final modeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
    addTearDown(modeNotifier.dispose);

    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: modeNotifier,
        builder: (_, mode, _) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: const ScreeningScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Pure Neutral Obsidian canvas #121215 & rounded #18191F header
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFF121215),
    );
    final darkHeader = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('Skin Spot Check'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect((darkHeader.decoration as BoxDecoration).color, const Color(0xFF18191F));

    // Neutral default Gender ('Other') uses forest emerald #1E844E when no profile is saved
    final otherSegment = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Other'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect(
      (otherSegment.decoration as BoxDecoration).color,
      const Color(0xFF1E844E),
    );

    // Disabled Analyze Image button uses #232631
    final cta = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Analyze Image'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect((cta.decoration as BoxDecoration).color, const Color(0xFF232631));

    // Body Location sheet uses #18191F dark surface (no white flash)
    await tester.ensureVisible(find.text('Abdomen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abdomen'));
    await tester.pumpAndSettle();
    final sheetContainer = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('Body Location').last,
            matching: find.byType(Container),
          )
          .first,
    );
    expect(
      (sheetContainer.decoration as BoxDecoration).color,
      const Color(0xFF18191F),
    );
    Navigator.of(tester.element(find.text('Back'))).pop();
    await tester.pumpAndSettle();

    // Live toggle to Light Mode restores sage canvas #E5E8CE
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFFE5E8CE),
    );
    expect(tester.takeException(), isNull);
  });
}
