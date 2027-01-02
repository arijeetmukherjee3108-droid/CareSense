import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_first_aid_screen.dart';
import 'home_screen.dart';
import 'prescription_screen.dart';

/// Timezone-safe date-only check: returns true only when [selectedDate]'s
/// local calendar date is strictly after [now]'s local calendar date.
bool isFutureCalendarDate(DateTime selectedDate, {DateTime? now}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final localSelected = selectedDate.toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final selectedDay =
      DateTime(localSelected.year, localSelected.month, localSelected.day);
  return selectedDay.isAfter(today);
}

/// Immutable deep-link target instructing [MedsCalendarScreen] to switch to a
/// specific day, smoothly scroll a medicine row (or time-slot group) into view,
/// and flash a brief Sage highlight pulse.
class MedFocusTarget {
  final String? medicationId;
  final String? slotKey;
  final DateTime? date;
  final int requestId;

  const MedFocusTarget({
    this.medicationId,
    this.slotKey,
    this.date,
    required this.requestId,
  });

  String? get rowKey =>
      (medicationId != null && slotKey != null) ? '${medicationId}_$slotKey' : null;
}

class MedsCalendarScreen extends StatefulWidget {
  final void Function({
    String? prompt,
    String? category,
    bool attachMeds,
  })? onAskAI;
  final DateTime? nowOverride;
  final MedFocusTarget? focusTarget;
  final GlobalKey? adherenceCardKey;
  final GlobalKey? scanPrescriptionKey;
  final GlobalKey? medsEmptyAddPrescriptionKey;
  final GlobalKey? medsPopulatedAddPrescriptionKey;
  final GlobalKey? scheduleCardKey;
  final ScrollController? scrollController;

  const MedsCalendarScreen({
    super.key,
    this.onAskAI,
    this.nowOverride,
    this.focusTarget,
    this.adherenceCardKey,
    this.scanPrescriptionKey,
    this.medsEmptyAddPrescriptionKey,
    this.medsPopulatedAddPrescriptionKey,
    this.scheduleCardKey,
    this.scrollController,
  });

  @override
  State<MedsCalendarScreen> createState() => _MedsCalendarScreenState();
}

