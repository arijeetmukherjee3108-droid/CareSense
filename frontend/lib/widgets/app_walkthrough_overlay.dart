import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Centralized user identity + SharedPreferences persistence for CareSense's
/// progressive per-user, per-tab walkthrough (`home`, `meds`, `chat`, `profile`)
/// and dedicated per-page contextual tours (`screening`, `prescription`, `result`).
class WalkthroughService {
  static const List<String> allTabKeys = [
    'home',
    'meds',
    'chat',
    'profile',
    'screening',
    'prescription',
    'result',
  ];
  static const List<String> _savedEmailKeys = [
    'user_email',
    'saved_email',
    'email',
  ];

  static String _sanitizeUserId(String userId) {
    final trimmed = userId.trim();
    return trimmed.isEmpty ? 'local' : trimmed;
  }

  /// Resolves the active user identifier identically across signup, shell launch,
  /// tab switches, and Profile replay:
  /// `FirebaseAuth.currentUser?.uid ?? savedEmail ?? 'local'`.
  static Future<String> currentUserId() async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid.trim();
      if (uid != null && uid.isNotEmpty) {
        return uid;
      }
    } catch (_) {
      // Firebase may be uninitialized in headless tests or early startup.
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in _savedEmailKeys) {
        final email = prefs.getString(key)?.trim();
        if (email != null && email.isNotEmpty) {
          return email;
        }
      }
    } catch (_) {}

    return 'local';
  }

  static String enabledKey(String userId) =>
      'walkthrough_enabled_${_sanitizeUserId(userId)}';

  static String seenKey(String userId, String tabKey) =>
      'walkthrough_seen_${_sanitizeUserId(userId)}_$tabKey';

  /// Marks [userId] (or [currentUserId]) eligible for progressive coach marks.
  static Future<void> enableForUser([String? userId]) async {
    try {
      final resolved = userId ?? await currentUserId();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(enabledKey(resolved), true);
    } catch (_) {}
  }

  /// Returns `true` only when walkthrough is enabled for [userId] and [tabKey]
  /// has not yet been completed or skipped.
  static Future<bool> shouldShowForTab(String tabKey, {String? userId}) async {
    try {
      final resolved = userId ?? await currentUserId();
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool(enabledKey(resolved)) ?? false;
      if (!enabled) return false;
      final seen = prefs.getBool(seenKey(resolved, tabKey)) ?? false;
      return !seen;
    } catch (_) {
      return false;
    }
  }

  /// Persists that [userId] (or [currentUserId]) has finished or skipped [tabKey].
  static Future<void> markTabSeen(String tabKey, {String? userId}) async {
    try {
      final resolved = userId ?? await currentUserId();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(seenKey(resolved, tabKey), true);
    } catch (_) {}
  }

  /// Unconditionally clears all 4 per-tab seen flags and enables the
  /// walkthrough for [userId] (or [currentUserId]).
  static Future<void> resetForReplay([String? userId]) async {
    try {
      final resolved = userId ?? await currentUserId();
      final prefs = await SharedPreferences.getInstance();
      for (final tab in allTabKeys) {
        await prefs.setBool(seenKey(resolved, tab), false);
      }
      await prefs.setBool(enabledKey(resolved), true);
    } catch (_) {}
  }
}

/// Backward-compatible alias delegating to [WalkthroughService].
class WalkthroughPrefs {
  static const List<String> allTabKeys = WalkthroughService.allTabKeys;

  static String enabledKey(String userId) =>
      WalkthroughService.enabledKey(userId);

  static String seenKey(String userId, String tabKey) =>
      WalkthroughService.seenKey(userId, tabKey);

  static Future<void> enableForUser(String userId) =>
      WalkthroughService.enableForUser(userId);

  static Future<bool> shouldShowForTab(String userId, String tabKey) =>
      WalkthroughService.shouldShowForTab(tabKey, userId: userId);

  static Future<void> markTabSeen(String userId, String tabKey) =>
      WalkthroughService.markTabSeen(tabKey, userId: userId);

  static Future<void> resetForReplay(String userId) =>
      WalkthroughService.resetForReplay(userId);
}

/// Immutable definition of one spotlight step inside a walkthrough tour.
///
/// Supports either a static [targetKey], a priority list of [candidateKeys]
/// (first mounted `RenderBox` with non-zero size wins), or a dynamic
/// [resolveKey] callback evaluated right when the step becomes active.
/// Set [isAvailable] to skip conditional steps cleanly when absent.
/// Set [prepareStep] to run any smooth scroll before target measurement.
class WalkthroughStep {
  final GlobalKey? targetKey;
  final List<GlobalKey>? candidateKeys;
  final GlobalKey? Function()? resolveKey;
  final bool Function()? isAvailable;
  final Future<void> Function()? prepareStep;
  final String title;
  final String description;
  final double borderRadius;

  const WalkthroughStep({
    this.targetKey,
    this.candidateKeys,
    this.resolveKey,
    this.isAvailable,
    this.prepareStep,
    required this.title,
    required this.description,
    this.borderRadius = 18.0,
  });

  /// Returns `true` if [key] points to a mounted [RenderBox] with non-zero size.
  static bool isKeyMountedWithSize(GlobalKey? key) {
    if (key == null) return false;
    final ctx = key.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    try {
      final obj = ctx.findRenderObject();
      return obj is RenderBox &&
          obj.hasSize &&
          obj.size.width > 0 &&
          obj.size.height > 0;
    } catch (_) {
      return false;
    }
  }

  /// Resolves the live target key for this step right before measurement.
  GlobalKey? resolveMountedKey() {
    if (resolveKey != null) {
      final resolved = resolveKey!();
      if (isKeyMountedWithSize(resolved)) return resolved;
    }
    if (candidateKeys != null) {
      for (final candidate in candidateKeys!) {
        if (isKeyMountedWithSize(candidate)) return candidate;
      }
    }
    if (isKeyMountedWithSize(targetKey)) return targetKey;
    return targetKey ?? candidateKeys?.firstOrNull;
  }
}

/// Zero-dependency per-tab progressive coach-mark controller backed by [OverlayEntry].
class AppWalkthroughController {
  final BuildContext Function() contextProvider;
  final VoidCallback? onTourClosed;

  final GlobalKey _overlayRootKey = GlobalKey();
  OverlayEntry? _entry;
  String? _activeUserId;
  String? _activeTabKey;
  String _activeTabLabel = 'Home';
  List<WalkthroughStep> _steps = const [];
  int _currentIndex = 0;
  Rect? _targetRect;
  bool _isResolvingTarget = false;
  bool _enablePulse = true;
  bool _disposed = false;
  int _measureGeneration = 0;

