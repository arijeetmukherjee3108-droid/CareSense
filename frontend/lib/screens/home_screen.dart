import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/widgets/quick_log_dose_sheet.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/screens/ai_first_aid_screen.dart';
import 'package:frontend/screens/meds_calendar_screen.dart';
import 'package:frontend/screens/prescription_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/screens/profile_screen.dart';
import 'package:frontend/screens/screening_screen.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ScheduledDoseItem {
  final String medicationId;
  final String name;
  final String? dosage;
  final String slot;
  final String slotLabel;
  final String doseAmount;
  final String time24;
  final String time12;
  final DateTime scheduledFor;
  final String status; // 'taken' | 'skipped' | 'snoozed' | 'pending'
  final DateTime? snoozedUntil;

  const ScheduledDoseItem({
    required this.medicationId,
    required this.name,
    this.dosage,
    required this.slot,
    required this.slotLabel,
    required this.doseAmount,
    required this.time24,
    required this.time12,
    required this.scheduledFor,
    required this.status,
    this.snoozedUntil,
  });

  bool get isTaken => status == 'taken';
  bool get isSkipped => status == 'skipped';
  bool get isSnoozed => status == 'snoozed';
  bool get isPending => status != 'taken' && status != 'skipped';

  /// Returns `true` only when `status == 'snoozed'` and the snooze window has
  /// not yet expired past `max(scheduledFor + 2h, snoozedUntil + 30m)`.
  bool isSnoozedAt(DateTime now) {
    if (!isSnoozed) return false;
    return isSnoozedUntilActive(scheduledFor, snoozedUntil, now);
  }

  /// Returns `true` when this dose is still actionable (active snooze or
  /// pending and not yet past the 2-hour missed window).
  bool isActionableAt(DateTime now) {
    if (isTaken || isSkipped) return false;
    if (isSnoozedAt(now)) return true;
    return !isDoseMissed(scheduledFor, now: now);
  }
}

enum FeaturedDoseKind { dueNow, snoozed, upNext, allCaughtUp, none }

class FeaturedDoseSelection {
  final FeaturedDoseKind kind;
  final ScheduledDoseItem? dose;
  final List<ScheduledDoseItem> slotDoses;
  final int missedEarlierCount;
  final ScheduledDoseItem? earliestMissedDose;
  final int takenCount;
  final int totalCount;

  const FeaturedDoseSelection({
    required this.kind,
    this.dose,
    this.slotDoses = const [],
    this.missedEarlierCount = 0,
    this.earliestMissedDose,
    this.takenCount = 0,
    this.totalCount = 0,
  });
}

/// Counts actionable untaken doses remaining today (includes `snoozed` and
/// non-missed `pending` doses so snoozing never clears the dock badge).
int countActionableDoses(
  List<ScheduledDoseItem> todayItems, {
  DateTime? now,
}) {
  final ref = (now ?? DateTime.now()).toLocal();
  return todayItems.where((item) => item.isActionableAt(ref)).length;
}

/// Selects today's featured dose for the Home dashboard card using strict priority:
/// 1. Earliest active/actionable dose (`snoozed`, or `pending` with `scheduledFor <= now` and not yet missed)
/// 2. Earliest upcoming future dose today (`pending` with `scheduledFor > now`)
/// 3. `allCaughtUp` if meds exist today and all are handled/missed
/// 4. `none` if no meds are scheduled today
FeaturedDoseSelection selectFeaturedDose(
  List<ScheduledDoseItem> todayItems, {
  DateTime? now,
}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final total = todayItems.length;
  final taken = todayItems.where((e) => e.isTaken).length;

  if (todayItems.isEmpty) {
    return const FeaturedDoseSelection(kind: FeaturedDoseKind.none);
  }

  final sorted = List<ScheduledDoseItem>.from(todayItems)
    ..sort((a, b) => a.scheduledFor.compareTo(b.scheduledFor));

  final missedList = sorted
      .where((e) =>
          !e.isTaken &&
          !e.isSkipped &&
          !e.isSnoozedAt(ref) &&
          isDoseMissed(e.scheduledFor, now: ref))
      .toList();
  final int missedEarlierCount = missedList.length;
  final ScheduledDoseItem? earliestMissedDose =
      missedList.isNotEmpty ? missedList.first : null;

  List<ScheduledDoseItem> collectSlotGroup(ScheduledDoseItem featured) {
    return sorted
        .where(
          (e) =>
              e.time24 == featured.time24 &&
              e.slot == featured.slot &&
              !e.isTaken &&
              !e.isSkipped &&
              (e.isSnoozedAt(ref) || !isDoseMissed(e.scheduledFor, now: ref)),
        )
        .toList();
  }

  // Priority 1: Active / actionable dose (active snooze or currently due within 2h grace)
  for (final item in sorted) {
    if (item.isTaken || item.isSkipped) continue;
    if (item.isSnoozedAt(ref)) {
      return FeaturedDoseSelection(
        kind: FeaturedDoseKind.snoozed,
        dose: item,
        slotDoses: collectSlotGroup(item),
        missedEarlierCount: missedEarlierCount,
        earliestMissedDose: earliestMissedDose,
        takenCount: taken,
        totalCount: total,
      );
    }
    if (!item.scheduledFor.isAfter(ref) &&
        !isDoseMissed(item.scheduledFor, now: ref)) {
      return FeaturedDoseSelection(
        kind: FeaturedDoseKind.dueNow,
        dose: item,
        slotDoses: collectSlotGroup(item),
        missedEarlierCount: missedEarlierCount,
        earliestMissedDose: earliestMissedDose,
        takenCount: taken,
        totalCount: total,
      );
    }
  }

  // Priority 2: Earliest upcoming future dose today
  for (final item in sorted) {
    if (item.isTaken || item.isSkipped || item.isSnoozedAt(ref)) continue;
    if (item.scheduledFor.isAfter(ref)) {
      return FeaturedDoseSelection(
        kind: FeaturedDoseKind.upNext,
        dose: item,
        slotDoses: collectSlotGroup(item),
        missedEarlierCount: missedEarlierCount,
        earliestMissedDose: earliestMissedDose,
        takenCount: taken,
        totalCount: total,
      );
    }
  }

  // Priority 3: All meds scheduled today are taken, skipped, or missed
  return FeaturedDoseSelection(
    kind: FeaturedDoseKind.allCaughtUp,
    missedEarlierCount: missedEarlierCount,
    earliestMissedDose: earliestMissedDose,
    takenCount: taken,
    totalCount: total,
  );
}

String _formatClock12(int hour, int minute) {
  final hour12 = hour % 12 == 0 ? 12 : hour % 12;
  final period = hour < 12 ? 'AM' : 'PM';
  return '${hour12.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')} $period';
}

String _slotDisplayName(String slot) {
  switch (slot) {
    case 'morning':
      return 'Morning';
    case 'afternoon':
      return 'Afternoon';
    case 'evening':
      return 'Evening';
    case 'night':
      return 'Night';
    default:
      return slot;
  }
}

