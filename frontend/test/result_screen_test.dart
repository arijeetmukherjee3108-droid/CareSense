import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/result_screen.dart';

// Valid 1x1 transparent PNG bytes for Image.memory in widget tests.
final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  testWidgets(
      'fresh scan renders editorial verdict card, inline metadata, interactive Split Grad-CAM & compact bottom bar at 360px',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ResultScreen(
          prediction: 'nv',
          confidence: 1.0,
          riskTier: 'Low/Moderate',
          message: 'Experimental screening support only.',
          heatmapBase64: base64Encode(_kTinyPng),
          originalImageBytes: _kTinyPng,
          age: 25,
          gender: 'Female',
          localization: 'lower extremity',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Analysis Result'), findsOneWidget);
    expect(find.text('Skin Spot Check'), findsOneWidget);
    expect(
      find.text(
        'Research preview · Trained on HAM10000 dermoscopic images (not validated for phone photos).',
      ),
      findsOneWidget,
    );

    // Editorial verdict card (94x94 ring comfortably holds 100.0% + CONFIDENCE)
    expect(find.text('100.0%'), findsOneWidget);
    expect(find.text('CONFIDENCE'), findsOneWidget);
    expect(find.text('BENIGN'), findsOneWidget);
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
    expect(find.text('Common pigmented mole'), findsOneWidget);
    expect(find.text('25 yrs  ·  Female  ·  Lower extremity'), findsOneWidget);

    // ABCDE card removed completely
    expect(find.text('What Dermatologists Check'), findsNothing);

    // Interactive Grad-CAM mode pills & thermal legend
    expect(find.text('Split'), findsOneWidget);
    expect(find.text('Heatmap'), findsOneWidget);
    expect(find.text('Original'), findsNWidgets(2)); // mode pill + corner micro-tag
    expect(find.text('Low focus'), findsOneWidget);
    expect(find.text('High AI focus'), findsOneWidget);

    // Switch Grad-CAM modes cleanly
    await tester.ensureVisible(find.text('Heatmap'));
    await tester.tap(find.text('Heatmap'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);

    // Compact side-by-side bottom action bar
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Ask AI about result'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'uncertain low-confidence & history fallback render cleanly with zero overflows',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ResultScreen(
          prediction: 'nv',
          confidence: 0.475,
          riskTier: 'Low/Moderate',
          message: 'Low confidence.',
          heatmapBase64: base64Encode(_kTinyPng),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('UNCERTAIN'), findsOneWidget);
    expect(find.text('47.5%'), findsOneWidget);
    expect(find.text('Melanocytic Nevus'), findsOneWidget);
    expect(find.text('Split'), findsNothing);
    expect(find.text('Original'), findsNothing);
    expect(find.text('Tap to zoom'), findsOneWidget);
    expect(find.text('What Dermatologists Check'), findsNothing);
    // Clean scan hides both heavy-occlusion warning banner and filter caption
    expect(find.byIcon(Icons.photo_camera_outlined), findsNothing);
    expect(
      find.text(
        'Hair-artifact filter applied for analysis; original photo preserved.',
      ),
      findsNothing,
    );
  });

  testWidgets(
      'moderate hair scan shows muted hair-filter caption without warning banner',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ResultScreen(
          prediction: 'bkl',
          confidence: 0.78,
          riskTier: 'Low/Moderate',
          message: 'Experimental screening support only.',
          heatmapBase64: base64Encode(_kTinyPng),
          originalImageBytes: _kTinyPng,
          hairRatio: 0.089,
          occlusionZone: 'moderate',
          hairRemovalApplied: true,
          qualityWarning: null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.text(
        'Hair-artifact filter applied for analysis; original photo preserved.',
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.photo_camera_outlined), findsNothing);
  });

  testWidgets(
      'heavy occlusion scan displays retake warning banner without filter caption',
      (tester) async {
    const warning =
        'Heavy hair occlusion detected — consider retaking or cropping closer to the skin spot for clearer analysis.';
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ResultScreen(
          prediction: 'nv',
          confidence: 0.62,
          riskTier: 'Low/Moderate',
          message: 'Experimental screening support only.',
          heatmapBase64: base64Encode(_kTinyPng),
          originalImageBytes: _kTinyPng,
          hairRatio: 0.2321,
          occlusionZone: 'heavy_occlusion',
          hairRemovalApplied: false,
          qualityWarning: warning,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(warning), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_outlined), findsOneWidget);
    expect(
      find.text(
        'Hair-artifact filter applied for analysis; original photo preserved.',
      ),
      findsNothing,
    );
  });

  testWidgets(
      'ResultScreen Dark Mode palette, mode pills & bottom bar render cleanly at 360px',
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
          home: ResultScreen(
            prediction: 'nv',
            confidence: 0.982,
            riskTier: 'Low/Moderate',
            message: 'Experimental screening support only.',
            heatmapBase64: base64Encode(_kTinyPng),
            originalImageBytes: _kTinyPng,
            age: 19,
            gender: 'Male',
            localization: 'abdomen',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFF121215),
    );
    expect(
      tester.widget<Text>(find.text('BENIGN')).style?.color,
      const Color(0xFF4ADE80),
    );
    final splitPill = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('Split'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect((splitPill.decoration as BoxDecoration).color, const Color(0xFF1E844E));

    final doneCard = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('Done'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect((doneCard.decoration as BoxDecoration).color, const Color(0xFF262936));

    final askAiCard = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('Ask AI about result'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(
      ((askAiCard.decoration as BoxDecoration).gradient as LinearGradient)
          .colors,
      const [Color(0xFF1E844E), Color(0xFF16693D)],
    );

    // Live switch to Light Mode updates canvas to #E5E8CE
    modeNotifier.value = ThemeMode.light;
    await tester.pumpAndSettle();
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xFFE5E8CE),
    );
    expect(tester.takeException(), isNull);
  });
}