  final ValueNotifier<_WalkthroughState> _stateNotifier = ValueNotifier(
    const _WalkthroughState(
      tabLabel: 'Home',
      stepIndex: 0,
      targetRect: null,
      isResolvingTarget: false,
      generation: 0,
    ),
  );

  static bool _hasTargetKey(WalkthroughStep step) {
    return step.resolveKey != null ||
        step.targetKey != null ||
        (step.candidateKeys != null && step.candidateKeys!.isNotEmpty);
  }

  AppWalkthroughController({
    required this.contextProvider,
    this.onTourClosed,
  });

  bool get isShowing => _entry != null;
  String? get activeTabKey => _activeTabKey;
  int get currentStepIndex => _currentIndex;

  /// Launches a mini-tour scoped to one tab/page without switching tabs.
  Future<void> startTabTour({
    required String userId,
    required String tabKey,
    required String tabLabel,
    required List<WalkthroughStep> steps,
    bool enablePulse = true,
  }) async {
    if (_disposed || steps.isEmpty) return;
    final ctx = contextProvider();
    if (!ctx.mounted) return;

    // Filter out conditional steps whose predicate evaluates to false.
    final activeSteps = steps.where((s) {
      try {
        return s.isAvailable?.call() ?? true;
      } catch (_) {
        return false;
      }
    }).toList();
    if (activeSteps.isEmpty) {
      await WalkthroughPrefs.markTabSeen(userId, tabKey);
      return;
    }

    OverlayState? overlay;
    try {
      overlay = Overlay.maybeOf(ctx, rootOverlay: true);
    } catch (_) {
      return;
    }
    if (overlay == null) return;

    // Close any prior tour cleanly before starting another tab's tour.
    if (_entry != null) {
      dismiss();
    }

    _activeUserId = userId;
    _activeTabKey = tabKey;
    _activeTabLabel = tabLabel;
    _steps = activeSteps;
    _currentIndex = 0;
    _targetRect = null;
    _isResolvingTarget = _hasTargetKey(activeSteps[0]);
    _enablePulse = enablePulse;

    // Reset notifier state BEFORE inserting so frame 1 never displays stale
    // copy or cutout coordinates from a previous tab's mini-tour.
    final startGen = ++_measureGeneration;
    _stateNotifier.value = _WalkthroughState(
      tabLabel: tabLabel,
      stepIndex: 0,
      targetRect: null,
      isResolvingTarget: _isResolvingTarget,
      generation: startGen,
    );

    _entry = OverlayEntry(
      builder: (_) => ValueListenableBuilder<_WalkthroughState>(
        valueListenable: _stateNotifier,
        builder: (overlayCtx, state, _) {
          final currentSteps = _steps;
          if (currentSteps.isEmpty) return const SizedBox.shrink();
          final safeIdx = state.stepIndex.clamp(0, currentSteps.length - 1);
          return AppWalkthroughOverlay(
            key: _overlayRootKey,
            tabLabel: state.tabLabel,
            step: currentSteps[safeIdx],
            stepIndex: safeIdx,
            totalSteps: currentSteps.length,
            targetRect: state.targetRect,
            isResolvingTarget: state.isResolvingTarget,
            stepGeneration: state.generation,
            enablePulse: _enablePulse,
            onBack: safeIdx > 0 ? back : null,
            onNext: next,
            onSkip: skip,
          );
        },
      ),
    );
    overlay.insert(_entry!);

    unawaited(_goToStep(0));
  }

  /// Moves backward one step inside the active tour when possible.
  Future<void> back() async {
    if (_disposed || !isShowing || _currentIndex <= 0) return;
    HapticFeedback.selectionClick();
    await _goToStep(_currentIndex - 1);
  }

  /// Advances to the next step inside the active tab tour, or completes and
  /// marks only the current tab seen.
  Future<void> next() async {
    if (_disposed || !isShowing) return;
    HapticFeedback.selectionClick();
    if (_currentIndex >= _steps.length - 1) {
      await _completeAndClose();
      return;
    }
    await _goToStep(_currentIndex + 1);
  }

  /// Skips the active tab tour and marks only the current tab seen.
  Future<void> skip() async {
    if (_disposed || !isShowing) return;
    HapticFeedback.selectionClick();
    await _completeAndClose();
  }

  /// Dismisses the overlay without altering seen state (e.g., if the user
  /// navigates away programmatically).
  void dismiss() {
    _measureGeneration++;
    _activeUserId = null;
    _activeTabKey = null;
    _removeOverlay();
  }