/// Builds today's sorted active `daily` dose items from local medications & logs.
List<ScheduledDoseItem> buildTodayDoseItems(
  List<dynamic> rawMeds,
  List<dynamic> rawLogs, {
  DateTime? now,
}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final todayKey = DoseLogService.localDateKey(today);

  final Map<String, String> statusByKey = {};
  final Map<String, DateTime?> snoozedUntilByKey = {};
  for (final rawLog in rawLogs) {
    if (rawLog is! Map) continue;
    final slot = (rawLog['slot'] ?? '').toString();
    if (slot == 'as_needed') continue;
    final medId = (rawLog['medication_id'] ?? '').toString();
    final ts = DateTime.tryParse(
      (rawLog['scheduled_for'] ?? rawLog['logged_at'] ?? '').toString(),
    );
    if (ts == null) continue;
    if (DoseLogService.localDateKey(ts.toLocal()) != todayKey) continue;
    final key = '$medId|$slot';
    if (!statusByKey.containsKey(key)) {
      statusByKey[key] = (rawLog['status'] ?? '').toString();
      final rawSnooze = rawLog['snoozed_until']?.toString();
      snoozedUntilByKey[key] =
          rawSnooze != null ? DateTime.tryParse(rawSnooze)?.toLocal() : null;
    }
  }

  const slotOrder = ['morning', 'afternoon', 'evening', 'night'];
  const defaultTimes = {
    'morning': '08:00',
    'afternoon': '13:30',
    'evening': '18:00',
    'night': '21:00',
  };

  final items = <ScheduledDoseItem>[];

  for (final rawMed in rawMeds) {
    if (rawMed is! Map) continue;
    final med = NotificationService.normalizeMedication(rawMed);
    if (med['schedule_type'] != 'daily') continue;

    final startStr = med['start_date']?.toString();
    if (startStr != null && startStr.isNotEmpty) {
      final parsedStart = DateTime.tryParse(startStr);
      if (parsedStart != null) {
        final localStart = parsedStart.toLocal();
        final startDay =
            DateTime(localStart.year, localStart.month, localStart.day);
        if (startDay.isAfter(today)) continue;

        final int? duration = med['duration_days'] is int
            ? med['duration_days'] as int
            : NotificationService.parseNullableDurationDays(med['duration_days']);
        if (duration != null && duration > 0) {
          final endDay = startDay.add(Duration(days: duration - 1));
          if (today.isAfter(endDay)) continue;
        }
      }
    }

    final slotDoses = med['slot_doses'];
    if (slotDoses is! Map || slotDoses.isEmpty) continue;
    final slotTimes =
        med['slot_times'] is Map ? med['slot_times'] as Map : const {};

    final medId = med['id'].toString();
    final medName = (med['name'] ?? 'Medication').toString();
    final dosage = med['dosage']?.toString();

    for (final slot in slotOrder) {
      if (!slotDoses.containsKey(slot)) continue;
      final doseAmount = slotDoses[slot]?.toString() ?? '1';
      final rawTime =
          (slotTimes[slot]?.toString() ?? defaultTimes[slot] ?? '08:00');
      final parts = rawTime.split(':');
      final h = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 8;
      final m = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
      final scheduled = DateTime(today.year, today.month, today.day, h, m);
      final status = statusByKey['$medId|$slot'] ?? 'pending';
      final snoozedUntil =
          status == 'snoozed' ? snoozedUntilByKey['$medId|$slot'] : null;

      items.add(
        ScheduledDoseItem(
          medicationId: medId,
          name: medName,
          dosage:
              (dosage != null && dosage.trim().isNotEmpty) ? dosage.trim() : null,
          slot: slot,
          slotLabel: _slotDisplayName(slot),
          doseAmount: doseAmount,
          time24:
              '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}',
          time12: _formatClock12(h, m),
          scheduledFor: scheduled,
          status: status,
          snoozedUntil: snoozedUntil,
        ),
      );
    }
  }

  items.sort((a, b) => a.scheduledFor.compareTo(b.scheduledFor));
  return items;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  static void Function({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds,
  })? _activeChatOpener;

  static bool openChatWithContext({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds = false,
  }) {
    final opener = _activeChatOpener;
    if (opener == null) return false;
    opener(
      prompt: prompt,
      category: category,
      screeningContext: screeningContext,
      attachMeds: attachMeds,
    );
    return true;
  }

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;
  bool _isProgrammaticJump = false;
  int _pendingDosesCount = 0;
  int _chatRequestToken = 0;
  int _chatRefreshToken = 0;
  int _profileRefreshToken = 0;

  final GlobalKey _wkDailyScheduleKey = GlobalKey();
  final GlobalKey _wkSkinCheckKey = GlobalKey();
  final GlobalKey _wkHealthProfileKey = GlobalKey();
  final GlobalKey _wkAdherenceKey = GlobalKey();
  final GlobalKey _wkMedsEmptyAddRxKey = GlobalKey();
  final GlobalKey _wkMedsPopulatedAddRxKey = GlobalKey();
  final GlobalKey _wkMedsScheduleCardKey = GlobalKey();
  final GlobalKey _wkChatFilterKey = GlobalKey();
  final GlobalKey _wkChatInputKey = GlobalKey();
  final GlobalKey _wkChatMyMedsKey = GlobalKey();
  final GlobalKey _wkProfileStatsKey = GlobalKey();
  final GlobalKey _wkProfilePrefsKey = GlobalKey();
  late final AppWalkthroughController _walkthroughController;
  int _walkthroughTriggerToken = 0;
  bool _chatMedsDirty = false;
  int _medFocusRequestId = 0;
  MedFocusTarget? _medFocusTarget;
  String? _chatInitialPrompt;
  String? _chatInitialCategory;
  Map<String, dynamic>? _chatScreeningContext;
  bool _chatAttachMeds = false;
  late final PageController _pageController;
  final ScrollController _medsScrollController = ScrollController();

  User? _safeCurrentUser() {
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  String _initialsFromName(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return 'C';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  Widget _buildNavAvatar({required bool active, bool isDark = false}) {
    final user = _safeCurrentUser();
    final rawName = user?.displayName ?? 'Friend';
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark ? const Color(0xFF252730) : const Color(0xFFE8E6DC),
        border: Border.all(
          color: isDark
              ? (active ? const Color(0xFFFFFFFF) : const Color(0xFF3A3C48))
              : (active ? const Color(0xFF1B2B21) : const Color(0xFFC8C6BA)),
          width: active ? 1.5 : 1.0,
        ),
        image: user?.photoURL != null
            ? DecorationImage(
                image: NetworkImage(user!.photoURL!),
                fit: BoxFit.cover,
              )
            : null,
      ),
      child: user?.photoURL == null
          ? Center(
              child: Text(
                _initialsFromName(rawName),
                style: TextStyle(
                  color: isDark
                      ? (active
                          ? const Color(0xFFFFFFFF)
                          : const Color(0xFFB4B6C2))
                      : (active
                          ? const Color(0xFF1B2B21)
                          : const Color(0xFF5D6A61)),
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            )
          : null,
    );
  }

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedIndex);
    SyncService.syncCompletedTick.addListener(_markChatMedsDirty);
    DoseLogService.changesTick.addListener(_markChatMedsDirty);
    HomeScreen._activeChatOpener = _openChatWithContext;

    _walkthroughController = AppWalkthroughController(
      contextProvider: () => context,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeAutoStartTabWalkthrough(_selectedIndex);
    });
  }

  String _tabKeyForIndex(int index) {
    switch (index) {
      case 0:
        return 'home';
      case 1:
        return 'meds';
      case 2:
        return 'chat';
      case 3:
        return 'profile';
      default:
        return 'home';
    }
  }

  String _tabLabelForIndex(int index) {
    switch (index) {
      case 0:
        return 'Home';
      case 1:
        return 'Meds';
      case 2:
        return 'AI Chat';
      case 3:
        return 'Profile';
      default:
        return 'Home';
    }
  }

  List<WalkthroughStep> _stepsForTab(int index) {
    switch (index) {
      case 0:
        return [
          WalkthroughStep(
            targetKey: _wkDailyScheduleKey,
            title: 'Your Daily Routine',
            description:
                "See due doses at a glance and mark them taken right from Home.",
            borderRadius: 20,
          ),
          WalkthroughStep(
            targetKey: _wkSkinCheckKey,
            title: 'Skin Spot Check',
            description:
                'Snap or upload a skin spot for instant screening with a Grad-CAM focus map.',
            borderRadius: 18,
          ),
          WalkthroughStep(
            targetKey: _wkHealthProfileKey,
            title: 'Health Profile',
            description:
                'Keep allergies and conditions updated so prescription alerts stay accurate.',
            borderRadius: 18,
          ),
        ];
      case 1:
        return [
          WalkthroughStep(
            candidateKeys: [_wkMedsPopulatedAddRxKey, _wkMedsEmptyAddRxKey],
            title: 'Add Prescription',
            description:
                'Upload a prescription photo to auto-extract medicines and build your schedule.',
            borderRadius: 99,
          ),
          WalkthroughStep(
            targetKey: _wkMedsScheduleCardKey,
            isAvailable: () =>
                WalkthroughStep.isKeyMountedWithSize(_wkMedsScheduleCardKey),
            prepareStep: () async {
              final ctx = _wkMedsScheduleCardKey.currentContext;
              if (ctx == null || !ctx.mounted) return;
              try {
                final scrollable = Scrollable.maybeOf(ctx);
                if (scrollable != null &&
                    axisDirectionToAxis(scrollable.axisDirection) ==
                        Axis.vertical) {
                  await Scrollable.ensureVisible(
                    ctx,
                    alignment: 0.08,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                  );
                }
              } catch (_) {}
            },
            title: 'Schedule & Dose Logging',
            description:
                'Tap a dose to mark Taken, Skipped, or Missed right from your timeline.',
            borderRadius: 18,
          ),
          WalkthroughStep(
            targetKey: _wkAdherenceKey,
            isAvailable: () =>
                WalkthroughStep.isKeyMountedWithSize(_wkAdherenceKey),
            prepareStep: () async {
              if (!_medsScrollController.hasClients) return;
              if (_medsScrollController.offset <= 0.5) return;
              try {
                await _medsScrollController.animateTo(
                  0,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
              } catch (_) {}
            },
            title: 'Adherence Report',
            description:
                'Track your taken, skipped, and missed doses over time, and review your adherence trends anytime.',
            borderRadius: 18,
          ),
        ];
      case 2:
        return [
          WalkthroughStep(
            targetKey: _wkChatFilterKey,
            title: 'Topic Filter',
            description:
                'Filter guidance by Dermatology, Medications, or All topics.',
            borderRadius: 18,
          ),
          WalkthroughStep(
            targetKey: _wkChatMyMedsKey,
            title: 'My meds Toggle',
            description:
                'Turn on to let CareSense AI check your active medications.',
            borderRadius: 99,
          ),
        ];
      case 3:
        return [
          WalkthroughStep(
            targetKey: _wkProfileStatsKey,
            title: 'Your Health History',
            description:
                'Jump straight into past screenings or review your active medication count.',
            borderRadius: 18,
          ),
          WalkthroughStep(
            targetKey: _wkProfilePrefsKey,
            title: 'Records, Theme & Replay',
            description:
                'Manage reminders, switch Dark Mode, or replay this tour anytime from App Walkthrough.',
            borderRadius: 20,
          ),
        ];
      default:
        return const [];
    }
  }

  Future<void> _maybeStartTabWalkthroughAfterSettle(int tabIndex) async {
    final token = ++_walkthroughTriggerToken;
    final tabKey = _tabKeyForIndex(tabIndex);
    final userId = await WalkthroughService.currentUserId();

    final shouldShow = await WalkthroughService.shouldShowForTab(
      tabKey,
      userId: userId,
    );
    if (!shouldShow || !mounted || token != _walkthroughTriggerToken) return;
    if (_selectedIndex != tabIndex) return;

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || token != _walkthroughTriggerToken) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (!mounted || token != _walkthroughTriggerToken) return;
    if (_selectedIndex != tabIndex) return;

    await _walkthroughController.startTabTour(
      userId: userId,
      tabKey: tabKey,
      tabLabel: _tabLabelForIndex(tabIndex),
      steps: _stepsForTab(tabIndex),
    );
  }

  Future<void> _maybeAutoStartTabWalkthrough(int tabIndex) =>
      _maybeStartTabWalkthroughAfterSettle(tabIndex);

  Future<void> _replayWalkthroughFromProfile() async {
    final userId = await WalkthroughService.currentUserId();
    await WalkthroughService.resetForReplay(userId);
    if (!mounted) return;
    _walkthroughTriggerToken++;
    _walkthroughController.dismiss();

    final wasOnHome = _selectedIndex == 0;
    if (!wasOnHome) {
      HapticFeedback.selectionClick();
      setState(() => _selectedIndex = 0);
    }
    await _animateToTab(0);
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (!mounted) return;

    await _walkthroughController.startTabTour(
      userId: userId,
      tabKey: 'home',
      tabLabel: 'Home',
      steps: _stepsForTab(0),
    );
  }

  void _markChatMedsDirty() {
    _chatMedsDirty = true;
  }

  void _maybeRefreshChatIfDirty(int index) {
    if (index == 2 && _chatMedsDirty) {
      _chatMedsDirty = false;
      Future.delayed(const Duration(milliseconds: 180), () {
        if (mounted && _selectedIndex == 2) {
          setState(() => _chatRefreshToken++);
        }
      });
    }
  }

  @override
  void dispose() {
    _walkthroughController.dispose();
    _medsScrollController.dispose();
    SyncService.syncCompletedTick.removeListener(_markChatMedsDirty);
    DoseLogService.changesTick.removeListener(_markChatMedsDirty);
    _pageController.dispose();
    if (HomeScreen._activeChatOpener == _openChatWithContext) {
      HomeScreen._activeChatOpener = null;
    }
    super.dispose();
  }

  Future<void> _animateToTab(int targetIndex) async {
    if (!_pageController.hasClients) {
      _isProgrammaticJump = false;
      return;
    }
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _pageController.jumpToPage(targetIndex);
      _isProgrammaticJump = false;
      return;
    }
    _isProgrammaticJump = true;
    try {
      await _pageController.animateToPage(
        targetIndex,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } finally {
      _isProgrammaticJump = false;
    }
  }

  void _onPageChanged(int index) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_isProgrammaticJump) return;
    if (_selectedIndex != index) {
      HapticFeedback.selectionClick();
      if (_walkthroughController.isShowing) {
        _walkthroughController.dismiss();
      }
      if (index == 3) _profileRefreshToken++;
      setState(() => _selectedIndex = index);
    }
    _maybeRefreshChatIfDirty(index);
  }

  Future<void> _switchTab(int index, {bool scheduleWalkthrough = true}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final changed = _selectedIndex != index;
    if (changed) {
      HapticFeedback.selectionClick();
      if (_walkthroughController.isShowing) {
        _walkthroughController.dismiss();
      }
      if (index == 3) _profileRefreshToken++;
      setState(() => _selectedIndex = index);
    }
    await _animateToTab(index);
    if (changed && scheduleWalkthrough && mounted) {
      await _maybeStartTabWalkthroughAfterSettle(index);
    }
    _maybeRefreshChatIfDirty(index);
  }

  Future<void> _openMeds({MedFocusTarget? focusTarget}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final changed = _selectedIndex != 1;
    if (changed) {
      HapticFeedback.selectionClick();
      if (_walkthroughController.isShowing) {
        _walkthroughController.dismiss();
      }
    }
    setState(() {
      _selectedIndex = 1;
      if (focusTarget != null) {
        _medFocusTarget = MedFocusTarget(
          medicationId: focusTarget.medicationId,
          slotKey: focusTarget.slotKey,
          date: focusTarget.date,
          requestId: ++_medFocusRequestId,
        );
      }
    });
    await _animateToTab(1);
    if (changed && mounted) {
      await _maybeStartTabWalkthroughAfterSettle(1);
    }
  }

  Future<void> _openChatWithContext({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds = false,
  }) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final changed = _selectedIndex != 2;
    if (changed && _walkthroughController.isShowing) {
      _walkthroughController.dismiss();
    }
    setState(() {
      _chatInitialPrompt = prompt;
      _chatInitialCategory = category;
      _chatScreeningContext = screeningContext != null
          ? Map<String, dynamic>.from(screeningContext)
          : null;
      _chatAttachMeds = attachMeds;
      _chatRequestToken++;
      _chatRefreshToken++;
      _chatMedsDirty = false;
      _selectedIndex = 2;
    });
    await _animateToTab(2);
    if (changed && mounted) {
      await _maybeStartTabWalkthroughAfterSettle(2);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final HomePalette shellPalette = HomePalette.of(context);
    final List<Widget> pages = [
      _KeepAliveTab(
        pageController: _pageController,
        pageIndex: 0,
        child: HomeDashboard(
          palette: shellPalette,
          dailyScheduleKey: _wkDailyScheduleKey,
          skinCheckKey: _wkSkinCheckKey,
          healthProfileKey: _wkHealthProfileKey,
          onPendingCountChanged: (count) {
            if (mounted && _pendingDosesCount != count) {
              setState(() => _pendingDosesCount = count);
            }
          },
          onProfileTap: () => _switchTab(3),
          onOpenMeds: () => _openMeds(),
          onOpenMedsTarget: (target) => _openMeds(focusTarget: target),
          onOpenChat: ({prompt, attachMeds = false}) {
            if (prompt != null && prompt.isNotEmpty) {
              _openChatWithContext(prompt: prompt, attachMeds: attachMeds);
            } else {
              _switchTab(2);
            }
          },
        ),
      ),
      _KeepAliveTab(
        pageController: _pageController,
        pageIndex: 1,
        child: MedsCalendarScreen(
          focusTarget: _medFocusTarget,
          adherenceCardKey: _wkAdherenceKey,
          medsEmptyAddPrescriptionKey: _wkMedsEmptyAddRxKey,
          medsPopulatedAddPrescriptionKey: _wkMedsPopulatedAddRxKey,
          scheduleCardKey: _wkMedsScheduleCardKey,
          scrollController: _medsScrollController,
          onAskAI: ({prompt, category, attachMeds = false}) {
            _openChatWithContext(
              prompt: prompt,
              category: category,
              attachMeds: attachMeds,
            );
          },
        ),
      ),
      _KeepAliveTab(
        pageController: _pageController,
        pageIndex: 2,
        child: AIFirstAidScreen(
          initialPrompt: _chatInitialPrompt,
          initialCategory: _chatInitialCategory,
          screeningContext: _chatScreeningContext,
          attachMedsByDefault: _chatAttachMeds,
          requestToken: _chatRequestToken,
          refreshToken: _chatRefreshToken,
          filterBarKey: _wkChatFilterKey,
          chatInputKey: _wkChatInputKey,
          myMedsToggleKey: _wkChatMyMedsKey,
        ),
      ),
      _KeepAliveTab(
        pageController: _pageController,
        pageIndex: 3,
        child: ProfileScreen(
          onOpenMeds: () => _openMeds(),
          refreshToken: _profileRefreshToken,
          quickStatsKey: _wkProfileStatsKey,
          preferencesKey: _wkProfilePrefsKey,
          onStartWalkthrough: _replayWalkthroughFromProfile,
        ),
      ),
    ];

    final overlayStyle = isDark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Color(0xFF16171C),
            systemNavigationBarIconBrightness: Brightness.light,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: Color(0xFFFAF9F4),
            systemNavigationBarIconBrightness: Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          );
    SystemChrome.setSystemUIOverlayStyle(overlayStyle);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        extendBody: false,
        backgroundColor: shellPalette.canvas,
        body: NotificationListener<ScrollEndNotification>(
          onNotification: (notification) {
            if (!_isProgrammaticJump &&
                notification.metrics.axis == Axis.horizontal &&
                _pageController.hasClients) {
              final page = _pageController.page;
              if (page != null) {
                final settled = page.round().clamp(0, pages.length - 1);
                if ((page - settled).abs() < 0.05) {
                  _maybeStartTabWalkthroughAfterSettle(settled);
                }
              }
            }
            return false;
          },
          child: PageView(
            controller: _pageController,
            physics: const BouncingScrollPhysics(),
            allowImplicitScrolling: true,
            onPageChanged: _onPageChanged,
            children: pages,
          ),
        ),
        bottomNavigationBar: _DockedBottomBar(
          selectedIndex: _selectedIndex,
          pendingDosesCount: _pendingDosesCount,
          isDark: isDark,
          onTabSelected: _switchTab,
          avatarBuilder: (active) =>
              _buildNavAvatar(active: active, isDark: isDark),
        ),
      ),
    );
  }
}

