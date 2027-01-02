import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/ai_first_aid_screen.dart';
import 'package:frontend/screens/home_screen.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() {
    UserStorage.debugUidOverride = null;
    dismissCareSenseToast();
  });

  testWidgets(
      '1) AI Chat auto-switches Dermatology topic chip to All when My meds is toggled ON',
      (tester) async {
    UserStorage.debugUidOverride = 'u_chat_fix';
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'start_date': '2026-12-30',
        },
      ]),
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: AIFirstAidScreen(
          initialCategory: 'dermatology',
          screeningContext: {
            'predicted_class': 'nv',
            'confidence': 0.92,
            'risk_tier': 'Low',
          },
          attachMedsByDefault: false,
          requestToken: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify initial header context pill is Dermatology
    expect(find.text('Dermatology'), findsOneWidget);

    // Tap "My meds" pill inside the composer.
    await tester.tap(find.text('My meds'));
    await tester.pumpAndSettle();

    // Verify "My meds" is active and header context switched to "All topics".
    expect(find.text('All topics'), findsOneWidget);
    expect(find.text('Dermatology'), findsNothing);
    final medsPill = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.text('My meds'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect((medsPill.decoration as BoxDecoration).color, const Color(0xFFECEFD9));
  });

  testWidgets(
      '2) MedsCalendarScreen removes hardcoded Xiaomi/MIUI tip banner completely',
      (tester) async {
    UserStorage.debugUidOverride = 'u_meds_clean';
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MaterialApp(home: MedsCalendarScreen()));
    await tester.pumpAndSettle();

    expect(find.textContaining('Xiaomi'), findsNothing);
    expect(find.textContaining('MIUI'), findsNothing);
    expect(find.textContaining('Autostart'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      '3) Meds walkthrough 2/2 finds non-null target rect on empty-state Add Prescription button',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    UserStorage.debugUidOverride = 'u_meds_empty';
    SharedPreferences.setMockInitialValues({});

    final adherenceKey = GlobalKey();
    final addRxKey = GlobalKey();
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return MedsCalendarScreen(
              adherenceCardKey: adherenceKey,
              scanPrescriptionKey: addRxKey,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await controller.startTabTour(
      userId: 'u_meds_empty',
      tabKey: 'meds',
      tabLabel: 'Meds',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          targetKey: adherenceKey,
          title: 'Track Adherence',
          description: 'Review your progress.',
        ),
        WalkthroughStep(
          targetKey: addRxKey,
          title: 'Scan Prescriptions',
          description: 'Add your first prescription.',
        ),
      ],
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    // Advance to Meds 2/2 (empty-state Add Prescription button).
    await tester.tap(find.text('Next'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.text('Meds · 2/2'), findsOneWidget);
    final overlayWidget =
        tester.widget<AppWalkthroughOverlay>(find.byType(AppWalkthroughOverlay));
    expect(overlayWidget.targetRect, isNotNull);
    expect(overlayWidget.targetRect!.width, greaterThan(40));
    expect(tester.takeException(), isNull);

    controller.dispose();
  });

  testWidgets(
      '4) Tapping Meds bottom-nav tab starts Meds walkthrough immediately without extra screen tap',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final uid = await WalkthroughService.currentUserId();
    await WalkthroughService.enableForUser(uid);
    // Mark Home seen so only Meds triggers when we tap it.
    await WalkthroughService.markTabSeen('home', userId: uid);

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AppWalkthroughOverlay), findsNothing);

    // Tap the Meds slot (2nd tab in bottom dock).
    final size = tester.getSize(find.byType(Scaffold).first);
    await tester.tapAt(Offset(size.width * 0.37, size.height - 40));
    // Wait for PageView slide (300ms) + frame + 60ms settle + 250ms measure loop.
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 300));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 90));
    }

    expect(find.byType(AppWalkthroughOverlay), findsOneWidget);
    expect(find.text('Meds · 1/2'), findsOneWidget);
    expect(find.text('Add Prescription'), findsWidgets);
    await tester.tap(find.text('Next'));
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 90));
    }
    expect(find.text('Meds · 2/2'), findsOneWidget);
    expect(find.text('Adherence Report'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      '5) CareSenseToast capsule, reduced motion, Undo toast, and persistent top amber banner behave properly',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(dismissCareSenseBanner);

    expect(
      sanitizeToastMessage('SocketException: Failed host lookup: api.local'),
      "Couldn't reach CareSense server. Please check your connection.",
    );

    late BuildContext savedCtx;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              savedCtx = ctx;
              return const Center(child: Text('Body'));
            },
          ),
        ),
      ),
    );

    // 1. Medicine Capsule toast (error tone uses crimson cap + close icon)
    CareSenseToast.show(
      savedCtx,
      'ClientException: Connection refused by server',
      isError: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final toastFinder = find.text(
      "Couldn't reach CareSense server. Please check your connection.",
    );
    expect(toastFinder, findsOneWidget);
    final center = tester.getCenter(toastFinder);
    expect(center.dy, greaterThan(740 / 2));
    expect(tester.takeException(), isNull);

    // Downward drag must NOT dismiss the Capsule toast.
    await tester.drag(toastFinder, const Offset(0, 150));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(toastFinder, findsOneWidget);

    // Swipe left dismisses Capsule toast immediately.
    await tester.drag(toastFinder, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(toastFinder, findsNothing);

    // Swipe right dismisses Capsule toast immediately + aboveFab sits higher.
    CareSenseToast.show(savedCtx, 'Health profile updated', aboveFab: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final fabToastY = tester.getCenter(find.text('Health profile updated')).dy;
    expect(fabToastY, lessThan(center.dy));
    await tester.drag(find.text('Health profile updated'), const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(find.text('Health profile updated'), findsNothing);

    // 2. Undo toast executes callback and dismisses immediately
    bool undone = false;
    CareSenseToast.showUndo(
      savedCtx,
      message: 'Marked Dolo 650 as taken',
      onUndo: () => undone = true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Marked Dolo 650 as taken'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(undone, isTrue);
    expect(find.text('Marked Dolo 650 as taken'), findsNothing);

    // Undo toast also dismisses on horizontal swipe (left).
    CareSenseToast.showUndo(
      savedCtx,
      message: 'Skipped Combiflam',
      onUndo: () {},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.drag(find.text('Skipped Combiflam'), const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(find.text('Skipped Combiflam'), findsNothing);

    // 3. Persistent top amber banner stays visible past 5s until action/dismiss
    bool fixed = false;
    CareSenseToast.showBanner(
      savedCtx,
      message: "Reminder couldn't be set",
      actionLabel: 'Fix',
      onAction: () => fixed = true,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    final bannerFinder = find.text("Reminder couldn't be set");
    expect(bannerFinder, findsOneWidget);
    expect(tester.getCenter(bannerFinder).dy, lessThan(740 / 2));
    await tester.tap(find.text('Fix'));
    await tester.pumpAndSettle();
    expect(fixed, isTrue);
    expect(bannerFinder, findsNothing);

    // Banner also dismisses on horizontal swipe (right).
    CareSenseToast.showBanner(
      savedCtx,
      message: 'Notifications paused',
      actionLabel: 'Enable',
      dismissOnAction: false,
      onAction: () => fixed = true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    // Tapping Enable with dismissOnAction=false keeps banner visible until resolved.
    fixed = false;
    await tester.tap(find.text('Enable'));
    await tester.pumpAndSettle();
    expect(fixed, isTrue);
    expect(find.text('Notifications paused'), findsOneWidget);
    await tester.drag(find.text('Notifications paused'), const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(find.text('Notifications paused'), findsNothing);

    // 4. Reduced motion renders capsule immediately with zero errors
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                savedCtx = ctx;
                return const Center(child: Text('ReducedBody'));
              },
            ),
          ),
        ),
      ),
    );
    CareSenseToast.show(savedCtx, 'Saved');
    await tester.pump();
    final barBox = tester.widget<Container>(
      find.ancestor(
        of: find.text('Saved'),
        matching: find.byType(Container),
      ).first,
    );
    final barDeco = barBox.decoration! as BoxDecoration;
    expect(barDeco.borderRadius, BorderRadius.circular(14));
    expect(barDeco.color, const Color(0xFF1E2028));
    dismissCareSenseToast();
    await tester.pump();

    CareSenseToast.show(savedCtx, '3 reminders set');
    await tester.pump();
    expect(find.text('3 reminders set'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
    dismissCareSenseToast();
    await tester.pumpAndSettle();
  });

  testWidgets(
      '6) CareSenseToast notification bar and Undo toast render solid white/light colors in ThemeData.light()',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(dismissCareSenseToast);
    addTearDown(dismissCareSenseBanner);

    late BuildContext savedCtx;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              savedCtx = ctx;
              return const Center(child: Text('LightBody'));
            },
          ),
        ),
      ),
    );

    // 1. Light Mode full-width rectangular notification bar (no gradient)
    CareSenseToast.show(savedCtx, 'Profile saved', aboveFab: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final toastText = tester.widget<Text>(find.text('Profile saved'));
    expect(toastText.style?.color, const Color(0xFF18221C));
    expect(toastText.style?.fontWeight, FontWeight.w500);

    final toastIcon = tester.widget<Icon>(find.byIcon(Icons.check_circle_rounded));
    expect(toastIcon.color, const Color(0xFF1F7A48));

    final toastContainer = tester.widget<Container>(
      find.ancestor(
        of: find.text('Profile saved'),
        matching: find.byType(Container),
      ).first,
    );
    final toastDeco = toastContainer.decoration! as BoxDecoration;
    expect(toastDeco.gradient, isNull);
    expect(toastDeco.color, const Color(0xFFFFFFFF));
    expect(toastDeco.borderRadius, BorderRadius.circular(14));
    expect((toastDeco.border! as Border).top.color, const Color(0xFFE2E0D6));

    final positionedToast = tester.widget<Positioned>(
      find.ancestor(
        of: find.text('Profile saved'),
        matching: find.byType(Positioned),
      ).last,
    );
    expect(positionedToast.bottom, 150.0);

    dismissCareSenseToast();
    await tester.pump();

    // 2. Light Mode 5s Undo Toast (with aboveFab spacing)
    CareSenseToast.showUndo(
      savedCtx,
      message: 'Marked Dolo 650 as taken',
      onUndo: () {},
      aboveFab: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final undoMsg = tester.widget<Text>(find.text('Marked Dolo 650 as taken'));
    expect(undoMsg.style?.color, const Color(0xFF18221C));
    expect(undoMsg.style?.fontWeight, FontWeight.w500);

    final undoBtnText = tester.widget<Text>(find.text('Undo'));
    expect(undoBtnText.style?.color, const Color(0xFF1F7A48));

    final undoContainers = tester
        .widgetList<Container>(
          find.ancestor(
            of: find.text('Marked Dolo 650 as taken'),
            matching: find.byType(Container),
          ),
        )
        .toList();
    final undoSurface = undoContainers
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .first;
    expect(undoSurface.color, const Color(0xFFFFFFFF));

    final undoBorder = undoContainers
        .map((c) => c.foregroundDecoration)
        .whereType<BoxDecoration>()
        .first;
    expect(
      (undoBorder.border! as Border).top.color,
      const Color(0xFFDFDDD2),
    );

    final positionedUndo = tester.widget<Positioned>(
      find.ancestor(
        of: find.text('Marked Dolo 650 as taken'),
        matching: find.byType(Positioned),
      ).last,
    );
    expect(positionedUndo.bottom, 150.0);
    expect(tester.takeException(), isNull);
    dismissCareSenseToast();
    await tester.pumpAndSettle();
  });
}