  RenderBox? _resolveOverlayBox() {
    final ctx = _overlayRootKey.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    try {
      final obj = ctx.findRenderObject();
      return obj is RenderBox && obj.hasSize ? obj : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _goToStep(int index) async {
    final generation = ++_measureGeneration;
    _currentIndex = index;
    final step = _steps[_currentIndex];
    final hasKey = _hasTargetKey(step);

    if (_targetRect == null) {
      // Initial open: keep overlay hidden while resolving target (no center flash).
      _isResolvingTarget = hasKey;
      _stateNotifier.value = _WalkthroughState(
        tabLabel: _activeTabLabel,
        stepIndex: _currentIndex,
        targetRect: null,
        isResolvingTarget: _isResolvingTarget,
        generation: generation,
      );
    } else {
      // Moving Step A -> Step B: keep previous rect & step visible while resolving
      // so the spotlight and tooltip glide directly to Step B with zero center jump.
      _isResolvingTarget = hasKey;
    }

    // Never measure synchronously on frame 1 — wait for layout first.
    await _waitNextFrame();
    if (_disposed || generation != _measureGeneration || !isShowing) return;

    // Optional step preparation (e.g., scrolling a list cleanly below sticky headers)
    // while keeping the prior rect or hidden resolving state intact.
    if (step.prepareStep != null) {
      try {
        await step.prepareStep!();
      } catch (_) {}
      if (_disposed || generation != _measureGeneration || !isShowing) return;
      await _waitNextFrame();
      if (_disposed || generation != _measureGeneration || !isShowing) return;
    }

    final rect = hasKey
        ? await _ensureVisibleAndMeasure(step, generation)
        : null;
    if (_disposed || generation != _measureGeneration || !isShowing) return;

    _targetRect = rect;
    _isResolvingTarget = false;
    _stateNotifier.value = _WalkthroughState(
      tabLabel: _activeTabLabel,
      stepIndex: _currentIndex,
      targetRect: _targetRect,
      isResolvingTarget: false,
      generation: generation,
    );
  }

  Future<void> _waitNextFrame() {
    final completer = Completer<void>();
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!completer.isCompleted) completer.complete();
    });
    binding.scheduleFrame();
    return completer.future;
  }

  Future<Rect?> _measureKeyOnce(GlobalKey key, int generation) async {
    final ctx = key.currentContext;
    if (ctx == null || !ctx.mounted) return null;

    final overlayBox = _resolveOverlayBox();

    try {
      final scrollable = Scrollable.maybeOf(ctx);
      final isVerticalScrollable = scrollable != null &&
          axisDirectionToAxis(scrollable.axisDirection) == Axis.vertical;
      if (isVerticalScrollable) {
        final renderObj = ctx.findRenderObject();
        final viewportObj = scrollable.context.findRenderObject();
        if (renderObj is RenderBox &&
            renderObj.hasSize &&
            renderObj.size.width > 0 &&
            renderObj.size.height > 0) {
          final pos =
              renderObj.localToGlobal(Offset.zero, ancestor: overlayBox);
          final double viewHeight =
              overlayBox?.size.height ?? MediaQuery.sizeOf(ctx).height;
          double minVisibleTop = 96.0;
          double maxVisibleBottom = viewHeight - 130.0;
          if (viewportObj is RenderBox && viewportObj.hasSize) {
            final vpOrigin =
                viewportObj.localToGlobal(Offset.zero, ancestor: overlayBox);
            minVisibleTop = vpOrigin.dy + 12.0;
            maxVisibleBottom = vpOrigin.dy + viewportObj.size.height - 24.0;
          }
          final offTop = pos.dy < minVisibleTop;
          final offBottom = pos.dy + renderObj.size.height > maxVisibleBottom;
          if (offTop || offBottom) {
            await Scrollable.ensureVisible(
              ctx,
              alignment: 0.08,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
            );
            await _waitNextFrame();
          }
        }
      }
    } catch (_) {}

    if (_disposed || generation != _measureGeneration) return null;
    final freshCtx = key.currentContext;
    if (freshCtx == null || !freshCtx.mounted) return null;
    try {
      final box = freshCtx.findRenderObject();
      if (box is! RenderBox ||
          !box.hasSize ||
          box.size.width <= 0 ||
          box.size.height <= 0) {
        return null;
      }
      final freshOverlayBox = _resolveOverlayBox();
      final offset = box.localToGlobal(Offset.zero, ancestor: freshOverlayBox);
      final rect = offset & box.size;
      if (!rect.left.isFinite ||
          !rect.top.isFinite ||
          !rect.width.isFinite ||
          !rect.height.isFinite) {
        return null;
      }
      return rect;
    } catch (_) {
      return null;
    }
  }

  Future<Rect?> _ensureVisibleAndMeasure(
    WalkthroughStep step,
    int generation,
  ) async {
    GlobalKey? prevKey = step.resolveMountedKey();
    Rect? prevRect =
        prevKey != null ? await _measureKeyOnce(prevKey, generation) : null;
    if (_disposed || generation != _measureGeneration) return null;

    // Bounded retry loop: up to 6 attempts x 80ms so tab slides and async
    // loads (e.g., Meds switching from empty -> populated) settle cleanly.
    for (int attempt = 0; attempt < 6; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (_disposed || generation != _measureGeneration) return null;
      await _waitNextFrame();
      if (_disposed || generation != _measureGeneration) return null;

      final currentKey = step.resolveMountedKey();
      final currentRect = currentKey != null
          ? await _measureKeyOnce(currentKey, generation)
          : null;
      if (currentKey != null &&
          currentKey == prevKey &&
          currentRect != null &&
          prevRect != null &&
          _rectsMatch(prevRect, currentRect)) {
        return currentRect;
      }
      prevKey = currentKey;
      prevRect = currentRect;
    }
    return prevRect;
  }

  static bool _rectsMatch(Rect a, Rect b, {double tolerance = 1.0}) {
    return (a.left - b.left).abs() <= tolerance &&
        (a.top - b.top).abs() <= tolerance &&
        (a.width - b.width).abs() <= tolerance &&
        (a.height - b.height).abs() <= tolerance;
  }

  Future<void> _completeAndClose() async {
    _measureGeneration++;
    final userId = _activeUserId;
    final tabKey = _activeTabKey;
    _activeUserId = null;
    _activeTabKey = null;
    _removeOverlay();
    if (userId != null && tabKey != null) {
      await WalkthroughPrefs.markTabSeen(userId, tabKey);
    }
    if (!_disposed) {
      onTourClosed?.call();
    }
  }

  void _removeOverlay() {
    final entry = _entry;
    _entry = null;
    if (entry != null && entry.mounted) {
      entry.remove();
    }
  }

  void dispose() {
    _disposed = true;
    _measureGeneration++;
    _removeOverlay();
    _stateNotifier.dispose();
  }
}

class _WalkthroughState {
  final String tabLabel;
  final int stepIndex;
  final Rect? targetRect;
  final bool isResolvingTarget;
  final int generation;

  const _WalkthroughState({
    required this.tabLabel,
    required this.stepIndex,
    required this.targetRect,
    this.isResolvingTarget = false,
    required this.generation,
  });
}

/// Theme-matched tooltip card + breathing spotlight cutout +
/// animated loop-de-loop dashed connector arrow with a filled arrowhead.
class AppWalkthroughOverlay extends StatefulWidget {
  // Light Mode palette
  static const Color _lightVeil = Color(0x9E14161A);
  static const Color _lightSurface = Color(0xFFFFFFFF);
  static const Color _lightBorder = Color(0xFFE2E0D6);
  static const Color _lightBadgeBg = Color(0xFFEDF3EE);
  static const Color _lightBadgeText = Color(0xFF1F6E43);
  static const Color _lightTitle = Color(0xFF14161B);
  static const Color _lightBody = Color(0xFF5E616B);
  static const Color _lightSkip = Color(0xFF7A7D85);
  static const Color _lightBackBg = Color(0xFFF2F1EA);
  static const Color _lightBackInk = Color(0xFF2A2E2C);
  static const Color _lightCtaBg = Color(0xFF18241D);
  static const Color _lightCtaInk = Color(0xFFFFFFFF);
  static const Color _lightRing = Color(0xFF1F6E43);
  static const Color _lightArrowColor = Color(0xFFFFFFFF);