/// Clean 4-block Home Dashboard using custom illustrations.
class HomeDashboard extends StatefulWidget {
  final VoidCallback onProfileTap;
  final VoidCallback onOpenMeds;
  final ValueChanged<MedFocusTarget>? onOpenMedsTarget;
  final void Function({String? prompt, bool attachMeds}) onOpenChat;
  final HomePalette? palette;
  final ValueChanged<int>? onPendingCountChanged;
  final String? displayNameOverride;
  final DateTime? nowOverride;
  final List<ScheduledDoseItem>? doseItemsOverride;
  final Map<String, dynamic>? profileOverride;
  final GlobalKey? dailyScheduleKey;
  final GlobalKey? skinCheckKey;
  final GlobalKey? healthProfileKey;

  const HomeDashboard({
    super.key,
    required this.onProfileTap,
    required this.onOpenMeds,
    this.onOpenMedsTarget,
    required this.onOpenChat,
    this.palette,
    this.onPendingCountChanged,
    this.displayNameOverride,
    this.nowOverride,
    this.doseItemsOverride,
    this.profileOverride,
    this.dailyScheduleKey,
    this.skinCheckKey,
    this.healthProfileKey,
  });

  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  HomePalette get _p => widget.palette ?? HomePalette.of(context);
  Color get _bgCanvas => _p.canvas;
  Color get _bgWhite => _p.surface;
  Color get _coral => _p.accent;
  Color get _blush => _p.accentSoft;
  Color get _navy => _p.inkPrimary;
  Color get _slate => _p.inkSecondary;
  Color get _border => _p.border;
  Color get _inputBorder => _p.border;
  Color get _success => _p.success;

  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _isScrolled = ValueNotifier<bool>(false);
  late final AnimationController _entranceController;
  List<ScheduledDoseItem> _todayItems = [];
  String? _bloodGroup;
  int _allergyCount = 0;
  String? _markingKey;
  int _localFocusNonce = 0;

