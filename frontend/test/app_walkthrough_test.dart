import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/home_screen.dart';
import 'package:frontend/screens/profile_screen.dart';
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
    await tester.pumpAndSettle();

    expect(find.text('Home · 1/3'), findsOneWidget);
    expect(find.text('Your Daily Routine'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Home · 2/3'), findsOneWidget);
    expect(find.text('Skin Spot Check'), findsOneWidget);

    await tester.tap(find.text('Next'));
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
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 150));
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

    expect(find.byType(AppWalkthroughOverlay), findsOneWidget);
    expect(find.text('Home · 1/3'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Let any 120ms stability measurement retry finish before teardown.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));

    final uid = await WalkthroughService.currentUserId();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(WalkthroughService.enabledKey(uid)), isTrue);
    for (final tab in WalkthroughService.allTabKeys) {
      expect(prefs.getBool(WalkthroughService.seenKey(uid, tab)), isFalse);
    }
  });
}