  // Dark Mode palette (Neutral Obsidian)
  static const Color _darkVeil = Color(0xCC0A0B0E);
  static const Color _darkSurface = Color(0xFF1E2029);
  static const Color _darkBorder = Color(0xFF2E3240);
  static const Color _darkBadgeBg = Color(0xFF173325);
  static const Color _darkBadgeText = Color(0xFF4ADE80);
  static const Color _darkTitle = Color(0xFFFFFFFF);
  static const Color _darkBody = Color(0xFFA8AAB8);
  static const Color _darkSkip = Color(0xFF8C8F9E);
  static const Color _darkBackBg = Color(0xFF262936);
  static const Color _darkBackInk = Color(0xFFDCE0EA);
  static const Color _darkCtaBg = Color(0xFF1E844E);
  static const Color _darkCtaInk = Color(0xFFFFFFFF);
  static const Color _darkRing = Color(0xFF34C77B);
  static const Color _darkArrowColor = Color(0xFF9CC8AF);

  static const Duration _moveDuration = Duration(milliseconds: 240);
  static const Duration _fadeInDuration = Duration(milliseconds: 180);
  static const Duration _textFadeDuration = Duration(milliseconds: 180);
  static const Duration _arrowDuration = Duration(milliseconds: 420);
  static const double _cutoutPadding = 4.0;
  static const double _minScreenMargin = 12.0;
  static const double _horizontalMargin = 18.0;
  static const double _arrowVerticalGap = 82.0; // Within 78–86px spec
  static const double _estimatedCardHeight = 178.0;

  final String tabLabel;
  final WalkthroughStep step;
  final int stepIndex;
  final int totalSteps;
  final Rect? targetRect;
  final bool isResolvingTarget;
  final int stepGeneration;
  final bool enablePulse;
  final VoidCallback? onBack;
  final VoidCallback onNext;
  final VoidCallback onSkip;

  const AppWalkthroughOverlay({
    super.key,
    required this.tabLabel,
    required this.step,
    required this.stepIndex,
    required this.totalSteps,
    required this.targetRect,
    this.isResolvingTarget = false,
    this.stepGeneration = 0,
    this.enablePulse = true,
    this.onBack,
    required this.onNext,
    required this.onSkip,
  });

  @override
  State<AppWalkthroughOverlay> createState() => _AppWalkthroughOverlayState();
}