  void _openMedsWithTarget({
    String? medicationId,
    String? slotKey,
    DateTime? date,
  }) {
    if (medicationId == null && slotKey == null && date == null) {
      widget.onOpenMeds();
      return;
    }
    final target = MedFocusTarget(
      medicationId: medicationId,
      slotKey: slotKey,
      date: date,
      requestId: ++_localFocusNonce,
    );
    if (widget.onOpenMedsTarget != null) {
      widget.onOpenMedsTarget!(target);
    } else {
      widget.onOpenMeds();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..forward();
    _scrollController.addListener(_onScroll);
    SyncService.syncCompletedTick.addListener(_onSyncTick);
    DoseLogService.changesTick.addListener(_onSyncTick);
    UserStorage.accountChangedTick.addListener(_onAccountChanged);
    _loadDashboardData();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _todayItems = [];
      _bloodGroup = null;
      _allergyCount = 0;
      _markingKey = null;
    });
    _loadDashboardData();
  }

  @override
  void dispose() {
    UserStorage.accountChangedTick.removeListener(_onAccountChanged);
    WidgetsBinding.instance.removeObserver(this);
    _entranceController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _isScrolled.dispose();
    SyncService.syncCompletedTick.removeListener(_onSyncTick);
    DoseLogService.changesTick.removeListener(_onSyncTick);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadDashboardData();
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final scrolled = _scrollController.offset > 8.0;
    if (scrolled != _isScrolled.value) {
      _isScrolled.value = scrolled;
    }
  }

  Widget _staggerBlock(int index, Widget child) {
    final start = (index * 45) / 420.0;
    final end = (start + 280 / 420.0).clamp(0.0, 1.0);
    final anim = CurvedAnimation(
      parent: _entranceController,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: anim,
      builder: (context, child) {
        return Opacity(
          opacity: anim.value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - anim.value)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  void _onSyncTick() {
    if (mounted) _loadDashboardData();
  }

  BoxDecoration _cardDecoration({double radius = 18}) {
    return BoxDecoration(
      color: _bgWhite,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: _border),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: _isDark ? 0.28 : 0.03),
          blurRadius: _isDark ? 16 : 12,
          offset: const Offset(0, 4),
        ),
      ],
    );
  }

  BoxDecoration _heroCardDecoration({double radius = 18}) {
    if (!_isDark) return _cardDecoration(radius: radius);
    return BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF22242C), Color(0xFF191A20)],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: const Color(0xFF30323D),
        width: 1.0,
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.38),
          blurRadius: 20,
          offset: const Offset(0, 8),
        ),
      ],
    );
  }

  Future<void> _loadDashboardData() async {
    if (widget.profileOverride != null) {
      final p = widget.profileOverride!;
      final bg = p['blood_group']?.toString().trim();
      _bloodGroup = (bg != null && bg.isNotEmpty) ? bg : null;
      _allergyCount = (p['drug_allergies'] is List)
          ? (p['drug_allergies'] as List)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
              .length
          : 0;
    } else {
      try {
        final localProfile = await SyncService.loadLocalProfile();
        final bg = localProfile['blood_group']?.toString().trim();
        _bloodGroup = (bg != null && bg.isNotEmpty) ? bg : null;
        final rawAllergies = localProfile['drug_allergies'];
        _allergyCount = (rawAllergies is List)
            ? rawAllergies
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty && e.toLowerCase() != 'none')
                .length
            : 0;
      } catch (_) {}
    }

    if (widget.doseItemsOverride != null) {
      if (mounted) {
        setState(() {
          _todayItems = List<ScheduledDoseItem>.from(widget.doseItemsOverride!);
        });
        _notifyPendingCount();
      }
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final rawMedsStr =
          prefs.getString(UserStorage.key('saved_medications')) ?? '[]';
      final decodedMeds = jsonDecode(rawMedsStr);
      final List<dynamic> meds = decodedMeds is List ? decodedMeds : [];
      final logs = await DoseLogService.getDoseLogs(lastDays: 2);
      final items = buildTodayDoseItems(meds, logs, now: widget.nowOverride);
      if (mounted) {
        setState(() => _todayItems = items);
        _notifyPendingCount();
      }
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  void _notifyPendingCount() {
    final cb = widget.onPendingCountChanged;
    if (cb == null) return;
    final pending = countActionableDoses(_todayItems, now: widget.nowOverride);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(pending);
    });
  }

  Future<void> _onRefresh() async {
    try {
      await SyncService.syncAll();
    } catch (_) {}
    await _loadDashboardData();
  }

  ScheduledDoseItem _copyItemWithStatus(ScheduledDoseItem e, String status) {
    return ScheduledDoseItem(
      medicationId: e.medicationId,
      name: e.name,
      dosage: e.dosage,
      slot: e.slot,
      slotLabel: e.slotLabel,
      doseAmount: e.doseAmount,
      time24: e.time24,
      time12: e.time12,
      scheduledFor: e.scheduledFor,
      status: status,
    );
  }

  Future<void> _recordDoseStatus(
    ScheduledDoseItem item,
    String status, {
    bool syncAndReload = true,
  }) async {
    if (widget.doseItemsOverride == null) {
      await DoseLogService.recordDoseLog(
        medicationId: item.medicationId,
        slot: item.slot,
        doseAmount: item.doseAmount,
        status: status,
        scheduledFor: item.scheduledFor,
      );
      unawaited(
        NotificationService.cancelSlotNotifications(
          medicationId: item.medicationId,
          day: item.scheduledFor,
          slot: item.slot,
        ),
      );
      if (syncAndReload) {
        unawaited(SyncService.syncAll());
        await _loadDashboardData();
      }
    } else {
      setState(() {
        _todayItems = _todayItems
            .map(
              (e) => (e.medicationId == item.medicationId &&
                      e.slot == item.slot)
                  ? _copyItemWithStatus(e, status)
                  : e,
            )
            .toList();
      });
      _notifyPendingCount();
    }
  }

  Future<void> _revertDoseStatus(
    ScheduledDoseItem item,
    String previousStatus,
  ) async {
    if (widget.doseItemsOverride == null) {
      if (previousStatus == 'taken' ||
          previousStatus == 'skipped' ||
          previousStatus == 'snoozed') {
        await DoseLogService.recordDoseLog(
          medicationId: item.medicationId,
          slot: item.slot,
          doseAmount: item.doseAmount,
          status: previousStatus,
          scheduledFor: item.scheduledFor,
        );
      } else {
        await DoseLogService.removeDoseLog(
          medicationId: item.medicationId,
          slot: item.slot,
          scheduledFor: item.scheduledFor,
        );
      }
      unawaited(SyncService.syncAll());
      await _loadDashboardData();
    } else {
      setState(() {
        _todayItems = _todayItems
            .map(
              (e) => (e.medicationId == item.medicationId &&
                      e.slot == item.slot)
                  ? _copyItemWithStatus(e, previousStatus)
                  : e,
            )
            .toList();
      });
      _notifyPendingCount();
    }
  }

  Future<void> _markDoseTaken(ScheduledDoseItem item) async {
    final key = '${item.medicationId}|${item.slot}';
    if (_markingKey == key || item.isTaken) return;
    final previousStatus = item.status;
    HapticFeedback.lightImpact();

    setState(() => _markingKey = key);
    try {
      await _recordDoseStatus(item, 'taken');
      if (mounted) {
        CareSenseToast.showUndo(
          context,
          message: 'Marked ${item.name} as taken',
          onUndo: () => unawaited(_revertDoseStatus(item, previousStatus)),
        );
      }
    } finally {
      if (mounted) setState(() => _markingKey = null);
    }
  }

  void _showQuickLogSheet(
    List<ScheduledDoseItem> slotDoses, {
    required String eyebrowText,
  }) {
    if (slotDoses.isEmpty) return;
    HapticFeedback.lightImpact();

    final first = slotDoses.first;
    final slotHeader = '${first.time12} · ${first.slotLabel}';

    // Include already-logged doses from the same (time24, slot) bucket so the
    // progress bar and LOGGED section reflect the full slot accurately.
    final slotBucket = _todayItems
        .where((e) => e.time24 == first.time24 && e.slot == first.slot)
        .toList();
    final sourceItems = slotBucket.isNotEmpty ? slotBucket : slotDoses;
    final sortedItems = List<ScheduledDoseItem>.from(sourceItems)
      ..sort((a, b) {
        if (a.isPending != b.isPending) return a.isPending ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    final itemByKey = <String, ScheduledDoseItem>{
      for (final item in sortedItems)
        '${item.medicationId}|${item.slot}': item,
    };

    final entries = sortedItems
        .map(
          (item) => QuickLogDoseEntry(
            medicationId: item.medicationId,
            name: item.name,
            dosage: item.dosage,
            slot: item.slot,
            slotLabel: item.slotLabel,
            doseAmount: item.doseAmount,
            quantityLabel: _formatReminderQty(item),
            status: item.status,
          ),
        )
        .toList();

    final revertNotifier = ValueNotifier<({String key, String status})?>(null);

    showQuickLogDoseSheet(
      context: context,
      slotHeader: slotHeader,
      initialEntries: entries,
      revertNotifier: revertNotifier,
      onLogSingle: (entry, status) async {
        final item = itemByKey[entry.key];
        if (item == null) return;
        final previousStatus = item.status;
        HapticFeedback.lightImpact();
        await _recordDoseStatus(item, status);
        itemByKey[entry.key] = _copyItemWithStatus(item, status);
        if (mounted) {
          CareSenseToast.showUndo(
            context,
            message: status == 'taken'
                ? 'Marked ${item.name} as taken'
                : 'Skipped ${item.name}',
            onUndo: () {
              itemByKey[entry.key] = _copyItemWithStatus(item, previousStatus);
              revertNotifier.value = (key: entry.key, status: previousStatus);
              unawaited(_revertDoseStatus(item, previousStatus));
            },
          );
        }
      },
      onMarkAllTaken: (pendingEntries) async {
        final toLog = pendingEntries
            .map((e) => itemByKey[e.key])
            .whereType<ScheduledDoseItem>()
            .toList();
        if (toLog.isEmpty) return;
        for (final item in toLog) {
          await _recordDoseStatus(item, 'taken', syncAndReload: false);
        }
        if (widget.doseItemsOverride == null) {
          unawaited(SyncService.syncAll());
          await _loadDashboardData();
        }
        if (mounted) {
          showCareSenseToast(
            context,
            toLog.length == 1
                ? 'Marked ${toLog.first.name} as taken'
                : 'Marked ${toLog.length} doses taken',
          );
        }
      },
    ).whenComplete(revertNotifier.dispose);
  }

  User? _safeCurrentUser() {
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  String _greetingLeadIn(DateTime d) {
    final h = d.hour;
    if (h < 12) return 'Good morning,';
    if (h < 17) return 'Good afternoon,';
    return 'Good evening,';
  }

  String _initialsFromName(String name) {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return 'C';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  String _healthProfileSubtitle() {
    final parts = <String>[];
    if (_bloodGroup != null && _bloodGroup!.isNotEmpty) {
      parts.add('Blood group $_bloodGroup');
    }
    if (_allergyCount == 1) {
      parts.add('1 allergy saved');
    } else if (_allergyCount > 1) {
      parts.add('$_allergyCount allergies saved');
    }
    if (parts.isEmpty) return 'Add blood group & allergies';
    return parts.join(' · ');
  }

  Future<void> _openScanRx() async {
    HapticFeedback.lightImpact();
    await Navigator.push(
      context,
      CareSensePageRoute(builder: (context) => const PrescriptionScreen()),
    );
    if (mounted) _loadDashboardData();
  }

  Future<void> _openSkinCheck() async {
    HapticFeedback.lightImpact();
    await Navigator.push(
      context,
      CareSensePageRoute(builder: (context) => const ScreeningScreen()),
    );
  }

  Future<void> _openHealthProfile() async {
    HapticFeedback.lightImpact();
    final updated = await Navigator.push<bool>(
      context,
      CareSensePageRoute(
        builder: (context) => const ProfileEditScreen(isEditMode: true),
      ),
    );
    if (updated == true && mounted) {
      _loadDashboardData();
    }
  }

  String _remindersSummarySubtitle(
    List<ScheduledDoseItem> items,
    DateTime now,
  ) {
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final dateLabel = '${weekdays[now.weekday - 1]}, ${months[now.month - 1]} ${now.day}';
    if (items.isEmpty) return '$dateLabel · No medicines scheduled';

    int missed = 0;
    int due = 0;
    int snoozed = 0;
    int upcoming = 0;
    for (final item in items) {
      if (item.isTaken || item.isSkipped) continue;
      if (item.isSnoozedAt(now)) {
        snoozed++;
      } else if (isDoseMissed(item.scheduledFor, now: now)) {
        missed++;
      } else if (getDoseActionWindow(item.scheduledFor, now: now) ==
          DoseActionWindow.active) {
        due++;
      } else {
        upcoming++;
      }
    }

    if (missed == 0 && due == 0 && snoozed == 0 && upcoming == 0) {
      return 'All caught up for today';
    }
    final parts = <String>[
      if (missed > 0) '$missed missed',
      if (due > 0) '$due due',
      if (snoozed > 0) '$snoozed snoozed',
      if (upcoming > 0) '$upcoming upcoming',
    ];
    return '$dateLabel · ${parts.join(', ')}';
  }

  IconData _routineSlotIcon(String slot) {
    switch (slot) {
      case 'morning':
        return Icons.wb_sunny_outlined;
      case 'afternoon':
        return Icons.light_mode_outlined;
      case 'evening':
        return Icons.wb_twilight_rounded;
      case 'night':
        return Icons.bedtime_outlined;
      default:
        return Icons.schedule_rounded;
    }
  }

  String _formatReminderQty(ScheduledDoseItem item) {
    final parsed = num.tryParse(item.doseAmount.trim());
    if (parsed != null) {
      return formatDoseQuantity(parsed, dosageText: item.dosage);
    }
    return item.doseAmount.trim();
  }

  void _showRemindersSheet() {
    HapticFeedback.lightImpact();
    final now = (widget.nowOverride ?? DateTime.now()).toLocal();
    final items = List<ScheduledDoseItem>.from(_todayItems)
      ..sort((a, b) => a.scheduledFor.compareTo(b.scheduledFor));
    final subtitle = _remindersSummarySubtitle(items, now);

    final isDark = _isDark;
    final sheetBg = isDark ? const Color(0xFF16171C) : const Color(0xFFFAFBF7);
    final sheetCardBg =
        isDark ? const Color(0xFF1C1D22) : const Color(0xFFFFFFFF);
    final sheetBorder =
        isDark ? const Color(0xFF2A2C34) : const Color(0xFFD4DAC2);
    final sheetTitle =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1F2B21);
    final sheetSub =
        isDark ? const Color(0xFF9A9AA6) : const Color(0xFF58695A);
    final sheetCloseBg =
        isDark ? const Color(0xFF1E1F25) : const Color(0xFFFFFFFF);
    final sheetCloseBorder =
        isDark ? const Color(0xFF2E303A) : const Color(0xFFD4DAC2);
    final sheetDivider =
        isDark ? const Color(0xFF2A2C34) : const Color(0xFFECEFD9);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: sheetBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) {
        final maxListHeight = MediaQuery.sizeOf(sheetCtx).height * 0.52;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: sheetBorder,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            "Today's Reminders",
                            style: TextStyle(
                              color: sheetTitle,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            subtitle,
                            style: TextStyle(
                              color: sheetSub,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    GestureDetector(
                      onTap: () => Navigator.pop(sheetCtx),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: sheetCloseBg,
                          shape: BoxShape.circle,
                          border: Border.all(color: sheetCloseBorder),
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: sheetTitle,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (items.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: sheetCardBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: sheetBorder),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "You're all caught up — no pending reminders",
                          style: TextStyle(
                            color: sheetTitle,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Scheduled medicines for today will show up here with live status.',
                          style: TextStyle(
                            color: sheetSub,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Container(
                    decoration: BoxDecoration(
                      color: sheetCardBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: sheetBorder),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: maxListHeight),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (int i = 0; i < items.length; i++) ...[
                              _buildReminderSheetRow(
                                sheetCtx: sheetCtx,
                                item: items[i],
                                now: now,
                              ),
                              if (i < items.length - 1)
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: sheetDivider,
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: isDark
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0xFF1E844E),
                                Color(0xFF16693D),
                              ],
                            ),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () {
                                Navigator.pop(sheetCtx);
                                widget.onOpenMeds();
                              },
                              child: const Center(
                                child: Text(
                                  'Open full schedule',
                                  style: TextStyle(
                                    color: Color(0xFFFFFFFF),
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        )
                      : ElevatedButton(
                          onPressed: () {
                            Navigator.pop(sheetCtx);
                            widget.onOpenMeds();
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF18241D),
                            foregroundColor: const Color(0xFFFAFBF7),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          child: const Text(
                            'Open full schedule',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildReminderSheetRow({
    required BuildContext sheetCtx,
    required ScheduledDoseItem item,
    required DateTime now,
  }) {
    final bool isMutedName = item.isTaken || item.isSkipped;
    final IconData routineIcon = _routineSlotIcon(item.slot);

    final Color badgeBg;
    final Color badgeFg;
    Color? badgeBorder;
    final IconData badgeIcon;
    final String pillLabel;
    final Color pillBg;
    final Color pillFg;
    Color? pillBorder;

    if (item.isTaken) {
      badgeBg =
          _isDark ? const Color(0xFF173325) : const Color(0xFFE7F2EC);
      badgeFg =
          _isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43);
      badgeIcon = Icons.check_rounded;
      pillLabel = 'Taken';
      pillBg = badgeBg;
      pillFg = badgeFg;
    } else if (item.isSkipped) {
      badgeBg =
          _isDark ? const Color(0xFF25262E) : const Color(0xFFF4F5EA);
      badgeFg =
          _isDark ? const Color(0xFF9A9AA6) : const Color(0xFF58695A);
      badgeIcon = routineIcon;
      pillLabel = 'Skipped';
      pillBg = badgeBg;
      pillFg =
          _isDark ? const Color(0xFF8E909E) : const Color(0xFF7D8E7E);
    } else if (item.isSnoozedAt(now)) {
      badgeBg = _isDark
          ? const Color(0xFFF5B951).withValues(alpha: 0.16)
          : const Color(0xFFFDF3E1);
      badgeFg =
          _isDark ? const Color(0xFFF5B951) : const Color(0xFF9A6316);
      badgeIcon = Icons.snooze_rounded;
      pillLabel = 'Snoozed';
      pillBg = badgeBg;
      pillFg = badgeFg;
    } else if (isDoseMissed(item.scheduledFor, now: now)) {
      pillBg = _isDark
          ? const Color(0xFFE24C5E).withValues(alpha: 0.18)
          : const Color(0xFFF9EAEA);
      pillFg =
          _isDark ? const Color(0xFFFF7585) : const Color(0xFFB84A4A);
      badgeBg =
          _isDark ? const Color(0xFF2D191C) : const Color(0xFFFDECEC);
      badgeBorder = _isDark ? const Color(0xFF52272D) : null;
      badgeFg =
          _isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
      badgeIcon = Icons.close_rounded;
      pillLabel = 'Missed';
    } else if (getDoseActionWindow(item.scheduledFor, now: now) ==
        DoseActionWindow.active) {
      badgeBg =
          _isDark ? const Color(0xFF2D191C) : const Color(0xFFFDECEC);
      badgeBorder =
          _isDark ? const Color(0xFF52272D) : const Color(0xFFF6C8C8);
      badgeFg =
          _isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
      badgeIcon = routineIcon;
      pillLabel = 'Due';
      pillBg =
          _isDark ? const Color(0xFF331B1E) : const Color(0xFFFDECEC);
      pillBorder =
          _isDark ? const Color(0xFF5A2A31) : const Color(0xFFF6C8C8);
      pillFg =
          _isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    } else {
      badgeBg =
          _isDark ? const Color(0xFF1D1F26) : const Color(0xFFF4F3EE);
      badgeFg =
          _isDark ? const Color(0xFF9A9CA8) : const Color(0xFF6E717A);
      badgeIcon = routineIcon;
      pillLabel = 'Upcoming';
      pillBg =
          _isDark ? const Color(0xFF22242C) : const Color(0xFFF0EFEA);
      pillFg =
          _isDark ? const Color(0xFF9A9CA8) : const Color(0xFF646770);
    }

    final qtyLabel = _formatReminderQty(item);
    final rowSubtitle = '${item.time12} · ${item.slotLabel} · $qtyLabel';

    return _TactileCard(
      pressedScale: 0.98,
      selectionHaptic: true,
      onTap: () {
        Navigator.pop(sheetCtx);
        _openMedsWithTarget(
          medicationId: item.medicationId,
          slotKey: item.slot,
          date: now,
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(12),
                border: badgeBorder != null
                    ? Border.all(color: badgeBorder, width: 1.0)
                    : null,
              ),
              child: Icon(badgeIcon, size: 19, color: badgeFg),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isMutedName
                          ? (_isDark
                              ? const Color(0xFF8E909E)
                              : const Color(0xFF7D8E7E))
                          : (_isDark
                              ? const Color(0xFFFFFFFF)
                              : const Color(0xFF1F2B21)),
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    rowSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _isDark
                          ? const Color(0xFF9A9AA6)
                          : const Color(0xFF58695A),
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: pillBg,
                borderRadius: BorderRadius.circular(99),
                border: pillBorder != null
                    ? Border.all(color: pillBorder, width: 1.0)
                    : null,
              ),
              child: Text(
                pillLabel,
                style: TextStyle(
                  color: pillFg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: _isDark
                  ? const Color(0xFF8E909E)
                  : const Color(0xFF9EB09F),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatar(User? user, String rawName, {double size = 42}) {
    return GestureDetector(
      onTap: widget.onProfileTap,
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: _isDark ? const Color(0xFF1E1F25) : null,
          border: Border.all(
            color: _isDark
                ? const Color(0xFF2E303A)
                : _p.accent.withValues(alpha: _p.avatarRingAlpha),
            width: _isDark ? 1.0 : 1.5,
          ),
        ),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _isDark ? const Color(0xFF1E1F25) : _blush,
            image: user?.photoURL != null
                ? DecorationImage(
                    image: NetworkImage(user!.photoURL!),
                    fit: BoxFit.cover,
                  )
                : null,
          ),
          child: user?.photoURL == null
              ? Center(
                  child: Text(
                    _initialsFromName(rawName),
                    style: TextStyle(
                      color: _isDark ? const Color(0xFFFFFFFF) : _coral,
                      fontSize: size * 0.34,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }

  Widget _buildSculptedHeader(
    DateTime now,
    User? user,
    String rawName,
    double topInset,
  ) {
    final firstName = rawName.trim().split(RegExp(r'\s+')).first;
    final hasPending = _todayItems.any((e) => e.isPending);

    return ValueListenableBuilder<bool>(
      valueListenable: _isScrolled,
      builder: (context, isScrolled, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: double.infinity,
        decoration: BoxDecoration(
          color: _isDark ? const Color(0xFF121215) : _bgWhite,
          borderRadius: _isDark
              ? BorderRadius.zero
              : const BorderRadius.vertical(bottom: Radius.circular(28)),
          border: _isDark
              ? null
              : Border(
                  bottom: BorderSide(color: _border, width: 1),
                ),
          boxShadow: _isDark
              ? (isScrolled
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : const [])
              : [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: isScrolled ? 0.08 : 0.04,
                    ),
                    blurRadius: isScrolled ? 20 : 14,
                    offset: Offset(0, isScrolled ? 8 : 5),
                  ),
                ],
        ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          // Ultra-subtle warm radial wash in top-right corner
          Positioned(
            top: -28,
            right: -36,
            child: IgnorePointer(
              child: Container(
                width: 180,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      _p.headerWashColor.withValues(alpha: _p.headerWashAlpha),
                      _p.headerWashColor.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, topInset + 12, 20, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _greetingLeadIn(now),
                        style: TextStyle(
                          color: _isDark ? const Color(0xFF9A9AA6) : _slate,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        firstName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _navy,
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.5,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // Reminders Bell Button (clean #FFFFFF fill + hairline #D4DAC2 border)
                GestureDetector(
                  onTap: _showRemindersSheet,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: _isDark
                              ? const Color(0xFF1E1F25)
                              : Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _isDark
                                ? const Color(0xFF2E303A)
                                : _border,
                          ),
                        ),
                        child: Icon(
                          Icons.notifications_none_rounded,
                          color: _isDark ? const Color(0xFFFFFFFF) : _navy,
                          size: 20,
                        ),
                      ),
                      if (hasPending)
                        Positioned(
                          top: 8,
                          right: 9,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: _coral,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _isDark
                                    ? const Color(0xFF1E1F25)
                                    : Colors.white,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // Double-Ringed Avatar
                _buildAvatar(user, rawName, size: 42),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildMissedEarlierChip(
    int count, {
    ScheduledDoseItem? earliestMissed,
    required DateTime today,
  }) {
    return GestureDetector(
      onTap: () => _openMedsWithTarget(
        medicationId: earliestMissed?.medicationId,
        slotKey: earliestMissed?.slot,
        date: today,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: _isDark
              ? const Color(0xFFE24C5E).withValues(alpha: 0.18)
              : const Color(0xFFF9EAEA),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(
          '$count missed earlier',
          style: TextStyle(
            color: _isDark ? const Color(0xFFFF7585) : const Color(0xFFB84A4A),
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildUpNextCard() {
    final now = (widget.nowOverride ?? DateTime.now()).toLocal();
    final selection = selectFeaturedDose(_todayItems, now: now);
    final nextDose = selection.dose;
    final int total = selection.totalCount;
    final int taken = selection.takenCount;

    VoidCallback cardTapAction = widget.onOpenMeds;
    if (nextDose != null) {
      cardTapAction = () => _openMedsWithTarget(
            medicationId: nextDose.medicationId,
            slotKey: nextDose.slot,
            date: now,
          );
    }

    Widget content;
    if (nextDose != null) {
      final group =
          selection.slotDoses.isNotEmpty ? selection.slotDoses : [nextDose];
      final bool isMulti = group.length >= 2;
      final isMarking =
          _markingKey == '${nextDose.medicationId}|${nextDose.slot}';
      final String titleText =
          isMulti ? '${nextDose.name} + ${group.length - 1} more' : nextDose.name;
      final String subtitle = isMulti
          ? '${nextDose.time12} · ${nextDose.slotLabel}'
          : (nextDose.dosage != null
              ? '${nextDose.dosage} · ${nextDose.time12} · ${nextDose.slotLabel}'
              : '${nextDose.time12} · ${nextDose.slotLabel}');
      final String? previewNames =
          isMulti ? group.map((e) => e.name).join(', ') : null;

      final String eyebrowText;
      final Color eyebrowColor;
      if (selection.kind == FeaturedDoseKind.snoozed) {
        final su = nextDose.snoozedUntil;
        eyebrowText = su != null
            ? 'SNOOZED · ${_formatClock12(su.hour, su.minute)}'
            : 'SNOOZED';
        eyebrowColor =
            _isDark ? const Color(0xFFF5B951) : const Color(0xFF9A6316);
      } else if (selection.kind == FeaturedDoseKind.dueNow) {
        eyebrowText = 'DUE NOW';
        eyebrowColor =
            _isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
      } else {
        eyebrowText = 'UP NEXT';
        eyebrowColor = _isDark ? const Color(0xFF9A9AA6) : _slate;
      }

      final bool showMarkTaken = selection.kind == FeaturedDoseKind.dueNow ||
          selection.kind == FeaturedDoseKind.snoozed ||
          nextDose.scheduledFor.difference(now).inMinutes <= 30;

      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                eyebrowText,
                style: TextStyle(
                  color: eyebrowColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
              if (selection.kind == FeaturedDoseKind.upNext &&
                  selection.missedEarlierCount > 0)
                _buildMissedEarlierChip(
                  selection.missedEarlierCount,
                  earliestMissed: selection.earliestMissedDose,
                  today: now,
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            titleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: _navy,
              fontSize: isMulti ? 20 : 17,
              fontWeight: isMulti ? FontWeight.w700 : FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: _isDark ? const Color(0xFFA0A1AD) : _slate,
              fontSize: 13,
            ),
          ),
          if (previewNames != null) ...[
            const SizedBox(height: 2),
            Text(
              previewNames,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _isDark ? const Color(0xFFA0A1AD) : _slate,
                fontSize: 12.5,
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (showMarkTaken)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                SizedBox(
                  height: 36,
                  child: ElevatedButton(
                    onPressed: isMulti
                        ? () => _showQuickLogSheet(
                              group,
                              eyebrowText: eyebrowText,
                            )
                        : (isMarking ? null : () => _markDoseTaken(nextDose)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          _isDark ? const Color(0xFFF4F5F7) : _p.inkPrimary,
                      foregroundColor:
                          _isDark ? const Color(0xFF121215) : _p.surface,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    child: (!isMulti && isMarking)
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _isDark
                                  ? const Color(0xFF121215)
                                  : _p.surface,
                            ),
                          )
                        : Text(
                            isMulti ? 'Log doses →' : 'Mark taken',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight:
                                  _isDark ? FontWeight.w700 : FontWeight.w600,
                            ),
                          ),
                  ),
                ),
                GestureDetector(
                  onTap: cardTapAction,
                  child: Text(
                    'Schedule →',
                    style: TextStyle(
                      color: _isDark ? const Color(0xFFB4B6C2) : _slate,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            )
          else
            GestureDetector(
              onTap: cardTapAction,
              child: Text(
                'View schedule →',
                style: TextStyle(
                  color: _isDark ? const Color(0xFF34C77B) : _p.inkPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      );
    } else if (selection.kind == FeaturedDoseKind.allCaughtUp) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                "TODAY'S MEDS",
                style: TextStyle(
                  color: _success,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
              if (selection.missedEarlierCount > 0)
                _buildMissedEarlierChip(
                  selection.missedEarlierCount,
                  earliestMissed: selection.earliestMissedDose,
                  today: now,
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            'All caught up for today',
            style: TextStyle(
              color: _navy,
              fontSize: 17,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '$taken of $total doses taken',
            style: TextStyle(color: _slate, fontSize: 13),
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: widget.onOpenMeds,
            child: Text(
              'View schedule →',
              style: TextStyle(
                color: _isDark ? const Color(0xFF34C77B) : _p.inkPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'No medicines scheduled',
            style: TextStyle(
              color: _navy,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Set up your daily meds to get timely reminders.',
            style: TextStyle(
              color: _slate,
              fontSize: 13,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: widget.onOpenMeds,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'Open Meds ',
                    style: TextStyle(color: _p.linkSecondary),
                  ),
                  TextSpan(
                    text: '→',
                    style: TextStyle(color: _p.linkArrow),
                  ),
                ],
              ),
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      );
    }

    final heroRow = Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: content),
          const SizedBox(width: 12),
          if (_isDark)
            Container(
              width: 68,
              height: 68,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF252730),
                shape: BoxShape.circle,
                border: Border.all(
                  color: const Color(0xFF32343F),
                  width: 1,
                ),
              ),
              child: Image.asset(
                'assets/images/meds_pill.png',
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) =>
                    Icon(Icons.medication_rounded, color: _coral, size: 32),
              ),
            )
          else
            Image.asset(
              'assets/images/meds_pill.png',
              width: 72,
              height: 72,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) => SizedBox(
                width: 72,
                height: 72,
                child: Icon(Icons.medication_rounded, color: _coral, size: 44),
              ),
            ),
        ],
      ),
    );

    return _TactileCard(
      onTap: cardTapAction,
      child: Container(
        width: double.infinity,
        decoration: _heroCardDecoration(radius: 18),
        child: heroRow,
      ),
    );
  }

  Widget _buildCoreToolCards() {
    return Row(
      children: [
        Expanded(
          child: _ToolCard(
            title: 'Scan Prescription',
            subtitle: 'Add meds from a photo',
            actionLabel: 'Scan →',
            actionColor: _p.linkArrow,
            titleColor: _p.inkPrimary,
            subtitleColor: _p.inkSecondary,
            assetPath: 'assets/images/rx_scan.png',
            fallbackIcon: Icons.document_scanner_rounded,
            decoration: _cardDecoration(radius: 18),
            onTap: _openScanRx,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: KeyedSubtree(
            key: widget.skinCheckKey,
            child: _ToolCard(
              title: 'Skin Spot Check',
              subtitle: 'Quick visual check',
              actionLabel: 'Check →',
              actionColor: _isDark ? const Color(0xFF34C77B) : _navy,
              titleColor: _p.inkPrimary,
              subtitleColor: _p.inkSecondary,
              assetPath: 'assets/images/skin_check.png',
              fallbackIcon: Icons.camera_alt_outlined,
              decoration: _cardDecoration(radius: 18),
              onTap: _openSkinCheck,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChatCard() {
    final chips = [
      (
        label: 'Drug interactions',
        prompt:
            'Check my current medications for possible drug interactions or allergy conflicts.',
        attachMeds: true,
      ),
      (
        label: 'Side effects',
        prompt: 'What common side effects should I watch for with my medications?',
        attachMeds: true,
      ),
      (
        label: 'Explain a report',
        prompt: 'Help me understand a medical report or prescription label.',
        attachMeds: false,
      ),
    ];

    return _TactileCard(
      selectionHaptic: true,
      onTap: () => widget.onOpenChat(),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: _cardDecoration(radius: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_isDark)
                  Container(
                    width: 56,
                    height: 56,
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: const Color(0xFF252730),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF32343F),
                        width: 1,
                      ),
                    ),
                    child: Image.asset(
                      'assets/images/health_chat.png',
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stackTrace) => Icon(
                        Icons.chat_bubble_outline_rounded,
                        color: _coral,
                        size: 26,
                      ),
                    ),
                  )
                else
                  Image.asset(
                    'assets/images/health_chat.png',
                    width: 58,
                    height: 58,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => SizedBox(
                      width: 58,
                      height: 58,
                      child: Icon(Icons.chat_bubble_outline_rounded,
                          color: _coral, size: 36),
                    ),
                  ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Have a health question?',
                      style: TextStyle(
                        color: _navy,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Ask about medicines, side effects, or reports',
                      style: TextStyle(
                        color: _slate,
                        fontSize: 12.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: _isDark ? const Color(0xFF25262E) : Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: _isDark ? const Color(0xFF32343F) : _inputBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  color: _isDark ? const Color(0xFFFFFFFF) : _p.inkMuted,
                  size: 19,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Ask CareSense anything...',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _isDark ? const Color(0xFF9A9AA6) : _slate,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chips.map((chip) {
              return _TactileCard(
                onTap: () {
                  HapticFeedback.selectionClick();
                  widget.onOpenChat(
                    prompt: chip.prompt,
                    attachMeds: chip.attachMeds,
                  );
                },
                child: Material(
                  color: _isDark ? const Color(0xFF25262E) : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: BorderSide(
                      color: _isDark ? const Color(0xFF333540) : _inputBorder,
                    ),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    highlightColor: _isDark
                        ? const Color(0xFF32343F)
                        : const Color(0xFFF3F5EC),
                    splashColor: _isDark
                        ? const Color(0xFF32343F)
                        : const Color(0xFFF3F5EC),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      widget.onOpenChat(
                        prompt: chip.prompt,
                        attachMeds: chip.attachMeds,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Text(
                        chip.label,
                        style: TextStyle(
                          color: _isDark
                              ? const Color(0xFFEAEBF0)
                              : _p.inkPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildHealthProfileStrip() {
    return _TactileCard(
      onTap: _openHealthProfile,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: _cardDecoration(radius: 18),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: _isDark
                    ? const Color(0xFF252730)
                    : Colors.white,
                shape: BoxShape.circle,
                border: Border.all(
                  color: _isDark ? Colors.transparent : _border,
                ),
              ),
              child: Icon(
                Icons.favorite_border_rounded,
                color: _isDark ? const Color(0xFF34C77B) : _p.accentDeep,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Health Profile',
                    style: TextStyle(
                      color: _navy,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    _healthProfileSubtitle(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _slate,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: _isDark ? const Color(0xFF8E909E) : _p.inkMuted,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.nowOverride ?? DateTime.now()).toLocal();
    final user = _safeCurrentUser();
    final rawName =
        widget.displayNameOverride ?? user?.displayName ?? 'Friend';
    final topInset = MediaQuery.paddingOf(context).top;

    final overlayStyle = _isDark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarColor: Color(0xFF16171C),
            systemNavigationBarIconBrightness: Brightness.light,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarColor: Color(0xFFFAF9F4),
            systemNavigationBarIconBrightness: Brightness.dark,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Container(
        color: _bgCanvas,
        child: Column(
          children: [
            // Permanently anchored to top: 0 (never detaches on overscroll / refresh)
            _buildSculptedHeader(now, user, rawName, topInset),
            // Independent scrollable body underneath with pull-to-refresh
            Expanded(
              child: RefreshIndicator(
                color: _coral,
                backgroundColor: _bgWhite,
                onRefresh: _onRefresh,
                child: ListView(
                  controller: _scrollController,
                  physics: const ClampingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                  children: [
                    _staggerBlock(
                      0,
                      RepaintBoundary(
                        child: KeyedSubtree(
                          key: widget.dailyScheduleKey,
                          child: _buildUpNextCard(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _staggerBlock(1, RepaintBoundary(child: _buildCoreToolCards())),
                    const SizedBox(height: 12),
                    _staggerBlock(2, RepaintBoundary(child: _buildChatCard())),
                    const SizedBox(height: 12),
                    _staggerBlock(
                      3,
                      RepaintBoundary(
                        child: KeyedSubtree(
                          key: widget.healthProfileKey,
                          child: _buildHealthProfileStrip(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String actionLabel;
  final Color actionColor;
  final Color titleColor;
  final Color subtitleColor;
  final String assetPath;
  final IconData fallbackIcon;
  final BoxDecoration decoration;
  final VoidCallback onTap;

  const _ToolCard({
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.actionColor,
    required this.titleColor,
    required this.subtitleColor,
    required this.assetPath,
    required this.fallbackIcon,
    required this.decoration,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _TactileCard(
      onTap: onTap,
      child: Container(
        height: 156,
        decoration: decoration,
        padding: const EdgeInsets.all(14),
        child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.18,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: subtitleColor,
                        fontSize: 12.5,
                        height: 1.25,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      actionLabel,
                      style: TextStyle(
                        color: actionColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                Positioned(
                  right: -4,
                  bottom: -6,
                  child: IgnorePointer(
                    child: Theme.of(context).brightness == Brightness.dark
                        ? Container(
                            width: 62,
                            height: 62,
                            margin: const EdgeInsets.only(right: 4, bottom: 6),
                            padding: const EdgeInsets.all(7),
                            decoration: BoxDecoration(
                              color: const Color(0xFF252730),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: const Color(0xFF32343F),
                                width: 1,
                              ),
                            ),
                            child: Image.asset(
                              assetPath,
                              fit: BoxFit.contain,
                              errorBuilder: (context, error, stackTrace) =>
                                  Icon(
                                fallbackIcon,
                                color: actionColor,
                                size: 30,
                              ),
                            ),
                          )
                        : Image.asset(
                            assetPath,
                            width: 76,
                            height: 76,
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) => Icon(
                              fallbackIcon,
                              color: actionColor,
                              size: 44,
                            ),
                          ),
                  ),
                ),
              ],
            ),
      ),
    );
  }
}

/// Keeps a tab subtree alive inside [PageView] and isolates repaints with a
/// subtle GPU-only depth scale driven directly by [pageController].
class _KeepAliveTab extends StatefulWidget {
  final PageController pageController;
  final int pageIndex;
  final Widget child;

  const _KeepAliveTab({
    required this.pageController,
    required this.pageIndex,
    required this.child,
  });

  @override
  State<_KeepAliveTab> createState() => _KeepAliveTabState();
}

class _KeepAliveTabState extends State<_KeepAliveTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final repaintedChild = RepaintBoundary(child: widget.child);
    if (disableAnimations) return repaintedChild;

    return AnimatedBuilder(
      animation: widget.pageController,
      child: repaintedChild,
      builder: (context, child) {
        final double page = widget.pageController.hasClients
            ? (widget.pageController.page ??
                widget.pageController.initialPage.toDouble())
            : widget.pageController.initialPage.toDouble();
        final double distance = (page - widget.pageIndex).abs().clamp(0.0, 1.0);
        final double scale = 1.0 - (distance * 0.025);
        return Transform.scale(
          scale: scale,
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }
}

/// Clean, edge-to-edge docked bottom navigation bar with subtle top hairline
/// and crisp indicator mark.
class _DockedBottomBar extends StatelessWidget {
  final int selectedIndex;
  final int pendingDosesCount;
  final bool isDark;
  final ValueChanged<int> onTabSelected;
  final Widget Function(bool active) avatarBuilder;

  const _DockedBottomBar({
    required this.selectedIndex,
    required this.pendingDosesCount,
    this.isDark = false,
    required this.onTabSelected,
    required this.avatarBuilder,
  });

  Widget _buildTab({
    required int index,
    required String label,
    required Widget iconWidget,
    required Color activeColor,
    required Color inactiveColor,
    required Color indicatorColor,
  }) {
    final active = selectedIndex == index;
    final textColor = active ? activeColor : inactiveColor;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: Tooltip(
          message: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTabSelected(index),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  top: 0,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 160),
                    opacity: active ? 1.0 : 0.0,
                    child: Container(
                      width: 18,
                      height: 2.5,
                      decoration: BoxDecoration(
                        color: indicatorColor,
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(99),
                        ),
                      ),
                    ),
                  ),
                ),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(height: 2),
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: Center(child: iconWidget),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.fade,
                      style: TextStyle(
                        color: textColor,
                        fontSize: 11,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        height: 1.0,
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
  }

  @override
  Widget build(BuildContext context) {
    final barBg = isDark ? const Color(0xFF16171C) : const Color(0xFFFAF9F4);
    final topBorder =
        isDark ? const Color(0xFF272933) : const Color(0xFFE5E3D8);
    final activeColor =
        isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1B2B21);
    final inactiveColor =
        isDark ? const Color(0xFF727482) : const Color(0xFF8A8D84);
    final indicatorColor =
        isDark ? const Color(0xFF2EB872) : const Color(0xFF2F6B48);

    return Container(
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          top: BorderSide(color: topBorder, width: 0.5),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 60,
          child: Row(
            children: [
              _buildTab(
                index: 0,
                label: 'Home',
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                indicatorColor: indicatorColor,
                iconWidget: Icon(
                  selectedIndex == 0
                      ? Icons.home_rounded
                      : Icons.home_outlined,
                  size: 22,
                  color: selectedIndex == 0 ? activeColor : inactiveColor,
                ),
              ),
              _buildTab(
                index: 1,
                label: 'Meds',
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                indicatorColor: indicatorColor,
                iconWidget: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      selectedIndex == 1
                          ? Icons.medication_rounded
                          : Icons.medication_outlined,
                      size: 22,
                      color: selectedIndex == 1 ? activeColor : inactiveColor,
                    ),
                    if (pendingDosesCount > 0)
                      Positioned(
                        top: -5,
                        right: -9,
                        child: Container(
                          height: 15,
                          constraints: const BoxConstraints(minWidth: 15),
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF2EB872),
                            borderRadius: BorderRadius.circular(99),
                            border: Border.all(color: barBg, width: 1.4),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            pendingDosesCount > 9 ? '9+' : '$pendingDosesCount',
                            style: const TextStyle(
                              color: Color(0xFFFFFFFF),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              height: 1.0,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              _buildTab(
                index: 2,
                label: 'Chat',
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                indicatorColor: indicatorColor,
                iconWidget: Icon(
                  selectedIndex == 2
                      ? Icons.chat_bubble_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 22,
                  color: selectedIndex == 2 ? activeColor : inactiveColor,
                ),
              ),
              _buildTab(
                index: 3,
                label: 'Profile',
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                indicatorColor: indicatorColor,
                iconWidget: avatarBuilder(selectedIndex == 3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lightweight tactile spring press wrapper with zero gesture conflict.
class _TactileCard extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;
  final bool selectionHaptic;

  const _TactileCard({
    required this.child,
    this.onTap,
    this.pressedScale = 0.97,
    this.selectionHaptic = false,
  });

  @override
  State<_TactileCard> createState() => _TactileCardState();
}

class _TactileCardState extends State<_TactileCard> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: widget.onTap == null
            ? null
            : () {
                if (widget.selectionHaptic) {
                  HapticFeedback.selectionClick();
                } else {
                  HapticFeedback.lightImpact();
                }
                widget.onTap!();
              },
        child: AnimatedScale(
          scale: _pressed ? widget.pressedScale : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}