class _MedsCalendarScreenState extends State<MedsCalendarScreen>
    with WidgetsBindingObserver {
  static const List<String> _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  static const List<String> _shortMonths = [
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
  static const List<String> _weekdayShort = [
    'Sun',
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
  ];

  static const HomePalette _medsDark = HomePalette(
    canvas: Color(0xFF121215),
    surface: Color(0xFF1A1B21),
    border: Color(0xFF262832),
    inputFill: Color(0xFF1E2028),
    chipFill: Color(0xFF242630),
    inkPrimary: Color(0xFFFFFFFF),
    inkSecondary: Color(0xFF9A9CA8),
    inkMuted: Color(0xFF8E909E),
    datePillText: Color(0xFF9A9CA8),
    ctaFill: Color(0xFF1E844E),
    ctaText: Color(0xFFFFFFFF),
    accent: Color(0xFF34C77B),
    accentDeep: Color(0xFF34C77B),
    accentSoft: Color(0xFF1E2028),
    headerWashColor: Color(0xFF18191F),
    headerWashAlpha: 0.0,
    avatarRingAlpha: 0.25,
    navActiveLabel: Color(0xFFFFFFFF),
    navInactive: Color(0xFF8E909E),
    success: Color(0xFF4ADE80),
    warning: Color(0xFFF5B041),
    danger: Color(0xFFF87171),
    linkSecondary: Color(0xFFA8AAB8),
    linkArrow: Color(0xFF8E909E),
  );

  static const LinearGradient _dkEmeraldGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF1E844E), Color(0xFF16693D)],
  );

  bool _isDarkOf(BuildContext ctx) =>
      Theme.of(ctx).brightness == Brightness.dark;

  HomePalette _paletteOf(BuildContext ctx) =>
      _isDarkOf(ctx) ? _medsDark : HomePalette.sageWellness;

  HomePalette get _p => _paletteOf(context);
  ScrollController? _ownedScrollController;
  ScrollController get _scrollController =>
      widget.scrollController ?? (_ownedScrollController ??= ScrollController());

  DateTime get _now => (widget.nowOverride ?? DateTime.now()).toLocal();

  late DateTime _focusedDay;
  late DateTime _selectedDay;
  List<dynamic> _allMeds = [];
  List<Map<String, dynamic>> _doseLogs = [];
  bool _headerElevated = false;
  bool _hasLoadedData = false;

  final Map<String, GlobalKey> _rowKeys = {};
  final Map<String, GlobalKey> _slotKeys = {};
  int? _lastHandledFocusRequestId;
  MedFocusTarget? _pendingFocusTarget;
  String? _highlightedRowKey;
  String? _highlightedSlotKey;
  Timer? _highlightClearTimer;

  GlobalKey _rowKeyFor(String medId, String slot) =>
      _rowKeys.putIfAbsent('${medId}_$slot', GlobalKey.new);

  GlobalKey _slotKeyFor(String slot) =>
      _slotKeys.putIfAbsent(slot, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _focusedDay = _now;
    _selectedDay = _now;
    WidgetsBinding.instance.addObserver(this);
    SyncService.syncCompletedTick.addListener(_onSyncCompleted);
    DoseLogService.changesTick.addListener(_onSyncCompleted);
    UserStorage.accountChangedTick.addListener(_onAccountChanged);
    _scrollController.addListener(_onScroll);
    if (widget.focusTarget != null) {
      _queueFocusTarget(widget.focusTarget!, triggerSetState: false);
    }
    _loadData();
  }

  @override
  void didUpdateWidget(covariant MedsCalendarScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextTarget = widget.focusTarget;
    if (nextTarget != null &&
        nextTarget.requestId != _lastHandledFocusRequestId) {
      _queueFocusTarget(nextTarget, triggerSetState: true);
    }
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _allMeds = [];
      _doseLogs = [];
      _highlightedRowKey = null;
      _highlightedSlotKey = null;
      _pendingFocusTarget = null;
    });
    _loadData();
  }

  @override
  void dispose() {
    UserStorage.accountChangedTick.removeListener(_onAccountChanged);
    _highlightClearTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _ownedScrollController?.dispose();
    SyncService.syncCompletedTick.removeListener(_onSyncCompleted);
    DoseLogService.changesTick.removeListener(_onSyncCompleted);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _queueFocusTarget(
    MedFocusTarget target, {
    required bool triggerSetState,
  }) {
    _lastHandledFocusRequestId = target.requestId;
    _pendingFocusTarget = target;
    final targetDay = (target.date ?? _now).toLocal();
    final dateChanged = !_isSameDay(_selectedDay, targetDay);
    if (dateChanged) {
      if (triggerSetState && mounted) {
        setState(() {
          _selectedDay = targetDay;
          _focusedDay = targetDay;
        });
      } else {
        _selectedDay = targetDay;
        _focusedDay = targetDay;
      }
    }
    if (_hasLoadedData) {
      _schedulePendingFocusScroll();
    }
  }

  void _schedulePendingFocusScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingFocusTarget == null) return;
      final target = _pendingFocusTarget!;
      final String? rowKeyStr = target.rowKey;
      final GlobalKey? rowKey = rowKeyStr != null ? _rowKeys[rowKeyStr] : null;
      final GlobalKey? slotKey =
          target.slotKey != null ? _slotKeys[target.slotKey] : null;

      final BuildContext? targetCtx =
          rowKey?.currentContext ?? slotKey?.currentContext;
      if (targetCtx == null) {
        _pendingFocusTarget = null;
        return;
      }

      _pendingFocusTarget = null;
      final bool matchedRow = rowKey?.currentContext != null;

      Scrollable.ensureVisible(
        targetCtx,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
        alignment: 0.25,
      );

      _highlightClearTimer?.cancel();
      setState(() {
        _highlightedRowKey = matchedRow ? rowKeyStr : null;
        _highlightedSlotKey = matchedRow ? null : target.slotKey;
      });
      _highlightClearTimer = Timer(const Duration(milliseconds: 1400), () {
        if (!mounted) return;
        setState(() {
          _highlightedRowKey = null;
          _highlightedSlotKey = null;
        });
      });
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final elevated = _scrollController.offset > 8;
    if (elevated != _headerElevated && mounted) {
      setState(() => _headerElevated = elevated);
    }
  }

  void _onSyncCompleted() {
    if (mounted) {
      _loadData();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadData();
      unawaited(
        NotificationService().recheckPermissionAndReschedule(_allMeds),
      );
    }
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  DateTime _weekStart(DateTime day) {
    final local = DateTime(day.year, day.month, day.day);
    final sundayOffset = local.weekday % 7;
    return local.subtract(Duration(days: sundayOffset));
  }

  List<DateTime> _currentWeekDays() {
    final start = _weekStart(_focusedDay);
    return List.generate(7, (i) => start.add(Duration(days: i)));
  }

  void _shiftWeek(int deltaWeeks) {
    HapticFeedback.selectionClick();
    setState(() {
      _focusedDay = _focusedDay.add(Duration(days: deltaWeeks * 7));
    });
  }

  String _formatMonthYear(DateTime day) =>
      '${_monthNames[day.month - 1]} ${day.year}';

  String _formatScheduleTitle(DateTime day) {
    if (_isSameDay(day, _now)) return "Today's schedule";
    final weekday = _weekdayShort[day.weekday % 7];
    final month = _shortMonths[day.month - 1];
    return '$weekday, ${day.day} $month';
  }

  String _formatTime12(String hhmm) {
    final parts = hhmm.split(':');
    final h = int.tryParse(parts[0]) ?? 8;
    final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final suffix = h >= 12 ? 'PM' : 'AM';
    final hour12 = h % 12 == 0 ? 12 : h % 12;
    return '${hour12.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')} $suffix';
  }

  Future<void> _triggerSync({bool showToast = false}) async {
    SyncResult result;
    try {
      result = await SyncService.syncAll().timeout(
        ApiConstants.syncTimeout,
      );
    } on TimeoutException {
      SyncService.statusNotifier.value = SyncState.offline;
      result = const SyncResult(
        success: false,
        message: 'Sync timed out — saved locally.',
      );
    } catch (_) {
      SyncService.statusNotifier.value = SyncState.offline;
      result = const SyncResult(
        success: false,
        message: 'Offline — changes saved locally.',
      );
    } finally {
      if (SyncService.statusNotifier.value == SyncState.syncing) {
        SyncService.statusNotifier.value = SyncState.offline;
      }
    }
    if (!mounted) return;
    if (showToast && result.message != null) {
      showCareSenseToast(
        context,
        result.message!,
        isError: !result.success,
        aboveFab: _allMeds.isNotEmpty,
        duration: const Duration(seconds: 2),
      );
    }
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}

    final String medsJson =
        prefs.getString(UserStorage.key('saved_medications')) ?? '[]';
    final decoded = jsonDecode(medsJson);
    final List<dynamic> meds = decoded is List ? decoded : <dynamic>[];
    final logs = await DoseLogService.getDoseLogs();

    if (!mounted) return;
    setState(() {
      _allMeds = meds;
      _doseLogs = logs;
      _hasLoadedData = true;
    });
    if (_pendingFocusTarget != null) {
      _schedulePendingFocusScroll();
    }
  }

  Future<void> _deleteMedication(int index) async {
    if (index < 0 || index >= _allMeds.length) return;
    final removed = _allMeds[index];
    final String medId =
        removed is Map ? (removed['id']?.toString() ?? '') : '';
    final String medName = removed is Map
        ? (removed['name']?.toString() ?? 'this medicine')
        : 'this medicine';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final p = _paletteOf(dialogCtx);
        final isDark = _isDarkOf(dialogCtx);
        return AlertDialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.border),
          ),
          title: Text(
            'Delete $medName?',
            style: TextStyle(color: p.inkPrimary, fontWeight: FontWeight.w700),
          ),
          content: Text(
            'This will remove $medName, cancel its upcoming reminders, and remove its logs from your adherence stats.',
            style: TextStyle(color: p.inkSecondary, fontSize: 14, height: 1.35),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: p.inkSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? const Color(0xFFDC2626) : p.danger,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Delete',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _allMeds.removeAt(index);
      if (medId.isNotEmpty) {
        _doseLogs.removeWhere(
          (log) => log['medication_id']?.toString() == medId,
        );
      }
    });
    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode(_allMeds),
    );
    if (medId.isNotEmpty) {
      await prefs.setString(DoseLogService.storageKey, jsonEncode(_doseLogs));
      DoseLogService.changesTick.value++;
    }
    SyncService.syncCompletedTick.value++;
    try {
      if (removed is Map) {
        await NotificationService().cancelMedicationAlarms(removed);
      }
      await NotificationService().scheduleMedicationReminders(_allMeds);
    } catch (_) {}
    if (medId.isNotEmpty) {
      SyncService.deleteMedicationRemote(medId);
    }
    if (!mounted) return;
    showCareSenseToast(
      context,
      '$medName deleted',
      aboveFab: _allMeds.isNotEmpty,
    );
  }

  DateTime _scheduledDateTimeForSlot(DateTime day, String timeStr) {
    final parts = timeStr.split(':');
    final hour = int.tryParse(parts[0]) ?? 8;
    final minute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    return DateTime(day.year, day.month, day.day, hour, minute);
  }

  Future<void> _logDailyDose({
    required Map<String, dynamic> med,
    required String slot,
    required String doseAmount,
    required String status,
    bool isRetroactive = false,
  }) async {
    if (isFutureCalendarDate(_selectedDay, now: _now) ||
        isCalendarDateLocked(_selectedDay, now: _now)) {
      return;
    }

    final medId = med['id'].toString();
    final medName = (med['name'] ?? 'Medicine').toString().trim();
    final prevLog = _logForSlotOnDay(medId, _selectedDay, slot);
    final prevStatus = prevLog?['status']?.toString();
    final prevRetro = prevLog?['is_retroactive'] == true;

    final slotTimes = med['slot_times'] is Map
        ? Map<String, String>.from(
            (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
          )
        : NotificationService.defaultSlotTimes;
    final timeStr =
        slotTimes[slot] ?? NotificationService.defaultSlotTimes[slot]!;
    final scheduledFor = _scheduledDateTimeForSlot(_selectedDay, timeStr);

    HapticFeedback.lightImpact();
    await DoseLogService.recordDoseLog(
      medicationId: medId,
      slot: slot,
      doseAmount: doseAmount,
      status: status,
      scheduledFor: scheduledFor,
      isRetroactive: isRetroactive,
    );
    if (status == 'taken' || status == 'skipped') {
      await NotificationService.cancelSlotNotifications(
        medicationId: medId,
        day: scheduledFor,
        slot: slot,
      );
    }
    await _loadData();
    _triggerSync(showToast: false);

    if (!mounted) return;
    if (status == 'taken' || status == 'skipped') {
      CareSenseToast.showUndo(
        context,
        message: status == 'taken'
            ? 'Marked $medName as taken'
            : 'Skipped $medName',
        aboveFab: _allMeds.isNotEmpty,
        onUndo: () {
          unawaited(() async {
            if (prevStatus == 'taken' ||
                prevStatus == 'skipped' ||
                prevStatus == 'snoozed') {
              await DoseLogService.recordDoseLog(
                medicationId: medId,
                slot: slot,
                doseAmount: doseAmount,
                status: prevStatus!,
                scheduledFor: scheduledFor,
                isRetroactive: prevRetro,
              );
            } else {
              await DoseLogService.removeDoseLog(
                medicationId: medId,
                slot: slot,
                scheduledFor: scheduledFor,
              );
            }
            if (mounted) await _loadData();
            _triggerSync(showToast: false);
          }());
        },
      );
    }
  }

  Future<void> _showDoseLockedDialog() async {
    HapticFeedback.lightImpact();
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final p = _paletteOf(dialogCtx);
        final isDark = _isDarkOf(dialogCtx);
        return AlertDialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.border),
          ),
          title: Text(
            'Dose locked',
            style: TextStyle(
              color: p.inkPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            "It's been more than 3 days, so this dose can't be changed.",
            style: TextStyle(
              color: p.inkSecondary,
              fontSize: 14,
              height: 1.4,
            ),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? const Color(0xFF1E844E) : p.inkPrimary,
                foregroundColor: isDark ? Colors.white : p.surface,
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Got it',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _logSosDose(Map<String, dynamic> med) async {
    if (isFutureCalendarDate(_selectedDay)) return;

    await DoseLogService.recordDoseLog(
      medicationId: med['id'].toString(),
      slot: 'as_needed',
      doseAmount: '1',
      status: 'taken',
      scheduledFor: null,
    );
    await _loadData();
    _triggerSync(showToast: false);
    if (!mounted) return;
    showCareSenseToast(
      context,
      'Logged SOS dose for ${med['name']}',
      aboveFab: _allMeds.isNotEmpty,
      duration: const Duration(seconds: 2),
    );
  }

  Map<String, dynamic>? _logForSlotOnDay(
    String medId,
    DateTime day,
    String slot,
  ) {
    final targetKey = DoseLogService.localDateKey(day);
    for (final log in _doseLogs) {
      if (log['medication_id']?.toString() != medId) continue;
      if (log['slot']?.toString() != slot) continue;
      final ts = DateTime.tryParse(
        (log['scheduled_for'] ?? log['logged_at'] ?? '').toString(),
      );
      if (ts != null && DoseLogService.localDateKey(ts) == targetKey) {
        return log;
      }
    }
    return null;
  }

  String _formatLoggedClockTime(String? loggedAtIso) {
    if (loggedAtIso == null || loggedAtIso.isEmpty) return '';
    final dt = DateTime.tryParse(loggedAtIso);
    if (dt == null) return '';
    final local = dt.toLocal();
    final hhmm =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return _formatTime12(hhmm);
  }

  Future<void> _confirmMissedDoseAction({
    required Map<String, dynamic> med,
    required String slot,
    required String doseAmount,
    required String timeStr,
    required String targetStatus,
  }) async {
    if (isFutureCalendarDate(_selectedDay, now: _now)) return;
    if (isCalendarDateLocked(_selectedDay, now: _now)) {
      await _showDoseLockedDialog();
      return;
    }

    final String medName = (med['name'] ?? 'this medicine').toString();
    final String formattedTime = _formatTime12(timeStr);
    final bool isTake = targetStatus == 'taken';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final p = _paletteOf(dialogCtx);
        final isDark = _isDarkOf(dialogCtx);
        return AlertDialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.border),
          ),
          title: Text(
            isTake
                ? 'Mark missed dose as taken?'
                : 'Mark missed dose as skipped?',
            style: TextStyle(color: p.inkPrimary, fontWeight: FontWeight.w700),
          ),
          content: Text(
            isTake
                ? 'Did you take $medName ($formattedTime) earlier and forget to log it in the app?'
                : 'Change $medName ($formattedTime) from Missed to Skipped?',
            style: TextStyle(color: p.inkSecondary, fontSize: 14),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: Text('Cancel', style: TextStyle(color: p.inkSecondary)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? const Color(0xFF1E844E) : p.inkPrimary,
                foregroundColor: isDark ? Colors.white : p.surface,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              child: Text(isTake ? 'Yes, mark taken' : 'Yes, mark skipped'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;
    await _logDailyDose(
      med: med,
      slot: slot,
      doseAmount: doseAmount,
      status: targetStatus,
      isRetroactive: true,
    );
  }

  Future<void> _confirmChangeLoggedStatus({
    required Map<String, dynamic> med,
    required String slot,
    required String doseAmount,
    required String currentStatus,
    required bool isRetroactive,
  }) async {
    if (isFutureCalendarDate(_selectedDay, now: _now)) return;
    if (isCalendarDateLocked(_selectedDay, now: _now)) {
      await _showDoseLockedDialog();
      return;
    }

    final String nextStatus = currentStatus == 'taken' ? 'skipped' : 'taken';
    final String currentLabel = currentStatus == 'taken' ? 'Taken' : 'Skipped';
    final String nextLabel = nextStatus == 'taken' ? 'Taken' : 'Skipped';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        final p = _paletteOf(dialogCtx);
        final isDark = _isDarkOf(dialogCtx);
        return AlertDialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.border),
          ),
          title: Text(
            'Change logged status?',
            style: TextStyle(color: p.inkPrimary, fontWeight: FontWeight.w700),
          ),
          content: Text(
            'Switch this dose from $currentLabel to $nextLabel?',
            style: TextStyle(color: p.inkSecondary, fontSize: 14),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: Text('Cancel', style: TextStyle(color: p.inkSecondary)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? const Color(0xFF1E844E) : p.inkPrimary,
                foregroundColor: isDark ? Colors.white : p.surface,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              child: const Text('Confirm'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;
    await _logDailyDose(
      med: med,
      slot: slot,
      doseAmount: doseAmount,
      status: nextStatus,
      isRetroactive: isRetroactive,
    );
  }

  String? _lastSosLogTime(String medId) {
    for (final log in _doseLogs) {
      if (log['medication_id']?.toString() != medId) continue;
      if (log['slot']?.toString() != 'as_needed') continue;
      final ts = DateTime.tryParse((log['logged_at'] ?? '').toString());
      if (ts != null) {
        final local = ts.toLocal();
        final hh = local.hour.toString().padLeft(2, '0');
        final mm = local.minute.toString().padLeft(2, '0');
        return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')} $hh:$mm';
      }
    }
    return null;
  }

  Future<void> _showDoseTimingsSheet() async {
    final prefs = await SharedPreferences.getInstance();
    final initial = <String, String>{
      'morning':
          prefs.getString(UserStorage.key('morning_dose_time')) ?? '08:00',
      'afternoon':
          prefs.getString(UserStorage.key('afternoon_dose_time')) ?? '13:30',
      'evening':
          prefs.getString(UserStorage.key('evening_dose_time')) ?? '18:00',
      'night': prefs.getString(UserStorage.key('night_dose_time')) ?? '21:00',
    };
    if (!mounted) return;

    final updated = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final isDark = _isDarkOf(sheetCtx);
        final p = _paletteOf(sheetCtx);
        return Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF16171D) : p.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: isDark
                ? const Border(top: BorderSide(color: Color(0xFF262832)))
                : null,
          ),
          child: _DoseTimingsSheet(initialTimes: initial),
        );
      },
    );

    if (updated == null || !mounted) return;

    await prefs.setString(
      UserStorage.key('morning_dose_time'),
      updated['morning']!,
    );
    await prefs.setString(
      UserStorage.key('afternoon_dose_time'),
      updated['afternoon']!,
    );
    await prefs.setString(
      UserStorage.key('evening_dose_time'),
      updated['evening']!,
    );
    await prefs.setString(
      UserStorage.key('night_dose_time'),
      updated['night']!,
    );

    // Update slot_times on saved daily medications and reschedule reminders.
    final updatedMeds = _allMeds.map((raw) {
      if (raw is! Map) return raw;
      final med = Map<String, dynamic>.from(raw);
      final existingTimes = med['slot_times'] is Map
          ? Map<String, String>.from(
              (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
            )
          : <String, String>{};
      for (final entry in updated.entries) {
        existingTimes[entry.key] = entry.value;
      }
      med['slot_times'] = existingTimes;
      return med;
    }).toList();
    setState(() => _allMeds = updatedMeds);
    await prefs.setString(
      UserStorage.key('saved_medications'),
      jsonEncode(_allMeds),
    );
    try {
      await NotificationService().scheduleMedicationReminders(_allMeds);
    } catch (_) {
      NotificationService.permissionWarningNotifier.value = true;
    }

    unawaited(
      SyncService.saveUserProfile({
        'morning_dose_time': updated['morning']!,
        'afternoon_dose_time': updated['afternoon']!,
        'evening_dose_time': updated['evening']!,
        'night_dose_time': updated['night']!,
      }),
    );

    if (!mounted) return;
    showCareSenseToast(
      context,
      'Dose timings updated',
      aboveFab: _allMeds.isNotEmpty,
    );
  }

  Future<void> _showExportSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final p = _paletteOf(sheetCtx);
        final isDark = _isDarkOf(sheetCtx);
        return Container(
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF16171D) : p.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: isDark
                ? const Border(top: BorderSide(color: Color(0xFF262832)))
                : null,
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF3A3D4C) : p.border,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Export Adherence Report',
                    style: TextStyle(
                      color: p.inkPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Choose the date range to include as CSV',
                    style: TextStyle(color: p.inkSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  _buildSheetOption(
                    ctx: sheetCtx,
                    icon: Icons.date_range_rounded,
                    title: 'Last 7 days',
                    onTap: () => Navigator.pop(sheetCtx, '7d'),
                  ),
                  const SizedBox(height: 8),
                  _buildSheetOption(
                    ctx: sheetCtx,
                    icon: Icons.calendar_month_rounded,
                    title: 'Last 30 days',
                    onTap: () => Navigator.pop(sheetCtx, '30d'),
                  ),
                  const SizedBox(height: 8),
                  _buildSheetOption(
                    ctx: sheetCtx,
                    icon: Icons.history_rounded,
                    title: 'All history',
                    onTap: () => Navigator.pop(sheetCtx, 'all'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (choice == null) return;

    final int? lastDays = choice == '7d' ? 7 : (choice == '30d' ? 30 : null);
    final String rangeLabel = choice == '7d'
        ? 'Last 7 days'
        : (choice == '30d' ? 'Last 30 days' : 'All history');

    try {
      final logs = await DoseLogService.getDoseLogs(
        lastDays: lastDays,
        now: _now,
      );
      final patientName =
          FirebaseAuth.instance.currentUser?.displayName?.trim().isNotEmpty ==
                  true
              ? FirebaseAuth.instance.currentUser!.displayName!.trim()
              : 'CareSense Patient';

      final csvContent = DoseLogService.buildAdherenceCsv(
        patientName: patientName,
        medications: _allMeds,
        logs: logs,
        rangeLabel: rangeLabel,
      );

      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/caresense_adherence_$choice.csv');
      await file.writeAsString(csvContent, flush: true);

      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'text/csv')],
        subject: 'CareSense Adherence Report ($rangeLabel)',
      );
    } catch (e) {
      debugPrint('Export failed: $e');
      if (!mounted) return;
      CareSenseToast.show(
        context,
        'Could not export adherence report. Please try again.',
        isError: true,
        aboveFab: _allMeds.isNotEmpty,
      );
    }
  }

  Widget _buildSheetOption({
    required BuildContext ctx,
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    final p = _paletteOf(ctx);
    final isDark = _isDarkOf(ctx);
    return Material(
      color: isDark ? const Color(0xFF1E2028) : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isDark ? const Color(0xFF2A2C36) : p.border,
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 19, color: p.accentDeep),
              const SizedBox(width: 12),
              Text(
                title,
                style: TextStyle(
                  color: p.inkPrimary,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAddPrescription() async {
    await Navigator.push(
      context,
      CareSensePageRoute(builder: (context) => const PrescriptionScreen()),
    );
    _loadData();
  }

  Map<String, List<Map<String, dynamic>>> _categorizeMedsForDay(DateTime day) {
    final List<Map<String, dynamic>> dailyMeds = [];
    final List<Map<String, dynamic>> sosMeds = [];
    final List<Map<String, dynamic>> flaggedMeds = [];

    final compareDay = DateTime(day.year, day.month, day.day);

    for (int i = 0; i < _allMeds.length; i++) {
      final raw = _allMeds[i];
      if (raw is! Map) continue;
      final med = NotificationService.normalizeMedication(raw);
      final String scheduleType =
          (med['schedule_type'] ?? 'needs_review').toString();

      if (scheduleType == 'as_needed') {
        sosMeds.add({'index': i, ...med});
        continue;
      }

      if (scheduleType != 'daily') {
        flaggedMeds.add({'index': i, ...med});
        continue;
      }

      final startDateStr = med['start_date']?.toString();
      if (startDateStr == null || startDateStr.isEmpty) continue;

      final parsedStart = DateTime.tryParse(startDateStr);
      if (parsedStart == null) continue;
      final localStart = parsedStart.toLocal();
      final compareStart =
          DateTime(localStart.year, localStart.month, localStart.day);

      final int? duration = med['duration_days'] is int
          ? med['duration_days'] as int
          : NotificationService.parseNullableDurationDays(med['duration_days']);
      final daysDiff = compareDay.difference(compareStart).inDays;

      if (daysDiff >= 0 && (duration == null || daysDiff < duration)) {
        dailyMeds.add({
          'index': i,
          'day_number': daysDiff + 1,
          ...med,
        });
      }
    }

    return {
      'daily': dailyMeds,
      'as_needed': sosMeds,
      'flagged': flaggedMeds,
    };
  }

  bool _hasScheduledDosesOnDay(DateTime day) {
    final compareDay = DateTime(day.year, day.month, day.day);
    for (final raw in _allMeds) {
      if (raw is! Map) continue;
      final med = NotificationService.normalizeMedication(raw);
      if ((med['schedule_type'] ?? '') != 'daily') continue;
      final startDateStr = med['start_date']?.toString();
      if (startDateStr == null || startDateStr.isEmpty) continue;
      final parsedStart = DateTime.tryParse(startDateStr);
      if (parsedStart == null) continue;
      final localStart = parsedStart.toLocal();
      final compareStart =
          DateTime(localStart.year, localStart.month, localStart.day);
      final int? duration = med['duration_days'] is int
          ? med['duration_days'] as int
          : NotificationService.parseNullableDurationDays(med['duration_days']);
      final daysDiff = compareDay.difference(compareStart).inDays;
      if (daysDiff >= 0 && (duration == null || daysDiff < duration)) {
        return true;
      }
    }
    return false;
  }

  bool _hasActiveMedications() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final raw in _allMeds) {
      if (raw is! Map) continue;
      final med = NotificationService.normalizeMedication(raw);
      final duration =
          med['duration_days'] is int ? med['duration_days'] as int : null;
      final startStr = med['start_date']?.toString();
      if (duration != null &&
          duration > 0 &&
          startStr != null &&
          startStr.isNotEmpty) {
        final parsed = DateTime.tryParse(startStr);
        if (parsed != null) {
          final localStart = parsed.toLocal();
          final startDay =
              DateTime(localStart.year, localStart.month, localStart.day);
          final endDay = startDay.add(Duration(days: duration - 1));
          if (today.isAfter(endDay)) {
            continue;
          }
        }
      }
      return true;
    }
    return false;
  }

  void _openAskAIMeds() {
    final String? prompt = _hasActiveMedications()
        ? 'Summarize my active medication schedule and explain when to take each medicine.'
        : null;

    if (widget.onAskAI != null) {
      widget.onAskAI!(
        prompt: prompt,
        category: 'medication',
        attachMeds: true,
      );
      return;
    }

    final handled = HomeScreen.openChatWithContext(
      prompt: prompt,
      category: 'medication',
      attachMeds: true,
    );
    if (!handled) {
      Navigator.push(
        context,
        CareSensePageRoute(
          builder: (context) => AIFirstAidScreen(
            initialPrompt: prompt,
            initialCategory: 'medication',
            attachMedsByDefault: true,
          ),
        ),
      );
    }
  }

  Widget _buildSyncIndicator() {
    return ValueListenableBuilder<SyncState>(
      valueListenable: SyncService.statusNotifier,
      builder: (context, syncState, _) {
        final Widget icon;
        final String tooltip;
        switch (syncState) {
          case SyncState.syncing:
            icon = SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: _p.accentDeep,
              ),
            );
            tooltip = 'Syncing with cloud...';
            break;
          case SyncState.synced:
            icon = Icon(
              Icons.cloud_done_outlined,
              color: _p.accentDeep,
              size: 15,
            );
            tooltip = 'Synced — tap to refresh';
            break;
          case SyncState.offline:
            icon = Icon(
              Icons.cloud_off_rounded,
              color: _p.inkMuted,
              size: 15,
            );
            tooltip = 'Offline — tap to retry sync';
            break;
          case SyncState.idle:
            icon = Icon(
              Icons.cloud_queue_outlined,
              color: _p.accentDeep,
              size: 15,
            );
            tooltip = 'Tap to sync with cloud';
            break;
        }
        return Tooltip(
          message: tooltip,
          child: InkWell(
            onTap: syncState == SyncState.syncing
                ? null
                : () => _triggerSync(showToast: true),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: icon,
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    final isDark = _isDarkOf(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final weekDays = _currentWeekDays();
    final today = DateTime.now();

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(0, topInset + 12, 0, 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18191F) : _p.surface,
        borderRadius: isDark
            ? BorderRadius.zero
            : const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(
          bottom: BorderSide(
            color: isDark ? const Color(0xFF262832) : _p.border,
            width: 1,
          ),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black
                      .withValues(alpha: _headerElevated ? 0.07 : 0.04),
                  blurRadius: _headerElevated ? 18 : 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Medications',
                          maxLines: 1,
                          style: TextStyle(
                            color: _p.inkPrimary,
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 1),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _formatMonthYear(_selectedDay),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _p.inkSecondary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          _buildSyncIndicator(),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // Dose Timings circular button
                _TactilePress(
                  child: Tooltip(
                    message: 'Dose timings',
                    child: Material(
                      color: isDark ? const Color(0xFF22242E) : Colors.white,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: _showDoseTimingsSheet,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color:
                                  isDark ? const Color(0xFF323544) : _p.border,
                            ),
                          ),
                          child: Icon(
                            Icons.schedule_rounded,
                            size: 19,
                            color:
                                isDark ? const Color(0xFFE8EAF0) : _p.inkPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Ask AI pill
                _TactilePress(
                  child: Material(
                    color: isDark ? const Color(0xFF22242E) : Colors.white,
                    borderRadius: BorderRadius.circular(99),
                    child: InkWell(
                      onTap: _openAskAIMeds,
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        height: 38,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(
                            color:
                                isDark ? const Color(0xFF323544) : _p.border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 15,
                              color: isDark
                                  ? const Color(0xFFE8EAF0)
                                  : _p.accentDeep,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Ask AI',
                              style: TextStyle(
                                color: isDark
                                    ? const Color(0xFFE8EAF0)
                                    : _p.inkPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // 7-day horizontal date strip (swipe left/right to change week)
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v < -250) {
                _shiftWeek(1);
              } else if (v > 250) {
                _shiftWeek(-1);
              }
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: weekDays.map((day) {
                  final selected = _isSameDay(day, _selectedDay);
                  final isToday = _isSameDay(day, today);
                  final inMonth = day.month == _focusedDay.month;
                  final showDot = isToday || _hasScheduledDosesOnDay(day);

                  return Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _selectedDay = day;
                          _focusedDay = day;
                        });
                      },
                      child: Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          width: 44,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: selected
                                ? (isDark
                                    ? const Color(0xFF262834)
                                    : _p.inkPrimary)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(16),
                            border: isDark && selected
                                ? Border.all(
                                    color: const Color(0xFF3C3F50),
                                    width: 1,
                                  )
                                : null,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _weekdayShort[day.weekday % 7],
                                  style: TextStyle(
                                    color: isDark
                                        ? (selected
                                            ? const Color(0xFFD4D6E0)
                                            : const Color(0xFF7E808E))
                                        : (selected ? _p.canvas : _p.inkMuted),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${day.day}',
                                style: TextStyle(
                                  color: isDark
                                      ? (selected
                                          ? const Color(0xFFFFFFFF)
                                          : (inMonth
                                              ? const Color(0xFFD4D6E0)
                                              : const Color(0xFF5E616E)))
                                      : (selected
                                          ? _p.surface
                                          : (inMonth
                                              ? _p.inkPrimary
                                              : const Color(0xFF9EB09F))),
                                  fontSize: 15,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 4),
                              AnimatedOpacity(
                                opacity: showDot ? 1 : 0,
                                duration: const Duration(milliseconds: 180),
                                child: Container(
                                  width: 4,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? (selected
                                            ? const Color(0xFF34C77B)
                                            : (isToday
                                                ? const Color(0xFF34C77B)
                                                : const Color(0xFF6E7180)))
                                        : (selected
                                            ? _p.canvas
                                            : _p.accentDeep),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration() {
    final isDark = _isDarkOf(context);
    return BoxDecoration(
      color: _p.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: _p.border),
      boxShadow: isDark
          ? null
          : [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
    );
  }

  Widget _buildAdherenceCard(
    String pct7,
    String pct30,
    int taken,
    int skipped,
    int missed,
  ) {
    return _TactilePress(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: _cardDecoration(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Adherence',
                    style: TextStyle(
                      color: _p.inkPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                _TactilePress(
                  child: InkWell(
                    onTap: _showExportSheet,
                    borderRadius: BorderRadius.circular(99),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.description_outlined,
                            size: 15,
                            color: _p.accentDeep,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Get Report',
                            style: TextStyle(
                              color: _p.accentDeep,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _buildRateTile(value: pct7, label: '7-day rate'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildRateTile(value: pct30, label: '30-day rate'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Divider(color: _p.border.withValues(alpha: 0.7), height: 1),
            const SizedBox(height: 11),
            Row(
              children: [
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _buildCountItem(
                        color: _p.success,
                        label: 'Taken',
                        count: taken,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _buildCountItem(
                        color: _p.inkMuted,
                        label: 'Skipped',
                        count: skipped,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _buildCountItem(
                        color: _p.danger,
                        label: 'Missed',
                        count: missed,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRateTile({required String value, required String label}) {
    final isDark = _isDarkOf(context);
    return _TactilePress(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E2028) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isDark ? const Color(0xFF2A2C36) : _p.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.92, end: 1.0).animate(anim),
                  child: child,
                ),
              ),
              child: Text(
                value,
                key: ValueKey('$label-$value'),
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _p.inkSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCountItem({
    required Color color,
    required String label,
    required int count,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          '$label ',
          style: TextStyle(
            color: _p.inkSecondary,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.85, end: 1.0).animate(anim),
              child: child,
            ),
          ),
          child: Text(
            '$count',
            key: ValueKey('$label-count-$count'),
            style: TextStyle(
              color: _p.inkPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: _cardDecoration(),
      child: Column(
        children: [
          Image.asset(
            'assets/images/meds_pill.png',
            height: 64,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: _isDarkOf(context)
                    ? const Color(0xFF1E2028)
                    : Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: _p.border),
              ),
              child: Icon(
                Icons.medication_outlined,
                color: _p.accentDeep,
                size: 30,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'No doses for this day',
            style: TextStyle(
              color: _p.inkPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Scan a prescription or add a medicine to set up daily reminders.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _p.inkSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 18),
          ElevatedButton(
            key: widget.medsEmptyAddPrescriptionKey ??
                widget.scanPrescriptionKey,
            onPressed: _openAddPrescription,
            style: ElevatedButton.styleFrom(
              backgroundColor: _isDarkOf(context)
                  ? const Color(0xFF1E844E)
                  : _p.inkPrimary,
              foregroundColor: _isDarkOf(context) ? Colors.white : _p.surface,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            child: const Text(
              'Add Prescription',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  IconData _slotIcon(String slot) {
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

  String _formatDoseAmountLabel(String rawDose, String dosageStr) {
    final parsed = num.tryParse(rawDose.trim());
    if (parsed != null) {
      return formatDoseQuantity(parsed, dosageText: dosageStr);
    }
    return rawDose.trim();
  }

  List<Widget> _buildTimelineSections(
    List<Map<String, dynamic>> dayMeds,
    bool isSelectedFuture,
  ) {
    final Map<String, List<({Map<String, dynamic> med, String doseAmount, String timeStr})>>
        grouped = {
      for (final slot in NotificationService.validSlots) slot: [],
    };

    for (final med in dayMeds) {
      final slotDoses = med['slot_doses'] is Map
          ? Map<String, String>.from(
              (med['slot_doses'] as Map).map((k, v) => MapEntry('$k', '$v')),
            )
          : <String, String>{};
      final slotTimes = med['slot_times'] is Map
          ? Map<String, String>.from(
              (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
            )
          : NotificationService.defaultSlotTimes;

      for (final slot in NotificationService.validSlots) {
        if (!slotDoses.containsKey(slot)) continue;
        final timeStr =
            slotTimes[slot] ?? NotificationService.defaultSlotTimes[slot]!;
        grouped[slot]!.add((
          med: med,
          doseAmount: slotDoses[slot]!,
          timeStr: timeStr,
        ));
      }
    }

    final sections = <Widget>[];
    final nonEmptySlots = NotificationService.validSlots
        .where((s) => grouped[s]!.isNotEmpty)
        .toList();
    bool didAttachScheduleKey = false;

    for (int sIdx = 0; sIdx < nonEmptySlots.length; sIdx++) {
      final slot = nonEmptySlots[sIdx];
      final entries = grouped[slot]!;
      entries.sort((a, b) {
        final cmp = a.timeStr.compareTo(b.timeStr);
        if (cmp != 0) return cmp;
        return (a.med['name'] ?? '').toString().compareTo(
              (b.med['name'] ?? '').toString(),
            );
      });

      final String headerTimeStr = entries.first.timeStr;
      int takenCount = 0;
      for (final e in entries) {
        final log = _logForSlotOnDay(
          e.med['id'].toString(),
          _selectedDay,
          slot,
        );
        if (log?['status']?.toString() == 'taken') takenCount++;
      }
      final String progressText = takenCount == 0
          ? '0 of ${entries.length}'
          : '$takenCount / ${entries.length} taken';
      final bool isLastGroup = sIdx == nonEmptySlots.length - 1;

      final isDark = _isDarkOf(context);
      sections.add(
        Column(
          key: _slotKeyFor(slot),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Timeline slot header row
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF1E2028) : _p.surface,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color:
                                isDark ? const Color(0xFF2C2F3C) : _p.border,
                          ),
                        ),
                        child: Icon(
                          _slotIcon(slot),
                          size: 16,
                          color: isDark
                              ? const Color(0xFFD4D6E0)
                              : _p.accentDeep,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          NotificationService.formatSlotLabel(slot),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isDark
                                ? const Color(0xFFF4F5F8)
                                : _p.inkPrimary,
                            fontSize: 15.5,
                            fontWeight:
                                isDark ? FontWeight.w600 : FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color:
                              isDark ? const Color(0xFF1E2028) : _p.accentSoft,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          _formatTime12(headerTimeStr),
                          style: TextStyle(
                            color: isDark
                                ? const Color(0xFFA8AAB8)
                                : _p.accentDeep,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    alignment: Alignment.centerRight,
                    children: [
                      ...previousChildren,
                      ?currentChild,
                    ],
                  ),
                  child: Text(
                    progressText,
                    key: ValueKey('slot-prog-$slot-$progressText'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color:
                          isDark ? const Color(0xFF8E909E) : _p.inkSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            // Left rail + unified slot card
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 30,
                    child: Center(
                      child: Container(
                        width: 2,
                        color: isLastGroup
                            ? _p.border.withValues(alpha: 0.55)
                            : _p.border,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: 8,
                        bottom: isLastGroup ? 6 : 16,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (int i = 0; i < entries.length; i++) ...[
                            Builder(
                              builder: (_) {
                                final card = _TactilePress(
                                  child: _buildTimelineMedRow(
                                    med: entries[i].med,
                                    slot: slot,
                                    doseAmount: entries[i].doseAmount,
                                    timeStr: entries[i].timeStr,
                                    isSelectedFuture: isSelectedFuture,
                                    isSlotHighlighted:
                                        _highlightedSlotKey == slot,
                                  ),
                                );
                                if (!didAttachScheduleKey &&
                                    widget.scheduleCardKey != null) {
                                  didAttachScheduleKey = true;
                                  return KeyedSubtree(
                                    key: widget.scheduleCardKey,
                                    child: card,
                                  );
                                }
                                return card;
                              },
                            ),
                            if (i < entries.length - 1)
                              const SizedBox(height: 10),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return sections;
  }

  Widget _buildTimelineMedRow({
    required Map<String, dynamic> med,
    required String slot,
    required String doseAmount,
    required String timeStr,
    required bool isSelectedFuture,
    bool isSlotHighlighted = false,
  }) {
    final medId = med['id'].toString();
    final dosageStr = (med['dosage'] ?? '').toString();
    final meal = NotificationService.formatMealTiming(
      (med['meal_timing'] ?? 'any').toString(),
    );
    final int? duration =
        med['duration_days'] is int ? med['duration_days'] as int : null;
    final int dayNum = med['day_number'] is int ? med['day_number'] as int : 1;
    final progressText = (duration != null && duration > 0)
        ? 'Day $dayNum of $duration'
        : 'Daily';
    final metaParts = [
      if (dosageStr.isNotEmpty) dosageStr,
      if (meal.isNotEmpty) meal,
      progressText,
    ];
    final qtyLabel = _formatDoseAmountLabel(doseAmount, dosageStr);

    final slotLog = _logForSlotOnDay(medId, _selectedDay, slot);
    final status = slotLog?['status']?.toString();
    final bool isFinalized = status == 'taken' || status == 'skipped';
    final scheduledFor = _scheduledDateTimeForSlot(_selectedDay, timeStr);
    final bool isSnoozed = isSnoozeActive(slotLog, scheduledFor, _now);
    final actionWindow = getDoseActionWindow(scheduledFor, now: _now);
    final bool isLocked =
        !isSelectedFuture && isCalendarDateLocked(_selectedDay, now: _now);
    final bool isUpcoming = !isFinalized &&
        !isSnoozed &&
        !isSelectedFuture &&
        !isLocked &&
        actionWindow == DoseActionWindow.upcoming;
    final bool isMissed = !isFinalized &&
        !isSelectedFuture &&
        ((actionWindow == DoseActionWindow.missed && !isSnoozed) || isLocked);
    final bool isRetroactiveLog = slotLog?['is_retroactive'] == true ||
        (slotLog != null &&
            slotLog.containsKey('taken_at') &&
            slotLog['taken_at'] == null);
    final DateTime unlockAt =
        scheduledFor.subtract(const Duration(minutes: 30));
    final String unlockTimeStr = _formatTime12(
      '${unlockAt.hour.toString().padLeft(2, '0')}:${unlockAt.minute.toString().padLeft(2, '0')}',
    );
    final String clockStr = isRetroactiveLog
        ? ''
        : _formatLoggedClockTime(
            (slotLog?['taken_at'] ?? slotLog?['logged_at'])?.toString(),
          );
    final String snoozeClockStr = _formatLoggedClockTime(
      slotLog?['snoozed_until']?.toString(),
    );

    final isDark = _isDarkOf(context);
    final bool isHighlightedRow = _highlightedRowKey == '${medId}_$slot';
    final Color railColor = status == 'taken'
        ? (isDark ? const Color(0xFF2EB872) : const Color(0xFF2D8A56))
        : isMissed
            ? (isDark ? const Color(0xFFE0525E) : const Color(0xFFD1434B))
            : status == 'skipped'
                ? (isDark ? const Color(0xFF5A5E70) : const Color(0xFFA8A69C))
                : (isDark ? const Color(0xFF3A3E4E) : const Color(0xFFD4D2C7));
    final Widget rowColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Top line: Medicine name + quantity chip + delete button
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    (med['name'] ?? 'Unknown').toString(),
                    style: TextStyle(
                      color: _p.inkPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF282B36) : _p.accentSoft,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      qtyLabel,
                      style: TextStyle(
                        color:
                            isDark ? const Color(0xFFDCE0EA) : _p.inkPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: 'Delete medication',
              child: InkWell(
                onTap: () => _deleteMedication(med['index'] as int),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.delete_outline_rounded,
                    color: isDark ? const Color(0xFF7E8190) : _p.inkMuted,
                    size: 18,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // Metadata line
        Text(
          metaParts.join(' · '),
          style: TextStyle(
            color: _p.inkSecondary,
            fontSize: 12.5,
          ),
        ),
        const SizedBox(height: 12),
        // Bottom status/action row
        Row(
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: Align(
                  key: ValueKey(
                    'status-$medId-$slot-$status-${isLocked ? 'lock' : (isUpcoming ? 'up' : (isMissed ? 'miss' : 'act'))}',
                  ),
                  alignment: Alignment.centerLeft,
                  child: (isFinalized ||
                          isSelectedFuture ||
                          isMissed ||
                          isSnoozed)
                      ? _buildDoseStatusPill(
                          status: isMissed ? 'missed' : status,
                          clockStr: isSnoozed ? snoozeClockStr : clockStr,
                          isFuture: isSelectedFuture,
                          isLocked: isLocked,
                        )
                      : (isUpcoming
                          ? Text(
                              'Available at $unlockTimeStr',
                              style: TextStyle(
                                color: isDark
                                    ? const Color(0xFF9A9CA8)
                                    : _p.inkMuted,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            )
                          : const SizedBox.shrink()),
                ),
              ),
            ),
            const SizedBox(width: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.92, end: 1.0).animate(anim),
                  child: child,
                ),
              ),
              child: isFinalized
                  ? (isLocked
                      ? SizedBox.shrink(
                          key: ValueKey('final-locked-$medId-$slot'),
                        )
                        : (!isSelectedFuture
                            ? _TactilePress(
                                key: ValueKey('final-$medId-$slot-$status'),
                                child: TextButton(
                                  onPressed: () => _confirmChangeLoggedStatus(
                                    med: med,
                                    slot: slot,
                                    doseAmount: doseAmount,
                                    currentStatus: status!,
                                    isRetroactive:
                                        actionWindow == DoseActionWindow.missed,
                                  ),
                                  style: TextButton.styleFrom(
                                    foregroundColor: isDark
                                        ? const Color(0xFFA8AAB8)
                                        : _p.accentDeep,
                                    minimumSize: Size.zero,
                                    padding: const EdgeInsets.fromLTRB(
                                      8,
                                      6,
                                      4,
                                      6,
                                    ),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Text(
                                    'Change',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              )
                            : SizedBox.shrink(
                                key: ValueKey('final-future-$medId-$slot'),
                              )))
                    : (!isSelectedFuture
                        ? Row(
                            key: ValueKey(
                              'actions-$medId-$slot-${isLocked ? 'lock' : (isUpcoming ? 'up' : (isMissed ? 'miss' : 'act'))}',
                            ),
                            mainAxisSize: MainAxisSize.min,
                            children: isLocked
                                ? [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 13,
                                        vertical: 7,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF1E2028)
                                            : const Color(0xFFF3F5EC),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        border: isDark
                                            ? null
                                            : Border.all(
                                                color:
                                                    const Color(0xFFE2E6D6),
                                              ),
                                      ),
                                      child: Text(
                                        'Take',
                                        style: TextStyle(
                                          color: isDark
                                              ? const Color(0xFF5E616E)
                                              : const Color(0xFF9EB09F),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF181920)
                                            : const Color(0xFFF3F5EC),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        border: Border.all(
                                          color: isDark
                                              ? const Color(0xFF242630)
                                              : const Color(0xFFE2E6D6),
                                        ),
                                      ),
                                      child: Text(
                                        'Skip',
                                        style: TextStyle(
                                          color: isDark
                                              ? const Color(0xFF555866)
                                              : const Color(0xFF9EB09F),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ]
                                : [
                                    _TactilePress(
                                      child: Material(
                                        color: isDark
                                            ? (isUpcoming
                                                ? const Color(0xFF1E2028)
                                                : (isMissed
                                                    ? const Color(0xFF173325)
                                                    : const Color(0xFF1E844E)))
                                            : (isUpcoming
                                                ? const Color(0xFFF3F5EC)
                                                : (isMissed
                                                    ? _p.accentSoft
                                                    : _p.inkPrimary)),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        child: InkWell(
                                          onTap: isUpcoming
                                              ? null
                                              : () => isMissed
                                                  ? _confirmMissedDoseAction(
                                                      med: med,
                                                      slot: slot,
                                                      doseAmount: doseAmount,
                                                      timeStr: timeStr,
                                                      targetStatus: 'taken',
                                                    )
                                                  : _logDailyDose(
                                                      med: med,
                                                      slot: slot,
                                                      doseAmount: doseAmount,
                                                      status: 'taken',
                                                    ),
                                          borderRadius:
                                              BorderRadius.circular(99),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 13,
                                              vertical: 7,
                                            ),
                                            decoration: isUpcoming
                                                ? (isDark
                                                    ? null
                                                    : BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(99),
                                                        border: Border.all(
                                                          color: const Color(
                                                              0xFFE2E6D6),
                                                        ),
                                                      ))
                                                : (isMissed
                                                    ? BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(99),
                                                        border: Border.all(
                                                          color: isDark
                                                              ? const Color(
                                                                  0xFF246148)
                                                              : const Color(
                                                                  0xFFC8D0B6),
                                                        ),
                                                      )
                                                    : null),
                                            child: Text(
                                              'Take',
                                              style: TextStyle(
                                                color: isDark
                                                    ? (isUpcoming
                                                        ? const Color(
                                                            0xFF5E616E)
                                                        : (isMissed
                                                            ? const Color(
                                                                0xFF4ADE80)
                                                            : Colors.white))
                                                    : (isUpcoming
                                                        ? const Color(
                                                            0xFF9EB09F)
                                                        : (isMissed
                                                            ? _p.accentDeep
                                                            : _p.surface)),
                                                fontSize: 12,
                                                fontWeight:
                                                    (isMissed || isUpcoming)
                                                        ? FontWeight.w600
                                                        : FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    _TactilePress(
                                      child: Material(
                                        color: isDark
                                            ? (isUpcoming
                                                ? const Color(0xFF181920)
                                                : const Color(0xFF1F212A))
                                            : (isUpcoming
                                                ? const Color(0xFFF3F5EC)
                                                : (isMissed
                                                    ? _p.surface
                                                    : Colors.white)),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        child: InkWell(
                                          onTap: isUpcoming
                                              ? null
                                              : () => isMissed
                                                  ? _confirmMissedDoseAction(
                                                      med: med,
                                                      slot: slot,
                                                      doseAmount: doseAmount,
                                                      timeStr: timeStr,
                                                      targetStatus: 'skipped',
                                                    )
                                                  : _logDailyDose(
                                                      med: med,
                                                      slot: slot,
                                                      doseAmount: doseAmount,
                                                      status: 'skipped',
                                                    ),
                                          borderRadius:
                                              BorderRadius.circular(99),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 11,
                                              vertical: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                              border: Border.all(
                                                color: isDark
                                                    ? (isUpcoming
                                                        ? const Color(
                                                            0xFF242630)
                                                        : const Color(
                                                            0xFF333645))
                                                    : (isUpcoming
                                                        ? const Color(
                                                            0xFFE2E6D6)
                                                        : _p.border),
                                              ),
                                            ),
                                            child: Text(
                                              'Skip',
                                              style: TextStyle(
                                                color: isDark
                                                    ? (isUpcoming
                                                        ? const Color(
                                                            0xFF555866)
                                                        : const Color(
                                                            0xFFC8CAD6))
                                                    : (isUpcoming
                                                        ? const Color(
                                                            0xFF9EB09F)
                                                        : (isMissed
                                                            ? _p.inkMuted
                                                            : _p.inkPrimary)),
                                                fontSize: 12,
                                                fontWeight: isMissed
                                                    ? FontWeight.w500
                                                    : FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                          )
                        : SizedBox.shrink(
                            key: ValueKey('future-$medId-$slot'),
                          )),
            ),
          ],
        ),
      ],
    );

    final Widget rowContent = AnimatedContainer(
      key: _rowKeyFor(medId, slot),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: isDark
            ? (isHighlightedRow
                ? const Color(0xFF1F2D25)
                : const Color(0xFF1E2029))
            : (isHighlightedRow
                ? const Color(0xFFECEFD9)
                : const Color(0xFFFFFFFF)),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (isHighlightedRow || isSlotHighlighted)
              ? (isDark ? const Color(0xFF34C77B) : const Color(0xFF4D6B4B))
              : (isDark ? const Color(0xFF303342) : const Color(0xFFE4E2D8)),
          width: (isHighlightedRow || isSlotHighlighted) ? 1.5 : 1.0,
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0D18241D),
                  blurRadius: 10,
                  spreadRadius: 0,
                  offset: Offset(0, 3),
                ),
              ],
      ),
      child: Stack(
        children: [
          Positioned(
            left: 7,
            top: 14,
            bottom: 14,
            child: Container(
              width: 3,
              decoration: BoxDecoration(
                color: railColor,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 16, 14),
            child: rowColumn,
          ),
        ],
      ),
    );

    if (isLocked) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _showDoseLockedDialog,
        child: rowContent,
      );
    }
    return rowContent;
  }

  Widget _buildDoseStatusPill({
    required String? status,
    required String clockStr,
    required bool isFuture,
    bool isLocked = false,
  }) {
    final String label;
    final Color bg;
    final Color fg;

    final isDark = _isDarkOf(context);
    if (isFuture && status == null) {
      label = 'Upcoming';
      bg = isDark ? const Color(0xFF1E2028) : _p.accentSoft;
      fg = isDark ? const Color(0xFF9A9CA8) : _p.inkMuted;
    } else if (status == 'taken') {
      label = clockStr.isNotEmpty ? 'Taken at $clockStr' : 'Taken';
      bg = isDark ? const Color(0xFF173325) : _p.accentSoft;
      fg = isDark ? const Color(0xFF4ADE80) : _p.success;
    } else if (status == 'snoozed') {
      label = clockStr.isNotEmpty ? 'Snoozed · $clockStr' : 'Snoozed';
      bg = isDark ? const Color(0xFF2B2114) : const Color(0xFFFDF3E1);
      fg = isDark ? const Color(0xFFF5B041) : const Color(0xFF9A6316);
    } else if (status == 'skipped') {
      label = 'Skipped';
      bg = isDark ? const Color(0xFF242630) : const Color(0xFFF1F3EA);
      fg = isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary;
    } else if (status == 'missed') {
      label = 'Missed';
      bg = isDark ? const Color(0xFF331B1E) : const Color(0xFFF9EAEA);
      fg = isDark ? const Color(0xFFF87171) : _p.danger;
    } else {
      label = 'Pending';
      bg = isDark ? const Color(0xFF1E2028) : _p.accentSoft;
      fg = isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (isLocked) ...[
            const SizedBox(width: 5),
            Icon(
              Icons.lock_outline_rounded,
              size: 12,
              color: fg.withValues(alpha: 0.75),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final summary7 = DoseLogService.computeAdherenceSummary(
      _allMeds,
      _doseLogs,
      days: 7,
      now: _now,
    );
    final summary30 = DoseLogService.computeAdherenceSummary(
      _allMeds,
      _doseLogs,
      days: 30,
      now: _now,
    );
    final pct7 = summary7.adherencePercent == null
        ? '—'
        : '${summary7.adherencePercent!.toStringAsFixed(0)}%';
    final pct30 = summary30.adherencePercent == null
        ? '—'
        : '${summary30.adherencePercent!.toStringAsFixed(0)}%';

    final categorized = _categorizeMedsForDay(_selectedDay);
    final dayMeds = categorized['daily'] ?? [];
    final sosMeds = categorized['as_needed'] ?? [];
    final flaggedMeds = categorized['flagged'] ?? [];
    final bool isSelectedFuture =
        isFutureCalendarDate(_selectedDay, now: _now);
    final bool isEmpty =
        dayMeds.isEmpty && sosMeds.isEmpty && flaggedMeds.isEmpty;

    int totalSlots = 0;
    int takenSlots = 0;
    for (final med in dayMeds) {
      final slotDoses = med['slot_doses'] is Map ? med['slot_doses'] as Map : {};
      final medId = med['id'].toString();
      for (final slot in NotificationService.validSlots) {
        if (!slotDoses.containsKey(slot)) continue;
        totalSlots++;
        final log = _logForSlotOnDay(medId, _selectedDay, slot);
        if (log?['status']?.toString() == 'taken') takenSlots++;
      }
    }
    final String counterText =
        totalSlots == 0 ? '0 scheduled' : '$takenSlots / $totalSlots taken';

    final isDark = _isDarkOf(context);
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

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: _p.canvas,
        floatingActionButton: isEmpty
            ? null
            : (isDark
                ? DecoratedBox(
                    key: widget.medsPopulatedAddPrescriptionKey ??
                        widget.scanPrescriptionKey,
                    decoration: BoxDecoration(
                      gradient: _dkEmeraldGradient,
                      borderRadius: BorderRadius.circular(99),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 14,
                          offset: Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: _openAddPrescription,
                        borderRadius: BorderRadius.circular(99),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 14,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.document_scanner_outlined,
                                size: 18,
                                color: Colors.white,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'Add Prescription',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                : FloatingActionButton.extended(
                    key: widget.medsPopulatedAddPrescriptionKey ??
                        widget.scanPrescriptionKey,
                    onPressed: _openAddPrescription,
                    backgroundColor: _p.inkPrimary,
                    foregroundColor: _p.surface,
                    elevation: 4,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99),
                    ),
                    icon: const Icon(
                      Icons.document_scanner_outlined,
                      size: 18,
                    ),
                    label: const Text(
                      'Add Prescription',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )),
        body: Column(
          children: [
            _buildHeader(context),
            ValueListenableBuilder<bool>(
              valueListenable: NotificationService.permissionWarningNotifier,
              builder: (_, showWarning, _) {
                if (!showWarning) return const SizedBox.shrink();
                return CareSenseNotificationBanner(
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  title: 'Notifications paused',
                  subtitle: "Enable reminders so you don't miss doses",
                  actionLabel: 'Enable',
                  onAction: () => unawaited(() async {
                    final enabled = await NotificationService()
                        .requestOrOpenNotificationSettings();
                    if (enabled) {
                      await NotificationService().scheduleMedicationReminders(
                        _allMeds,
                        promptIfDenied: false,
                      );
                    }
                  }()),
                  onDismiss: NotificationService.dismissPermissionWarning,
                );
              },
            ),
            Expanded(
              child: RefreshIndicator(
                color: _p.accent,
                backgroundColor: _p.surface,
                onRefresh: () async {
                  await _triggerSync();
                  await _loadData();
                },
                child: SingleChildScrollView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(
                    parent: ClampingScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 76),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                    KeyedSubtree(
                      key: widget.adherenceCardKey,
                      child: _buildAdherenceCard(
                        pct7,
                        pct30,
                        summary30.takenDoses,
                        summary30.skippedDoses,
                        summary30.missedDoses,
                      ),
                    ),

                    const SizedBox(height: 18),

                    // Section header
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _formatScheduleTitle(_selectedDay),
                            style: TextStyle(
                              color: _p.inkPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _p.surface,
                            borderRadius: BorderRadius.circular(99),
                            border: Border.all(color: _p.border),
                          ),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            transitionBuilder: (child, anim) => FadeTransition(
                              opacity: anim,
                              child: ScaleTransition(
                                scale: Tween<double>(begin: 0.92, end: 1.0)
                                    .animate(anim),
                                child: child,
                              ),
                            ),
                            child: Text(
                              counterText,
                              key: ValueKey(counterText),
                              style: TextStyle(
                                color: _p.inkSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    if (isSelectedFuture && !isEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: _p.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: _p.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.schedule_rounded,
                              size: 16,
                              color: _p.inkMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Upcoming date — logging unlocks on this date.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: _p.inkSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (isEmpty) _buildEmptyState(),

                    if (dayMeds.isNotEmpty)
                      ..._buildTimelineSections(dayMeds, isSelectedFuture),

                    if (sosMeds.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 10),
                        child: Text(
                          'As needed (SOS)',
                          style: TextStyle(
                            color: _p.inkPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      ...sosMeds.map((med) {
                        final medId = med['id'].toString();
                        final dosageStr = (med['dosage'] ?? '').toString();
                        final meal = NotificationService.formatMealTiming(
                          (med['meal_timing'] ?? 'any').toString(),
                        );
                        final lastLog = _lastSosLogTime(medId);
                        final subtitle = [
                          if (dosageStr.isNotEmpty) dosageStr,
                          'SOS / PRN',
                          if (meal.isNotEmpty) meal,
                        ].join(' • ');

                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: _cardDecoration(),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color:
                                          _p.warning.withValues(alpha: 0.14),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.healing_outlined,
                                      color: _p.warning,
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          (med['name'] ?? 'Unknown').toString(),
                                          style: TextStyle(
                                            color: _p.inkPrimary,
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          subtitle,
                                          style: TextStyle(
                                            color: _p.inkSecondary,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      color: _p.inkMuted,
                                      size: 20,
                                    ),
                                    onPressed: () =>
                                        _deleteMedication(med['index'] as int),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 32,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      lastLog != null
                                          ? 'Last logged: $lastLog'
                                          : 'No doses logged yet',
                                      style: TextStyle(
                                        color: _p.inkSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ElevatedButton.icon(
                                    onPressed: isSelectedFuture
                                        ? null
                                        : () => _logSosDose(med),
                                    icon: const Icon(Icons.add_task, size: 15),
                                    label: const Text(
                                      'Log Dose',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: isDark
                                          ? const Color(0xFF1E844E)
                                          : _p.inkPrimary,
                                      foregroundColor:
                                          isDark ? Colors.white : _p.surface,
                                      disabledBackgroundColor: _p.border,
                                      disabledForegroundColor: _p.inkMuted,
                                      elevation: 0,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      minimumSize: Size.zero,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }),
                    ],

                    if (flaggedMeds.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 10),
                        child: Text(
                          'Needs manual review',
                          style: TextStyle(
                            color: _p.warning,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      ...flaggedMeds.map((med) {
                        final dosageStr = (med['dosage'] ?? '').toString();
                        final note = (med['warning_note'] ??
                                med['schedule_type'] ??
                                'Needs review')
                            .toString();
                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: _cardDecoration(),
                          child: Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: _p.danger.withValues(alpha: 0.12),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.warning_amber_rounded,
                                  color: _p.danger,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      (med['name'] ?? 'Unknown').toString(),
                                      style: TextStyle(
                                        color: _p.inkPrimary,
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      dosageStr.isNotEmpty
                                          ? '$dosageStr • $note'
                                          : note,
                                      style: TextStyle(
                                        color: _p.inkSecondary,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  color: _p.inkMuted,
                                  size: 20,
                                ),
                                onPressed: () =>
                                    _deleteMedication(med['index'] as int),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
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

class _DoseTimingsSheet extends StatefulWidget {
  final Map<String, String> initialTimes;

  const _DoseTimingsSheet({
    required this.initialTimes,
  });

  @override
  State<_DoseTimingsSheet> createState() => _DoseTimingsSheetState();
}

class _DoseTimingsSheetState extends State<_DoseTimingsSheet> {
  late Map<String, String> _times;
  String? _rangeError;

  @override
  void initState() {
    super.initState();
    _times = {};
    for (final entry in widget.initialTimes.entries) {
      final parsed = _parseTime(entry.value);
      _times[entry.key] = _format24(clampTimeToSlot(entry.key, parsed));
    }
  }

  TimeOfDay _parseTime(String hhmm) {
    final parts = hhmm.split(':');
    final h = int.tryParse(parts[0]) ?? 8;
    final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    return TimeOfDay(hour: h, minute: m);
  }

  String _format24(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String _format12(String hhmm) {
    final t = _parseTime(hhmm);
    final suffix = t.hour >= 12 ? 'PM' : 'AM';
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${h12.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} $suffix';
  }

  Future<void> _pick(String slot) async {
    final range = kDoseSlotRanges[slot]!;
    final current =
        clampTimeToSlot(slot, _parseTime(_times[slot] ?? range.defaultTime24));

    final picked = await showTimePicker(
      context: context,
      initialTime: current,
      initialEntryMode: TimePickerEntryMode.dial,
      helpText: '${range.label} · ${range.rangeLabel}',
      builder: (pickerCtx, child) {
        final isDark = Theme.of(pickerCtx).brightness == Brightness.dark;
        final p = isDark
            ? _MedsCalendarScreenState._medsDark
            : HomePalette.sageWellness;
        final surface = isDark ? const Color(0xFF1A1B21) : p.surface;
        final chipBg = isDark ? const Color(0xFF242630) : p.accentSoft;
        final accent = isDark ? const Color(0xFF1E844E) : p.inkPrimary;
        final onAccent = isDark ? Colors.white : p.surface;
        final textPrimary = isDark ? Colors.white : p.inkPrimary;
        final textSecondary =
            isDark ? const Color(0xFF9A9CA8) : p.inkSecondary;

        return Theme(
          data: Theme.of(pickerCtx).copyWith(
            colorScheme: isDark
                ? ColorScheme.dark(
                    primary: accent,
                    onPrimary: onAccent,
                    surface: surface,
                    onSurface: textPrimary,
                  )
                : ColorScheme.light(
                    primary: p.inkPrimary,
                    onPrimary: p.surface,
                    surface: p.surface,
                    onSurface: p.inkPrimary,
                  ),
            timePickerTheme: TimePickerThemeData(
              backgroundColor: surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              dialBackgroundColor: chipBg,
              dialHandColor: accent,
              dialTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? onAccent
                    : textPrimary,
              ),
              hourMinuteColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? accent
                    : chipBg,
              ),
              hourMinuteTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? onAccent
                    : textPrimary,
              ),
              dayPeriodColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? (isDark ? const Color(0xFF1E844E) : p.accentDeep)
                    : surface,
              ),
              dayPeriodTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? onAccent
                    : textSecondary,
              ),
              dayPeriodBorderSide: BorderSide(
                color: isDark ? const Color(0xFF323544) : p.border,
              ),
              helpTextStyle: TextStyle(
                color: textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              confirmButtonStyle: TextButton.styleFrom(
                foregroundColor: isDark ? const Color(0xFF4ADE80) : p.inkPrimary,
                textStyle: const TextStyle(fontWeight: FontWeight.w700),
              ),
              cancelButtonStyle: TextButton.styleFrom(
                foregroundColor: textSecondary,
                textStyle: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
    if (picked == null || !mounted) return;

    if (!isTimeValidForSlot(slot, picked)) {
      HapticFeedback.lightImpact();
      final parts = range.rangeLabel.split(' – ');
      final start = parts.isNotEmpty ? parts[0] : '';
      final end = parts.length > 1 ? parts[1] : '';
      setState(() {
        _rangeError = '${range.label} must be between $start and $end';
      });
      return;
    }

    setState(() {
      _rangeError = null;
      _times[slot] = _format24(picked);
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final p = isDark
        ? _MedsCalendarScreenState._medsDark
        : HomePalette.sageWellness;
    const slots = [
      ('morning', 'Morning', Icons.wb_sunny_outlined),
      ('afternoon', 'Afternoon', Icons.light_mode_outlined),
      ('evening', 'Evening', Icons.wb_twilight_rounded),
      ('night', 'Night', Icons.nights_stay_outlined),
    ];

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF3A3D4C) : p.border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Default dose timings',
              style: TextStyle(
                color: p.inkPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Each slot is limited to its healthy time window.',
              style: TextStyle(color: p.inkSecondary, fontSize: 13),
            ),
            if (_rangeError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF331B1E)
                      : const Color(0xFFF9EAEA),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: p.danger.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: p.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _rangeError!,
                        style: TextStyle(
                          color: p.danger,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            ...slots.map((entry) {
              final (key, label, icon) = entry;
              final range = kDoseSlotRanges[key]!;
              final timeStr = _times[key] ?? range.defaultTime24;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: isDark ? const Color(0xFF1E2028) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    onTap: () => _pick(key),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color:
                              isDark ? const Color(0xFF2A2C36) : p.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            icon,
                            size: 19,
                            color: isDark
                                ? const Color(0xFFD4D6E0)
                                : p.accentDeep,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  style: TextStyle(
                                    color: p.inkPrimary,
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  range.rangeLabel,
                                  style: TextStyle(
                                    color: p.inkMuted,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            _format12(timeStr),
                            style: TextStyle(
                              color: p.accentDeep,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: p.inkMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  final safeMap = <String, String>{};
                  for (final entry in _times.entries) {
                    safeMap[entry.key] = _format24(
                      clampTimeToSlot(entry.key, _parseTime(entry.value)),
                    );
                  }
                  Navigator.of(context).pop(safeMap);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      isDark ? const Color(0xFF1E844E) : p.inkPrimary,
                  foregroundColor: isDark ? Colors.white : p.surface,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                child: const Text(
                  'Save timings',
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// GPU-light press-scale wrapper matching HomeScreen's `_TactileCard`.
class _TactilePress extends StatefulWidget {
  final Widget child;

  const _TactilePress({
    super.key,
    required this.child,
  });

  @override
  State<_TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<_TactilePress> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) {
        _setPressed(false);
        HapticFeedback.selectionClick();
      },
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