class _AppWalkthroughOverlayState extends State<AppWalkthroughOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final AnimationController _transitionController;
  late final AnimationController _arrowController;
  late final Animation<double> _pulseAnim;
  late final Animation<double> _transitionAnim;
  late final Animation<double> _arrowAnim;
  final GlobalKey _cardKey = GlobalKey();
  double? _measuredCardHeight;
  bool _hasShownOnce = false;

  // Interpolated endpoints for smooth Step A -> Step B glides.
  Rect? _fromRect;
  Rect? _toRect;
  double? _fromCardTop;
  double? _toCardTop;
  double _fromBorderRadius = 18.0;
  double _toBorderRadius = 18.0;
  bool _arrowPendingForTransition = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1650),
    );
    _pulseAnim = CurvedAnimation(
      parent: _pulseController,
      curve: Curves.easeInOut,
    );

    _transitionController = AnimationController(
      vsync: this,
      duration: AppWalkthroughOverlay._moveDuration,
      value: 1.0,
    );
    _transitionAnim = CurvedAnimation(
      parent: _transitionController,
      curve: Curves.easeOutCubic,
    );
    _transitionController.addStatusListener((status) {
      if (status == AnimationStatus.completed &&
          _arrowPendingForTransition &&
          mounted &&
          _toRect != null) {
        _arrowPendingForTransition = false;
        _arrowController.forward(from: 0.0);
      }
    });

    _arrowController = AnimationController(
      vsync: this,
      duration: AppWalkthroughOverlay._arrowDuration,
    );
    _arrowAnim = CurvedAnimation(
      parent: _arrowController,
      curve: Curves.easeOutCubic,
    );

    if (widget.enablePulse) {
      _pulseController.repeat(reverse: true);
    } else {
      _pulseController.value = 0.35;
    }

    if (!widget.isResolvingTarget || widget.targetRect != null) {
      _arrowPendingForTransition = false;
      if (widget.targetRect != null) {
        _arrowController.forward(from: 0.0);
      }
      _scheduleCardMeasure();
    }
  }

  Rect? _currentAnimatedRect() {
    final t = _transitionAnim.value;
    if (_fromRect != null && _toRect != null) {
      return Rect.lerp(_fromRect, _toRect, t);
    }
    return _toRect;
  }

  double? _currentAnimatedCardTop() {
    final t = _transitionAnim.value;
    if (_fromCardTop != null && _toCardTop != null) {
      return lerpDouble(_fromCardTop, _toCardTop, t);
    }
    return _toCardTop;
  }

  double _currentAnimatedBorderRadius() {
    final t = _transitionAnim.value;
    return lerpDouble(_fromBorderRadius, _toBorderRadius, t) ?? _toBorderRadius;
  }

  Rect? _computePaddedTarget(Rect? rawRect, Size screenSize) {
    if (rawRect == null) return null;
    final inflated = rawRect.inflate(AppWalkthroughOverlay._cutoutPadding);
    final maxRight = (screenSize.width - AppWalkthroughOverlay._minScreenMargin)
        .clamp(AppWalkthroughOverlay._minScreenMargin, screenSize.width);
    final clampedLeft = inflated.left
        .clamp(AppWalkthroughOverlay._minScreenMargin, maxRight)
        .toDouble();
    final clampedRight = inflated.right
        .clamp(clampedLeft, maxRight)
        .toDouble();
    return Rect.fromLTRB(
      clampedLeft,
      inflated.top,
      clampedRight,
      inflated.bottom,
    );
  }

  double _computeCardTop({
    required Rect? paddedTarget,
    required Size screenSize,
    required double topSafe,
    required double bottomSafe,
    required double cardHeight,
  }) {
    final maxTop = (screenSize.height - bottomSafe - cardHeight)
        .clamp(topSafe, screenSize.height);
    if (paddedTarget == null) {
      return ((screenSize.height - cardHeight) / 2).clamp(topSafe, maxTop);
    }
    final spaceBelow = screenSize.height - bottomSafe - paddedTarget.bottom;
    final spaceAbove = paddedTarget.top - topSafe;
    final required = cardHeight + AppWalkthroughOverlay._arrowVerticalGap;
    final placeBelow = spaceBelow >= required || spaceBelow >= spaceAbove;
    if (placeBelow) {
      final rawTop =
          paddedTarget.bottom + AppWalkthroughOverlay._arrowVerticalGap;
      return rawTop.clamp(topSafe, maxTop);
    }
    final rawTop =
        paddedTarget.top - AppWalkthroughOverlay._arrowVerticalGap - cardHeight;
    return rawTop.clamp(topSafe, maxTop);
  }

  @override
  void didUpdateWidget(covariant AppWalkthroughOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enablePulse != oldWidget.enablePulse) {
      if (widget.enablePulse) {
        _pulseController.repeat(reverse: true);
      } else {
        _pulseController.stop();
        _pulseController.value = 0.35;
      }
    }

    final stepOrTargetChanged = oldWidget.stepIndex != widget.stepIndex ||
        oldWidget.stepGeneration != widget.stepGeneration ||
        oldWidget.targetRect != widget.targetRect ||
        oldWidget.isResolvingTarget != widget.isResolvingTarget;
    if (!stepOrTargetChanged) return;

    final hideForInitialResolve = widget.isResolvingTarget &&
        widget.targetRect == null &&
        !_hasShownOnce;
    if (hideForInitialResolve) return;

    final media = MediaQuery.of(context);
    final screenSize = media.size;
    final topSafe = media.padding.top + 14;
    final bottomSafe = media.padding.bottom + 94;
    final cardHeight =
        _measuredCardHeight ?? AppWalkthroughOverlay._estimatedCardHeight;
    final nextPadded = _computePaddedTarget(widget.targetRect, screenSize);
    final nextCardTop = _computeCardTop(
      paddedTarget: nextPadded,
      screenSize: screenSize,
      topSafe: topSafe,
      bottomSafe: bottomSafe,
      cardHeight: cardHeight,
    );
    final nextRadius =
        widget.step.borderRadius + AppWalkthroughOverlay._cutoutPadding;

    if (!_hasShownOnce) {
      // First visible appearance: land directly at the target with no glide.
      _hasShownOnce = true;
      _fromRect = nextPadded;
      _toRect = nextPadded;
      _fromCardTop = nextCardTop;
      _toCardTop = nextCardTop;
      _fromBorderRadius = nextRadius;
      _toBorderRadius = nextRadius;
      _transitionController.value = 1.0;
      _arrowPendingForTransition = false;
      if (nextPadded != null) {
        _arrowController.forward(from: 0.0);
      } else {
        _arrowController.value = 0.0;
      }
      _scheduleCardMeasure();
      return;
    }

    // Subsequent Step A -> Step B transition: glide cutout & card smoothly.
    final prevAnimatedRect = _currentAnimatedRect();
    final prevAnimatedCardTop = _currentAnimatedCardTop();
    final prevAnimatedRadius = _currentAnimatedBorderRadius();

    _fromRect = prevAnimatedRect ?? nextPadded;
    _toRect = nextPadded;
    _fromCardTop = prevAnimatedCardTop ?? nextCardTop;
    _toCardTop = nextCardTop;
    _fromBorderRadius = prevAnimatedRadius;
    _toBorderRadius = nextRadius;

    _arrowController.value = 0.0;
    _arrowPendingForTransition = nextPadded != null;
    _transitionController.forward(from: 0.0);
    _scheduleCardMeasure();
  }

  void _scheduleCardMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _cardKey.currentContext;
      if (ctx == null || !ctx.mounted) return;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize || box.size.isEmpty) return;
      final newHeight = box.size.height;
      if (_measuredCardHeight == null ||
          (newHeight - _measuredCardHeight!).abs() > 1.0) {
        setState(() {
          _measuredCardHeight = newHeight;
          // Recompute target cardTop silently using the real height if settled.
          if (_transitionController.isCompleted) {
            final media = MediaQuery.of(context);
            final screenSize = media.size;
            final topSafe = media.padding.top + 14;
            final bottomSafe = media.padding.bottom + 94;
            final nextPadded =
                _computePaddedTarget(widget.targetRect, screenSize);
            final refinedTop = _computeCardTop(
              paddedTarget: nextPadded,
              screenSize: screenSize,
              topSafe: topSafe,
              bottomSafe: bottomSafe,
              cardHeight: newHeight,
            );
            _fromCardTop = refinedTop;
            _toCardTop = refinedTop;
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _transitionController.dispose();
    _arrowController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool hideForInitialResolve = widget.isResolvingTarget &&
        widget.targetRect == null &&
        !_hasShownOnce;

    final media = MediaQuery.of(context);
    final screenSize = media.size;
    final topSafe = media.padding.top + 14;
    // Clear the floating dark bottom dock (~84px) plus system gesture/nav bar.
    final bottomSafe = media.padding.bottom + 94;
    final double cardWidth =
        (screenSize.width - (AppWalkthroughOverlay._horizontalMargin * 2))
            .clamp(220.0, 420.0);
    final double effectiveCardHeight =
        _measuredCardHeight ?? AppWalkthroughOverlay._estimatedCardHeight;

    final Rect? paddedTarget =
        _computePaddedTarget(widget.targetRect, screenSize);
    final double targetCardTop = _computeCardTop(
      paddedTarget: paddedTarget,
      screenSize: screenSize,
      topSafe: topSafe,
      bottomSafe: bottomSafe,
      cardHeight: effectiveCardHeight,
    );
    final double targetBorderRadius =
        widget.step.borderRadius + AppWalkthroughOverlay._cutoutPadding;

    // Seed initial endpoints synchronously if the overlay mounted with data ready.
    if (!hideForInitialResolve && !_hasShownOnce) {
      _hasShownOnce = true;
      _fromRect = paddedTarget;
      _toRect = paddedTarget;
      _fromCardTop = targetCardTop;
      _toCardTop = targetCardTop;
      _fromBorderRadius = targetBorderRadius;
      _toBorderRadius = targetBorderRadius;
    }

    final isLast = widget.stepIndex >= widget.totalSteps - 1;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final Color veilColor = isDark
        ? AppWalkthroughOverlay._darkVeil
        : AppWalkthroughOverlay._lightVeil;
    final Color cardSurface = isDark
        ? AppWalkthroughOverlay._darkSurface
        : AppWalkthroughOverlay._lightSurface;
    final Color cardBorder = isDark
        ? AppWalkthroughOverlay._darkBorder
        : AppWalkthroughOverlay._lightBorder;
    const double cardBorderWidth = 1.0;
    final Color badgeBg = isDark
        ? AppWalkthroughOverlay._darkBadgeBg
        : AppWalkthroughOverlay._lightBadgeBg;
    final Color badgeText = isDark
        ? AppWalkthroughOverlay._darkBadgeText
        : AppWalkthroughOverlay._lightBadgeText;
    final Color titleColor = isDark
        ? AppWalkthroughOverlay._darkTitle
        : AppWalkthroughOverlay._lightTitle;
    final Color bodyColor = isDark
        ? AppWalkthroughOverlay._darkBody
        : AppWalkthroughOverlay._lightBody;
    final Color skipColor = isDark
        ? AppWalkthroughOverlay._darkSkip
        : AppWalkthroughOverlay._lightSkip;
    final Color backBg = isDark
        ? AppWalkthroughOverlay._darkBackBg
        : AppWalkthroughOverlay._lightBackBg;
    final Color backInk = isDark
        ? AppWalkthroughOverlay._darkBackInk
        : AppWalkthroughOverlay._lightBackInk;
    final Color activeDotColor = isDark
        ? AppWalkthroughOverlay._darkRing
        : AppWalkthroughOverlay._lightRing;
    final Color inactiveDotColor = isDark
        ? const Color(0xFF343848)
        : const Color(0xFFD6D4CA);
    final Color ctaBg = isDark
        ? AppWalkthroughOverlay._darkCtaBg
        : AppWalkthroughOverlay._lightCtaBg;
    final Color ctaInk = isDark
        ? AppWalkthroughOverlay._darkCtaInk
        : AppWalkthroughOverlay._lightCtaInk;
    final Color arrowColor = isDark
        ? AppWalkthroughOverlay._darkArrowColor
        : AppWalkthroughOverlay._lightArrowColor;
    final Color haloColor = isDark
        ? AppWalkthroughOverlay._darkRing
        : AppWalkthroughOverlay._lightRing;
    final Color sparklePrimary = isDark
        ? const Color(0xFFC8E6D4)
        : const Color(0xFFF7E9C4);
    final Color sparkleSecondary = isDark
        ? const Color(0xFFF4F6F1)
        : const Color(0xFFFAF9F4);

    final Widget tooltipCard = Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: cardWidth,
        child: Container(
          key: _cardKey,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: cardSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: cardBorder,
              width: cardBorderWidth,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                blurRadius: isDark ? 24 : 20,
                offset: Offset(0, isDark ? 10 : 8),
              ),
            ],
          ),
          child: AnimatedSwitcher(
            duration: AppWalkthroughOverlay._textFadeDuration,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: child,
            ),
            child: Column(
              key: ValueKey<String>(
                '${widget.tabLabel}-${widget.stepIndex}',
              ),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top row: Tab · step/total pill + muted Skip button
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '${widget.tabLabel} · ${widget.stepIndex + 1}/${widget.totalSteps}',
                        style: TextStyle(
                          color: badgeText,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.15,
                          fontFeatures: const [
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: widget.onSkip,
                      style: TextButton.styleFrom(
                        foregroundColor: skipColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Skip',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 11),

                // Title + body copy
                Text(
                  widget.step.title,
                  style: TextStyle(
                    color: titleColor,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  widget.step.description,
                  style: TextStyle(
                    color: bodyColor,
                    fontSize: 13.5,
                    height: 1.45,
                    fontWeight: FontWeight.w400,
                  ),
                ),
                const SizedBox(height: 15),

                // Bottom row: Progress dots + optional Back + Next/Got it CTA
                Row(
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(widget.totalSteps, (idx) {
                        final active = idx == widget.stepIndex;
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          margin: const EdgeInsets.only(right: 5),
                          width: active ? 16 : 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: active ? activeDotColor : inactiveDotColor,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        );
                      }),
                    ),
                    const Spacer(),
                    if (widget.onBack != null) ...[
                      TextButton(
                        onPressed: widget.onBack,
                        style: TextButton.styleFrom(
                          backgroundColor: backBg,
                          foregroundColor: backInk,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                        child: const Text(
                          'Back',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    ElevatedButton(
                      onPressed: widget.onNext,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: ctaBg,
                        foregroundColor: ctaInk,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isLast ? 'Got it' : 'Next',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (!isLast) ...[
                            const SizedBox(width: 2),
                            const Icon(
                              Icons.arrow_right_rounded,
                              size: 18,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Material(
      color: Colors.transparent,
      child: SizedBox.expand(
        child: IgnorePointer(
          ignoring: hideForInitialResolve,
          child: AnimatedOpacity(
            opacity: hideForInitialResolve ? 0.0 : 1.0,
            duration: AppWalkthroughOverlay._fadeInDuration,
            curve: Curves.easeOut,
            child: hideForInitialResolve
                ? const SizedBox.expand()
                : AnimatedBuilder(
                    animation: Listenable.merge([
                      _pulseAnim,
                      _transitionAnim,
                      _arrowAnim,
                    ]),
                    builder: (_, child) {
                      final animatedRect = _currentAnimatedRect();
                      final animatedCardTop =
                          _currentAnimatedCardTop() ?? targetCardTop;
                      final animatedRadius = _currentAnimatedBorderRadius();
                      final arrowCardRect = Rect.fromLTWH(
                        (screenSize.width - cardWidth) / 2,
                        animatedCardTop,
                        cardWidth,
                        effectiveCardHeight,
                      );
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // Tap-safe scrim + gliding cutout + animated arrow.
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {},
                              child: CustomPaint(
                                painter: SpotlightArrowPainter(
                                  veilColor: veilColor,
                                  sageColor: haloColor,
                                  arrowColor: arrowColor,
                                  sparklePrimary: sparklePrimary,
                                  sparkleSecondary: sparkleSecondary,
                                  cutoutRect: animatedRect,
                                  cardRect:
                                      animatedRect != null ? arrowCardRect : null,
                                  borderRadius: animatedRadius,
                                  pulseProgress: _pulseAnim.value,
                                  arrowProgress:
                                      animatedRect != null ? _arrowAnim.value : 0.0,
                                  twistDirection:
                                      widget.stepIndex.isEven ? 1.0 : -1.0,
                                  isDark: isDark,
                                ),
                              ),
                            ),
                          ),
                          // Gliding theme-matched tooltip card.
                          Positioned(
                            top: animatedCardTop,
                            left: AppWalkthroughOverlay._horizontalMargin,
                            right: AppWalkthroughOverlay._horizontalMargin,
                            child: child!,
                          ),
                        ],
                      );
                    },
                    child: tooltipCard,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Publicly testable [CustomPainter] rendering:
/// - The dimmed veil with rounded cutout
/// - A breathing luminous outer halo around the cutout
/// - An animated loop-de-loop dashed connector arrow with a filled arrowhead
class SpotlightArrowPainter extends CustomPainter {
  final Color veilColor;
  final Color sageColor;
  final Color arrowColor;
  final Color sparklePrimary;
  final Color sparkleSecondary;
  final Rect? cutoutRect;
  final Rect? cardRect;
  final double borderRadius;
  final double pulseProgress;
  final double arrowProgress;
  final double twistDirection;
  final bool isDark;

  const SpotlightArrowPainter({
    required this.veilColor,
    required this.sageColor,
    Color? arrowColor,
    this.sparklePrimary = const Color(0xFFF7E9C4),
    this.sparkleSecondary = const Color(0xFFFAF9F4),
    required this.cutoutRect,
    required this.cardRect,
    required this.borderRadius,
    required this.pulseProgress,
    required this.arrowProgress,
    this.twistDirection = 1.0,
    this.isDark = true,
  }) : arrowColor = arrowColor ?? sageColor;

  static bool _isValidRect(Rect? r) {
    return r != null &&
        !r.isEmpty &&
        r.left.isFinite &&
        r.top.isFinite &&
        r.right.isFinite &&
        r.bottom.isFinite &&
        r.width > 0 &&
        r.height > 0;
  }

  /// Builds a smooth 3-segment cubic Bézier loop-de-loop path connecting
  /// [start] (tooltip edge) to [end] (cutout edge).
  /// Falls back to a clean curved arc without a loop when vertical gap `< 64px`.
  @visibleForTesting
  static Path buildTwistedArrowPath(
    Offset start,
    Offset end, {
    double twistDirection = 1.0,
  }) {
    final path = Path()..moveTo(start.dx, start.dy);
    final dy = end.dy - start.dy;
    final dx = end.dx - start.dx;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (!dist.isFinite || dist < 12.0) {
      return path;
    }

    final signY = dy >= 0 ? 1.0 : -1.0;
    final side = twistDirection >= 0 ? 1.0 : -1.0;
    final midX = (start.dx + end.dx) * 0.5;
    final midY = (start.dy + end.dy) * 0.5;

    if (dy.abs() < 64.0) {
      // Compact fallback: clean smooth curved arc without a loop.
      path.cubicTo(
        start.dx,
        midY,
        end.dx + side * 14.0,
        midY,
        end.dx,
        end.dy,
      );
      return path;
    }

    // Classic self-crossing circular loop-de-loop (~16–18px radius) in mid-gap.
    final r = (dy.abs() * 0.22).clamp(16.0, 18.0);
    final p1 = Offset(midX + side * r, midY);
    final p2 = Offset(midX - side * r, midY);

    // 1. Curve gracefully out of tooltip edge into the outer edge of the loop.
    path.cubicTo(
      start.dx - side * 2.0,
      start.dy + signY * (dy.abs() * 0.30),
      midX + side * r,
      midY - signY * (r * 1.35),
      p1.dx,
      p1.dy,
    );

    // 2. Sweep cleanly around the far arc of the loop (~180° circular curve).
    path.cubicTo(
      midX + side * r,
      midY + signY * (r * 1.28),
      midX - side * r,
      midY + signY * (r * 1.28),
      p2.dx,
      p2.dy,
    );

    // 3. Close back across Segment 1 forming a crisp loop and glide to target.
    path.cubicTo(
      midX - side * r,
      midY - signY * (r * 1.58),
      midX + side * (r * 1.15),
      midY - signY * (r * 1.0),
      end.dx,
      end.dy,
    );

    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final fullPath = Path()..addRect(Offset.zero & size);
    final veilPaint = Paint()
      ..color = veilColor
      ..style = PaintingStyle.fill;

    if (!_isValidRect(cutoutRect)) {
      canvas.drawPath(fullPath, veilPaint);
      return;
    }

    final target = cutoutRect!;
    final rrect = RRect.fromRectAndRadius(
      target,
      Radius.circular(borderRadius),
    );
    final holePath = Path()..addRRect(rrect);
    final combined = Path.combine(
      PathOperation.difference,
      fullPath,
      holePath,
    );
    canvas.drawPath(combined, veilPaint);

    // Spotlight cutout rim & breathing outer ring.
    final p = pulseProgress.clamp(0.0, 1.0);
    if (isDark) {
      // Dark Mode: unchanged luminous sage breathing halo & crisp ring.
      final outerHalo = rrect.inflate(3.5 + p * 5.0);
      final outerHaloPaint = Paint()
        ..color = sageColor.withValues(alpha: 0.16 + p * 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 + p * 2.5;
      canvas.drawRRect(outerHalo, outerHaloPaint);

      final ringPaint = Paint()
        ..color = sageColor.withValues(alpha: 0.90 + p * 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRRect(rrect, ringPaint);
    } else {
      // Light Mode: crisp 1.5px white outer rim + outward-only pulsing white
      // ring (0px -> 7px, fading 0.45 -> 0.0) with zero green bleed or blur.
      final outerPulse = rrect.inflate(0.75 + p * 7.0);
      final outerPulsePaint = Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.45 * (1.0 - p))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRRect(outerPulse, outerPulsePaint);

      final lightRimPaint = Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRRect(rrect.inflate(0.75), lightRimPaint);
    }

    // Animated loop-de-loop dashed connector arrow from tooltip edge to cutout edge.
    if (!_isValidRect(cardRect) || arrowProgress <= 0.01) return;
    final card = cardRect!;
    final bool cardIsBelow = card.center.dy >= target.center.dy;

    final double startX =
        ((card.left + card.width * 0.42).clamp(card.left + 28.0, card.right - 28.0))
            .toDouble();
    final double endX = (target.center.dx.clamp(
      math.min(target.left + 20.0, target.center.dx),
      math.max(target.right - 20.0, target.center.dx),
    ))
        .toDouble();

    final Offset start = cardIsBelow
        ? Offset(startX, card.top - 3.0)
        : Offset(startX, card.bottom + 3.0);
    final Offset end = cardIsBelow
        ? Offset(endX, target.bottom + 8.0)
        : Offset(endX, target.top - 8.0);

    if ((end.dy - start.dy).abs() < 16.0 ||
        !start.dx.isFinite ||
        !start.dy.isFinite ||
        !end.dx.isFinite ||
        !end.dy.isFinite) {
      return;
    }

    final arrowPath = buildTwistedArrowPath(
      start,
      end,
      twistDirection: twistDirection,
    );

    final dashedPaint = Paint()
      ..color = arrowColor.withValues(alpha: 0.96)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    try {
      final metrics = arrowPath.computeMetrics().toList();
      if (metrics.isEmpty) return;

      final totalLength = metrics.fold<double>(
        0.0,
        (sum, m) => sum + (m.length.isFinite && m.length > 0 ? m.length : 0.0),
      );
      if (!totalLength.isFinite || totalLength <= 1.0) return;

      final drawLimit = totalLength * arrowProgress.clamp(0.0, 1.0);
      const double dashLength = 7.5;
      const double gapLength = 5.5;
      double drawnSoFar = 0.0;

      Offset? tipPos;
      Offset? tipVec;

      for (final metric in metrics) {
        final len = metric.length;
        if (!len.isFinite || len <= 0.0) continue;
        final segmentLimit = math.min(len, drawLimit - drawnSoFar);
        if (segmentLimit <= 0.0) break;

        double distance = 0.0;
        while (distance < segmentLimit) {
          final nextEnd = math.min(distance + dashLength, segmentLimit);
          if (nextEnd > distance) {
            final dash = metric.extractPath(distance, nextEnd);
            canvas.drawPath(dash, dashedPaint);
          }
          distance += dashLength + gapLength;
        }

        final sampleAt = arrowProgress > 0.85 ? len : segmentLimit;
        final tangent = metric.getTangentForOffset(sampleAt.clamp(0.0, len));
        if (tangent != null &&
            tangent.vector.dx.isFinite &&
            tangent.vector.dy.isFinite &&
            tangent.vector.distanceSquared > 1e-6) {
          tipPos = tangent.position;
          tipVec = tangent.vector;
        }
        drawnSoFar += len;
      }

      // Solid filled triangular arrowhead (~12px long, ~10px base), aligned to tangent.
      if (tipPos != null && tipVec != null && drawLimit > 6.0) {
        final unit = tipVec / tipVec.distance;
        final perp = Offset(-unit.dy, unit.dx);
        const double headLength = 12.0;
        const double halfBase = 5.0; // 10px total base width
        final tip = tipPos + unit * 2.0;
        final baseCenter = tip - unit * headLength;
        final leftCorner = baseCenter + perp * halfBase;
        final rightCorner = baseCenter - perp * halfBase;

        final headPath = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(leftCorner.dx, leftCorner.dy)
          ..lineTo(rightCorner.dx, rightCorner.dy)
          ..close();

        final headAlpha = arrowProgress > 0.15
            ? 1.0
            : (arrowProgress / 0.15).clamp(0.0, 1.0);
        final headPaint = Paint()
          ..color = arrowColor.withValues(alpha: headAlpha)
          ..style = PaintingStyle.fill;
        canvas.drawPath(headPath, headPaint);

        // Delicate, completely static micro-sparkles & dots tucked tightly near
        // the loop and arrowhead (disconnected from _pulseController; zero blink).
        if (arrowProgress > 0.75) {
          final sparkleAlpha = ((arrowProgress - 0.75) / 0.25).clamp(0.0, 1.0);
          final side = twistDirection >= 0 ? 1.0 : -1.0;
          final mid = Offset(
            (start.dx + end.dx) * 0.5,
            (start.dy + end.dy) * 0.5,
          );
          final hasLoop = (end.dy - start.dy).abs() >= 64.0;
          final signY = end.dy >= start.dy ? 1.0 : -1.0;

          final List<({Offset pos, double size, Color color, bool isDot})>
              accents = hasLoop
                  ? [
                      (
                        pos: Offset(mid.dx + side * 22.0, mid.dy - signY * 5.0),
                        size: 3.8,
                        color: sparklePrimary,
                        isDot: false,
                      ),
                      (
                        pos: Offset(mid.dx - side * 20.0, mid.dy + signY * 8.0),
                        size: 3.0,
                        color: sparkleSecondary,
                        isDot: false,
                      ),
                      (
                        pos: Offset(tip.dx + side * 10.0, tip.dy + signY * 4.5),
                        size: 2.2,
                        color: sparklePrimary,
                        isDot: false,
                      ),
                      (
                        pos: Offset(mid.dx + side * 18.0, mid.dy + signY * 13.0),
                        size: 1.4,
                        color: sparkleSecondary,
                        isDot: true,
                      ),
                      (
                        pos: Offset(tip.dx - side * 9.0, tip.dy + signY * 7.0),
                        size: 1.4,
                        color: sparklePrimary,
                        isDot: true,
                      ),
                    ]
                  : [
                      (
                        pos: Offset(tip.dx + side * 10.0, tip.dy + signY * 4.5),
                        size: 3.0,
                        color: sparklePrimary,
                        isDot: false,
                      ),
                      (
                        pos: Offset(tip.dx - side * 9.0, tip.dy + signY * 6.0),
                        size: 1.4,
                        color: sparkleSecondary,
                        isDot: true,
                      ),
                    ];

          for (final a in accents) {
            final paint = Paint()
              ..color = a.color.withValues(alpha: sparkleAlpha * 0.92)
              ..style = PaintingStyle.fill;
            if (a.isDot) {
              canvas.drawCircle(a.pos, a.size, paint);
            } else {
              canvas.drawPath(_buildSparklePath(a.pos, a.size), paint);
            }
          }
        }
      }
    } catch (_) {
      // Never allow degenerate path metrics to crash or abort the overlay.
    }
  }

  static Path _buildSparklePath(Offset center, double radius) {
    final inner = radius * 0.24;
    return Path()
      ..moveTo(center.dx, center.dy - radius)
      ..quadraticBezierTo(
        center.dx + inner,
        center.dy - inner,
        center.dx + radius,
        center.dy,
      )
      ..quadraticBezierTo(
        center.dx + inner,
        center.dy + inner,
        center.dx,
        center.dy + radius,
      )
      ..quadraticBezierTo(
        center.dx - inner,
        center.dy + inner,
        center.dx - radius,
        center.dy,
      )
      ..quadraticBezierTo(
        center.dx - inner,
        center.dy - inner,
        center.dx,
        center.dy - radius,
      )
      ..close();
  }

  @override
  bool shouldRepaint(covariant SpotlightArrowPainter oldDelegate) {
    return oldDelegate.cutoutRect != cutoutRect ||
        oldDelegate.cardRect != cardRect ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.pulseProgress != pulseProgress ||
        oldDelegate.arrowProgress != arrowProgress ||
        oldDelegate.twistDirection != twistDirection ||
        oldDelegate.veilColor != veilColor ||
        oldDelegate.sageColor != sageColor ||
        oldDelegate.arrowColor != arrowColor ||
        oldDelegate.sparklePrimary != sparklePrimary ||
        oldDelegate.sparkleSecondary != sparkleSecondary ||
        oldDelegate.isDark != isDark;
  }
}
