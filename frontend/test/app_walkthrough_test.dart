import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/home_screen.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/screens/prescription_screen.dart';
import 'package:frontend/screens/profile_screen.dart';
import 'package:frontend/screens/result_screen.dart';
import 'package:frontend/screens/screening_screen.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ProgressiveTourHarness extends StatefulWidget {
  final String userId;
  final bool mountTargetKeys;

  const _ProgressiveTourHarness({
    super.key,
    required this.userId,
    this.mountTargetKeys = true,
  });

  @override
  State<_ProgressiveTourHarness> createState() =>
      _ProgressiveTourHarnessState();
}

class _ProgressiveTourHarnessState extends State<_ProgressiveTourHarness> {
  int currentTab = 0;
  final List<int> tabHistory = [];

  final _home1 = GlobalKey();
  final _home2 = GlobalKey();
  final _home3 = GlobalKey();
  final _meds1 = GlobalKey();
  final _meds2 = GlobalKey();

  late final AppWalkthroughController controller;

  @override
  void initState() {
    super.initState();
    controller = AppWalkthroughController(
      contextProvider: () => context,
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  List<WalkthroughStep> _stepsFor(int tab) {
    if (tab == 0) {
      return [
        WalkthroughStep(
          targetKey: _home1,
          title: 'Your Daily Routine',
          description:
              'See due doses at a glance and mark them taken right from Home.',
        ),
        WalkthroughStep(
          targetKey: _home2,
          title: 'Skin Spot Check',
          description:
              'Snap or upload a skin spot for instant screening with a Grad-CAM focus map.',
        ),
        WalkthroughStep(
          targetKey: _home3,
          title: 'Health Profile',
          description:
              'Keep allergies and conditions updated so prescription alerts stay accurate.',
        ),
      ];
    }
    return [
      WalkthroughStep(
        targetKey: _meds1,
        title: 'Track Adherence',
        description:
            'Review your 7-day and 30-day progress and export reports anytime.',
      ),
      WalkthroughStep(
        targetKey: _meds2,
        title: 'Scan Prescriptions',
        description:
            'Upload a handwritten Rx to auto-extract medicines and set offline reminders.',
      ),
    ];
  }

  Future<bool> maybeStartCurrentTab() async {
    final tabKey = currentTab == 0 ? 'home' : 'meds';
    final tabLabel = currentTab == 0 ? 'Home' : 'Meds';
    final shouldShow =
        await WalkthroughPrefs.shouldShowForTab(widget.userId, tabKey);
    if (!shouldShow || !mounted) return false;
    await controller.startTabTour(
      userId: widget.userId,
      tabKey: tabKey,
      tabLabel: tabLabel,
      steps: _stepsFor(currentTab),
      enablePulse: false,
    );
    return true;
  }

  void switchTab(int index) {
    tabHistory.add(index);
    if (controller.isShowing) controller.dismiss();
    setState(() => currentTab = index);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              if (widget.mountTargetKeys && currentTab == 0) ...[
                Container(key: _home1, height: 80, color: Colors.green.shade100),
                const SizedBox(height: 16),
                Container(key: _home2, height: 80, color: Colors.green.shade200),
                const SizedBox(height: 16),
                Container(key: _home3, height: 70, color: Colors.green.shade300),
              ],
              if (widget.mountTargetKeys && currentTab == 1) ...[
                Container(key: _meds1, height: 90, color: Colors.blue.shade100),
                const Spacer(),
                Container(key: _meds2, height: 52, color: Colors.blue.shade200),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Widget _wrapInApp(
  Widget home, {
  ThemeMode themeMode = ThemeMode.light,
}) {
  return MaterialApp(
    themeMode: themeMode,
    theme: ThemeData.light(),
    darkTheme: ThemeData.dark(),
    home: home,
  );
}

Future<void> _pumpWalkthroughSettle(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 90));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('WalkthroughPrefs scopes enabled and seen flags per userId and tabKey',
      () async {
    expect(await WalkthroughPrefs.shouldShowForTab('user_a', 'home'), isFalse);
    expect(await WalkthroughPrefs.shouldShowForTab('user_b', 'home'), isFalse);

    await WalkthroughPrefs.enableForUser('user_a');
    expect(await WalkthroughPrefs.shouldShowForTab('user_a', 'home'), isTrue);
    expect(await WalkthroughPrefs.shouldShowForTab('user_a', 'meds'), isTrue);
    expect(await WalkthroughPrefs.shouldShowForTab('user_b', 'home'), isFalse);

    await WalkthroughPrefs.markTabSeen('user_a', 'home');
    expect(await WalkthroughPrefs.shouldShowForTab('user_a', 'home'), isFalse);
    expect(await WalkthroughPrefs.shouldShowForTab('user_a', 'meds'), isTrue);

    await WalkthroughPrefs.enableForUser('user_b');
    expect(await WalkthroughPrefs.shouldShowForTab('user_b', 'home'), isTrue);

    await WalkthroughPrefs.resetForReplay('user_a');
    for (final tab in WalkthroughPrefs.allTabKeys) {
      expect(await WalkthroughPrefs.shouldShowForTab('user_a', tab), isTrue);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('walkthrough_enabled_user_a'), isTrue);
    expect(prefs.getBool('walkthrough_seen_user_a_home'), isFalse);
    expect(prefs.getBool('walkthrough_seen_user_a_meds'), isFalse);
    expect(prefs.getBool('walkthrough_seen_user_a_chat'), isFalse);
    expect(prefs.getBool('walkthrough_seen_user_a_profile'), isFalse);
  });

  testWidgets(
      'Completing Home tour does not switch tabs; visiting Meds triggers once and not a second time',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await WalkthroughPrefs.enableForUser('u1');
    final harnessKey = GlobalKey<_ProgressiveTourHarnessState>();
    await tester.pumpWidget(
      _wrapInApp(_ProgressiveTourHarness(key: harnessKey, userId: 'u1')),
    );
    await tester.pumpAndSettle();

    expect(await harnessKey.currentState!.maybeStartCurrentTab(), isTrue);
    await _pumpWalkthroughSettle(tester);
    await tester.pumpAndSettle();

    expect(find.text('Home · 1/3'), findsOneWidget);
    expect(find.text('Your Daily Routine'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await _pumpWalkthroughSettle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Home · 2/3'), findsOneWidget);
    expect(find.text('Skin Spot Check'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await _pumpWalkthroughSettle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Home · 3/3'), findsOneWidget);
    expect(find.text('Health Profile'), findsOneWidget);
    expect(find.text('Got it'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();

    // Must remain on Home (no forced tab switching).
    expect(find.byType(AppWalkthroughOverlay), findsNothing);
    expect(harnessKey.currentState!.currentTab, 0);
    expect(harnessKey.currentState!.tabHistory, isEmpty);
    expect(await WalkthroughPrefs.shouldShowForTab('u1', 'home'), isFalse);
    expect(await WalkthroughPrefs.shouldShowForTab('u1', 'meds'), isTrue);

    // Navigating to Meds manually triggers Meds mini-tour once.
    harnessKey.currentState!.switchTab(1);
    await tester.pumpAndSettle();
    expect(await harnessKey.currentState!.maybeStartCurrentTab(), isTrue);
    await _pumpWalkthroughSettle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Meds · 1/2'), findsOneWidget);
    expect(find.text('Track Adherence'), findsOneWidget);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.byType(AppWalkthroughOverlay), findsNothing);
    expect(await WalkthroughPrefs.shouldShowForTab('u1', 'meds'), isFalse);

    // Revisiting Meds must NOT trigger it a second time.
    harnessKey.currentState!.switchTab(0);
    await tester.pumpAndSettle();
    harnessKey.currentState!.switchTab(1);
    await tester.pumpAndSettle();
    expect(await harnessKey.currentState!.maybeStartCurrentTab(), isFalse);
    expect(find.byType(AppWalkthroughOverlay), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Replaying from ProfileScreen resets user flags and invokes replay callback',
      (tester) async {
    await WalkthroughPrefs.enableForUser('u_replay');
    for (final tab in WalkthroughPrefs.allTabKeys) {
      await WalkthroughPrefs.markTabSeen('u_replay', tab);
    }

    bool replayed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          displayNameOverride: 'Arijeet',
          emailOverride: 'a@example.com',
          onStartWalkthrough: () async {
            await WalkthroughPrefs.resetForReplay('u_replay');
            replayed = true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('App Walkthrough'));
    await tester.tap(find.text('App Walkthrough'));
    await tester.pumpAndSettle();

    expect(replayed, isTrue);
    for (final tab in WalkthroughPrefs.allTabKeys) {
      expect(await WalkthroughPrefs.shouldShowForTab('u_replay', tab), isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Unmounted target key centers dark obsidian tooltip cleanly without crashing',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await WalkthroughPrefs.enableForUser('u_dark');
    final harnessKey = GlobalKey<_ProgressiveTourHarnessState>();
    await tester.pumpWidget(
      _wrapInApp(
        _ProgressiveTourHarness(
          key: harnessKey,
          userId: 'u_dark',
          mountTargetKeys: false,
        ),
        themeMode: ThemeMode.dark,
      ),
    );
    await tester.pumpAndSettle();

    await harnessKey.currentState!.maybeStartCurrentTab();
    await _pumpWalkthroughSettle(tester);
    await tester.pumpAndSettle();

    expect(find.text('Home · 1/3'), findsOneWidget);
    expect(find.text('Your Daily Routine'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
  });

  test('SpotlightArrowPainter renders twisted dotted arrows without NaN errors',
      () {
    final cases = <({Rect? cutout, Rect? card, double twist, double progress})>[
      (
        cutout: const Rect.fromLTWH(24, 90, 312, 88),
        card: const Rect.fromLTWH(18, 230, 324, 178),
        twist: 1.0,
        progress: 1.0,
      ),
      (
        cutout: const Rect.fromLTWH(24, 520, 312, 88),
        card: const Rect.fromLTWH(18, 290, 324, 178),
        twist: -1.0,
        progress: 0.92,
      ),
      (
        cutout: const Rect.fromLTWH(24, 200, 120, 48),
        card: const Rect.fromLTWH(18, 260, 324, 178),
        twist: 1.0,
        progress: 0.5,
      ),
      (cutout: null, card: null, twist: 1.0, progress: 0.0),
    ];

    for (final c in cases) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final painter = SpotlightArrowPainter(
        veilColor: const Color(0xC70E1210),
        sageColor: const Color(0xFF8BB89F),
        cutoutRect: c.cutout,
        cardRect: c.card,
        borderRadius: 20,
        pulseProgress: 0.6,
        arrowProgress: c.progress,
        twistDirection: c.twist,
      );
      expect(
        () => painter.paint(canvas, const Size(360, 800)),
        returnsNormally,
      );
      recorder.endRecording().dispose();
    }

    // Verify twisted path metrics are finite and non-empty.
    final path = SpotlightArrowPainter.buildTwistedArrowPath(
      const Offset(180, 230),
      const Offset(180, 170),
      twistDirection: 1.0,
    );
    final metrics = path.computeMetrics().toList();
    expect(metrics, isNotEmpty);
    expect(metrics.first.length.isFinite, isTrue);
    expect(metrics.first.length, greaterThan(40.0));

    // Verify degenerate zero-length gap does not throw or yield NaN.
    final shortPath = SpotlightArrowPainter.buildTwistedArrowPath(
      const Offset(100, 100),
      const Offset(100, 102),
    );
    expect(shortPath.computeMetrics(), isEmpty);
  });

  test('WalkthroughService.currentUserId resolves savedEmail then local',
      () async {
    expect(await WalkthroughService.currentUserId(), 'local');

    SharedPreferences.setMockInitialValues({'user_email': 'alice@example.com'});
    expect(await WalkthroughService.currentUserId(), 'alice@example.com');
  });

  testWidgets(
      'HomeScreen stays quiet when un-enabled, and Profile App Walkthrough replay jumps to Home and shows Home · 1/3',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    // Default existing user without walkthrough_enabled flag: quiet on launch.
    expect(find.byType(AppWalkthroughOverlay), findsNothing);
    expect(tester.takeException(), isNull);

    // Navigate to Profile (4th slot in bottom dock).
    final size = tester.getSize(find.byType(Scaffold).first);
    await tester.tapAt(Offset(size.width * 0.85, size.height - 40));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    await tester.ensureVisible(find.text('App Walkthrough'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('App Walkthrough'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await _pumpWalkthroughSettle(tester);

    expect(find.byType(AppWalkthroughOverlay), findsOneWidget);
    expect(find.text('Home · 1/3'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final uid = await WalkthroughService.currentUserId();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(WalkthroughService.enabledKey(uid)), isTrue);
    for (final tab in WalkthroughService.allTabKeys) {
      expect(prefs.getBool(WalkthroughService.seenKey(uid, tab)), isFalse);
    }
  });

  testWidgets(
      'Dynamic Meds walkthrough targets centered Add Prescription with 0 meds, skips schedule, and shows Adherence Report on 2/2',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    await WalkthroughService.enableForUser('u_empty');

    final emptyAddKey = GlobalKey();
    final populatedAddKey = GlobalKey();
    final scheduleKey = GlobalKey();
    final adherenceKey = GlobalKey();
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return MedsCalendarScreen(
              adherenceCardKey: adherenceKey,
              medsEmptyAddPrescriptionKey: emptyAddKey,
              medsPopulatedAddPrescriptionKey: populatedAddKey,
              scheduleCardKey: scheduleKey,
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    await controller.startTabTour(
      userId: 'u_empty',
      tabKey: 'meds',
      tabLabel: 'Meds',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          candidateKeys: [populatedAddKey, emptyAddKey],
          title: 'Add Prescription',
          description: 'Upload your first prescription.',
        ),
        WalkthroughStep(
          targetKey: scheduleKey,
          isAvailable: () => WalkthroughStep.isKeyMountedWithSize(scheduleKey),
          title: 'Schedule & Dose Logging',
          description: 'Tap a dose to mark status.',
        ),
        WalkthroughStep(
          targetKey: adherenceKey,
          isAvailable: () => WalkthroughStep.isKeyMountedWithSize(adherenceKey),
          title: 'Adherence Report',
          description:
              'Track your taken, skipped, and missed doses over time, and review your adherence trends anytime.',
          borderRadius: 18,
        ),
      ],
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // Conditional schedule step skipped cleanly -> 2 steps total (1/2 -> 2/2).
    expect(find.text('Meds · 1/2'), findsOneWidget);
    final overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final emptyBox =
        emptyAddKey.currentContext!.findRenderObject()! as RenderBox;
    final emptyRect = emptyBox.localToGlobal(Offset.zero) & emptyBox.size;
    expect(overlay.targetRect, isNotNull);
    expect((overlay.targetRect!.center.dy - emptyRect.center.dy).abs(), lessThan(4));
    expect(populatedAddKey.currentContext, isNull);

    // Advance to step 2/2 -> Adherence Report targeting adherenceKey.
    await tester.tap(find.text('Next'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Meds · 2/2'), findsOneWidget);
    expect(find.text('Adherence Report'), findsOneWidget);
    expect(find.text('Got it'), findsOneWidget);
    final step2Overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final adherenceBox =
        adherenceKey.currentContext!.findRenderObject()! as RenderBox;
    final adherenceRect =
        adherenceBox.localToGlobal(Offset.zero) & adherenceBox.size;
    expect(step2Overlay.targetRect, isNotNull);
    expect(
      (step2Overlay.targetRect!.center.dy - adherenceRect.center.dy).abs(),
      lessThan(4),
    );
    // Tooltip must sit cleanly below the Adherence card.
    final tooltipRect = tester.getRect(find.text('Adherence Report'));
    expect(tooltipRect.top, greaterThan(adherenceRect.bottom));
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  testWidgets(
      'Dynamic Meds walkthrough has 3 steps with >=1 meds (Add Prescription -> Schedule -> Adherence Report)',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final today = DateTime(2026, 12, 28);
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        {
          'id': 'med-wk-1',
          'name': 'Paracetamol',
          'dosage': '500 mg',
          'schedule_type': 'daily',
          'slot_doses': {'morning': '1'},
          'meal_timing': 'after_meal',
          'duration_days': 5,
          'start_date': '2026-12-28',
        },
      ]),
    });
    await WalkthroughService.enableForUser('u_pop');

    final emptyAddKey = GlobalKey();
    final populatedAddKey = GlobalKey();
    final scheduleKey = GlobalKey();
    final adherenceKey = GlobalKey();
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return MedsCalendarScreen(
              nowOverride: today,
              adherenceCardKey: adherenceKey,
              medsEmptyAddPrescriptionKey: emptyAddKey,
              medsPopulatedAddPrescriptionKey: populatedAddKey,
              scheduleCardKey: scheduleKey,
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    await controller.startTabTour(
      userId: 'u_pop',
      tabKey: 'meds',
      tabLabel: 'Meds',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          candidateKeys: [populatedAddKey, emptyAddKey],
          title: 'Add Prescription',
          description: 'Add another prescription anytime.',
        ),
        WalkthroughStep(
          targetKey: scheduleKey,
          isAvailable: () => WalkthroughStep.isKeyMountedWithSize(scheduleKey),
          title: 'Schedule & Dose Logging',
          description: 'Tap a dose to mark status.',
        ),
        WalkthroughStep(
          targetKey: adherenceKey,
          isAvailable: () => WalkthroughStep.isKeyMountedWithSize(adherenceKey),
          title: 'Adherence Report',
          description:
              'Track your taken, skipped, and missed doses over time, and review your adherence trends anytime.',
          borderRadius: 18,
        ),
      ],
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('Meds · 1/3'), findsOneWidget);
    final overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final fabBox =
        populatedAddKey.currentContext!.findRenderObject()! as RenderBox;
    final fabRect = fabBox.localToGlobal(Offset.zero) & fabBox.size;
    expect(overlay.targetRect, isNotNull);
    expect((overlay.targetRect!.center.dy - fabRect.center.dy).abs(), lessThan(4));
    expect(emptyAddKey.currentContext, isNull);

    // Advance to step 2/3 -> Back button appears and Schedule card is targeted.
    await tester.tap(find.text('Next'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Meds · 2/3'), findsOneWidget);
    expect(find.text('Schedule & Dose Logging'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);
    final step2Overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(step2Overlay.targetRect, isNotNull);
    // Must target ONLY the single first medication card (not the full timeline).
    expect(step2Overlay.targetRect!.height, lessThan(220));

    // Advance to step 3/3 -> Adherence Report targeting adherenceKey.
    await tester.tap(find.text('Next'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Meds · 3/3'), findsOneWidget);
    expect(find.text('Adherence Report'), findsOneWidget);
    expect(find.text('Got it'), findsOneWidget);
    final step3Overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final adherenceBox =
        adherenceKey.currentContext!.findRenderObject()! as RenderBox;
    final adherenceRect =
        adherenceBox.localToGlobal(Offset.zero) & adherenceBox.size;
    expect(step3Overlay.targetRect, isNotNull);
    expect(
      (step3Overlay.targetRect!.center.dy - adherenceRect.center.dy).abs(),
      lessThan(4),
    );
    final tooltipRect = tester.getRect(find.text('Adherence Report'));
    expect(tooltipRect.top, greaterThan(adherenceRect.bottom));

    // Back returns to step 2/3.
    await tester.tap(find.text('Back'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Meds · 2/3'), findsOneWidget);
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  testWidgets(
      'Per-page contextual walkthroughs trigger once per user on Screening, Prescription, and Result screens',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    await WalkthroughService.enableForUser('local');

    // ScreeningScreen contextual tour
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: const ScreeningScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await _pumpWalkthroughSettle(tester);
    expect(find.text('Spot Check · 1/3'), findsOneWidget);
    expect(find.text('Capture Spot Photo'), findsOneWidget);
    await tester.tap(find.text('Skip'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(await WalkthroughService.shouldShowForTab('screening', userId: 'local'), isFalse);

    // PrescriptionScreen contextual tour
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.light,
        home: const PrescriptionScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await _pumpWalkthroughSettle(tester);
    expect(find.text('Scan Rx · 1/2'), findsOneWidget);
    expect(find.text('Scan a Prescription'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await _pumpWalkthroughSettle(tester);
    expect(find.text('Scan Rx · 2/2'), findsOneWidget);
    expect(find.text('Review or Add Manually'), findsOneWidget);
    await tester.tap(find.text('Skip'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(await WalkthroughService.shouldShowForTab('prescription', userId: 'local'), isFalse);

    // ResultScreen contextual tour (skips Grad-CAM step cleanly when no heatmap)
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.dark,
        home: const ResultScreen(
          prediction: 'nv',
          confidence: 0.9,
          riskTier: 'Low/Moderate',
          message: 'Screening summary',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await _pumpWalkthroughSettle(tester);
    expect(find.text('Result · 1/2'), findsOneWidget);
    expect(find.text('Confidence & Risk Summary'), findsOneWidget);
    await tester.tap(find.text('Skip'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(await WalkthroughService.shouldShowForTab('result', userId: 'local'), isFalse);

    // resetForReplay resets all 7 keys (4 main tabs + 3 contextual pages).
    await WalkthroughService.resetForReplay('local');
    for (final key in WalkthroughService.allTabKeys) {
      expect(await WalkthroughService.shouldShowForTab(key, userId: 'local'), isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Bottom-right Add Prescription FAB inside horizontal PageView never triggers leftward auto-scroll or X shift',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pageController = PageController(initialPage: 1);
    addTearDown(pageController.dispose);
    final fabKey = GlobalKey();
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return PageView(
              controller: pageController,
              children: [
                const Scaffold(body: Center(child: Text('Home'))),
                Scaffold(
                  floatingActionButton: FloatingActionButton.extended(
                    key: fabKey,
                    onPressed: () {},
                    label: const Text('Add Prescription'),
                  ),
                  body: const Center(child: Text('Meds')),
                ),
                const Scaffold(body: Center(child: Text('Chat'))),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(pageController.page, 1.0);

    await controller.startTabTour(
      userId: 'u_pv',
      tabKey: 'meds',
      tabLabel: 'Meds',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          targetKey: fabKey,
          title: 'Add Prescription',
          description: 'Upload a prescription photo.',
        ),
      ],
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 90));
    }

    // Horizontal PageView must NOT have scrolled left!
    expect(pageController.page, 1.0);
    final overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final fabBox = fabKey.currentContext!.findRenderObject()! as RenderBox;
    final fabRect = fabBox.localToGlobal(Offset.zero) & fabBox.size;
    expect(overlay.targetRect, isNotNull);
    expect((overlay.targetRect!.left - fabRect.left).abs(), lessThan(1.0));
    expect((overlay.targetRect!.top - fabRect.top).abs(), lessThan(1.0));
    expect((overlay.targetRect!.width - fabRect.width).abs(), lessThan(1.0));
    expect((overlay.targetRect!.height - fabRect.height).abs(), lessThan(1.0));
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  testWidgets(
      'Walkthrough hides initial center fallback while resolving and never resets targetRect to null on Next/Back',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final key1 = GlobalKey();
    final key2 = GlobalKey();
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return Scaffold(
              body: Column(
                children: [
                  const SizedBox(height: 60),
                  Container(key: key1, height: 60, width: 200, color: Colors.green),
                  const Spacer(),
                  Container(key: key2, height: 60, width: 200, color: Colors.blue),
                  const SizedBox(height: 120),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await controller.startTabTour(
      userId: 'u_no_flash',
      tabKey: 'home',
      tabLabel: 'Home',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          targetKey: key1,
          title: 'First Target',
          description: 'Top target description.',
        ),
        WalkthroughStep(
          targetKey: key2,
          title: 'Second Target',
          description: 'Bottom target description.',
        ),
      ],
    );

    // Frame 1 immediately after startTabTour: resolving -> hidden, NO center tooltip.
    await tester.pump();
    final initialOverlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(initialOverlay.isResolvingTarget, isTrue);
    expect(initialOverlay.targetRect, isNull);
    expect(find.text('First Target'), findsNothing);
    final initialOpacity = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(AppWalkthroughOverlay),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(initialOpacity.opacity, 0.0);

    // Settle measurement + fade-in.
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final settledOverlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(settledOverlay.isResolvingTarget, isFalse);
    expect(settledOverlay.targetRect, isNotNull);
    expect(find.text('First Target'), findsOneWidget);
    final settledOpacity = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(AppWalkthroughOverlay),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(settledOpacity.opacity, 1.0);

    // Tap Next: targetRect must NEVER drop to null while Step 2 resolves!
    await tester.tap(find.text('Next'));
    await tester.pump();
    final midTransitionOverlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(midTransitionOverlay.targetRect, isNotNull);

    // Pump mid-glide and verify completion on Step 2.
    await tester.pump(const Duration(milliseconds: 120));
    final duringGlide = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(duringGlide.targetRect, isNotNull);

    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Second Target'), findsOneWidget);
    final step2Overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    expect(step2Overlay.targetRect, isNotNull);
    final key2Box = key2.currentContext!.findRenderObject()! as RenderBox;
    final key2Rect = key2Box.localToGlobal(Offset.zero) & key2Box.size;
    expect((step2Overlay.targetRect!.center.dy - key2Rect.center.dy).abs(), lessThan(4));

    // Tap Back: targetRect stays non-null throughout return transition.
    await tester.tap(find.text('Back'));
    await tester.pump();
    expect(
      tester.widget<AppWalkthroughOverlay>(find.byType(AppWalkthroughOverlay)).targetRect,
      isNotNull,
    );
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('First Target'), findsOneWidget);
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  testWidgets(
      'Meds Adherence Report prepareStep scrolls back to top below sticky header before measuring',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final today = DateTime(2026, 12, 28);
    SharedPreferences.setMockInitialValues({
      UserStorage.key('saved_medications'): jsonEncode([
        for (int i = 0; i < 6; i++)
          {
            'id': 'med-scroll-$i',
            'name': 'Medicine $i',
            'dosage': '500 mg',
            'schedule_type': 'daily',
            'slot_doses': {'morning': '1', 'night': '1'},
            'meal_timing': 'after_meal',
            'duration_days': 5,
            'start_date': '2026-12-28',
          },
      ]),
    });

    final adherenceKey = GlobalKey();
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    late AppWalkthroughController controller;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            controller = AppWalkthroughController(contextProvider: () => ctx);
            return MedsCalendarScreen(
              nowOverride: today,
              adherenceCardKey: adherenceKey,
              scrollController: scrollController,
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    // Scroll down so the Adherence card hides partially behind the sticky header.
    scrollController.jumpTo(260);
    await tester.pumpAndSettle();
    expect(scrollController.offset, greaterThan(200));

    await controller.startTabTour(
      userId: 'u_scroll',
      tabKey: 'meds',
      tabLabel: 'Meds',
      enablePulse: false,
      steps: [
        WalkthroughStep(
          targetKey: adherenceKey,
          prepareStep: () async {
            if (!scrollController.hasClients || scrollController.offset <= 0.5) {
              return;
            }
            await scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
            );
          },
          title: 'Adherence Report',
          description:
              'Track your taken, skipped, and missed doses over time, and review your adherence trends anytime.',
          borderRadius: 18,
        ),
      ],
    );
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(scrollController.offset, lessThanOrEqualTo(1.0));
    final overlay = tester.widget<AppWalkthroughOverlay>(
      find.byType(AppWalkthroughOverlay),
    );
    final adherenceBox =
        adherenceKey.currentContext!.findRenderObject()! as RenderBox;
    final adherenceRect =
        adherenceBox.localToGlobal(Offset.zero) & adherenceBox.size;
    expect(overlay.targetRect, isNotNull);
    expect(
      (overlay.targetRect!.top - adherenceRect.top).abs(),
      lessThan(2.0),
    );
    expect(
      (overlay.targetRect!.height - adherenceRect.height).abs(),
      lessThan(2.0),
    );
    // Adherence card must sit fully below the header (never clipped behind week strip).
    expect(adherenceRect.top, greaterThan(150));
    expect(tester.takeException(), isNull);
    controller.dispose();
  });
}
