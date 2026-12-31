import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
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

  const MedsCalendarScreen({
    super.key,
    this.onAskAI,
    this.nowOverride,
    this.focusTarget,
  });

  @override
  State<MedsCalendarScreen> createState() => _MedsCalendarScreenState();
}

class _MedsCalendarScreenState extends State<MedsCalendarScreen>
    with WidgetsBindingObserver {
  static const String _miuiTipKey = 'miui_battery_tip_dismissed';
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

  final HomePalette _p = HomePalette.active;
  final ScrollController _scrollController = ScrollController();

  DateTime get _now => (widget.nowOverride ?? DateTime.now()).toLocal();

  late DateTime _focusedDay;
  late DateTime _selectedDay;
  List<dynamic> _allMeds = [];
  List<Map<String, dynamic>> _doseLogs = [];
  bool _miuiTipDismissed = false;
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

  @override
  void dispose() {
    _highlightClearTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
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
        const Duration(seconds: 12),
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
        aboveBottomNav: true,
        duration: const Duration(seconds: 2),
      );
    }
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}

    final String medsJson = prefs.getString('saved_medications') ?? '[]';
    final decoded = jsonDecode(medsJson);
    final List<dynamic> meds = decoded is List ? decoded : <dynamic>[];
    final logs = await DoseLogService.getDoseLogs();
    final dismissed = prefs.getBool(_miuiTipKey) ?? false;

    if (!mounted) return;
    setState(() {
      _allMeds = meds;
      _doseLogs = logs;
      _miuiTipDismissed = dismissed;
      _hasLoadedData = true;
    });
    if (_pendingFocusTarget != null) {
      _schedulePendingFocusScroll();
    }
  }

  Future<void> _dismissMiuiTip() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_miuiTipKey, true);
    if (!mounted) return;
    setState(() => _miuiTipDismissed = true);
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
      builder: (context) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _p.border),
        ),
        title: Text(
          'Delete $medName?',
          style: TextStyle(color: _p.inkPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          'This will remove $medName, cancel its upcoming reminders, and remove its logs from your adherence stats.',
          style: TextStyle(color: _p.inkSecondary, fontSize: 14, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: _p.inkSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.danger,
              foregroundColor: _p.surface,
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
      ),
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
    await prefs.setString('saved_medications', jsonEncode(_allMeds));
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
    showCareSenseToast(context, '$medName deleted', aboveBottomNav: true);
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

    final slotTimes = med['slot_times'] is Map
        ? Map<String, String>.from(
            (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
          )
        : NotificationService.defaultSlotTimes;
    final timeStr =
        slotTimes[slot] ?? NotificationService.defaultSlotTimes[slot]!;
    final scheduledFor = _scheduledDateTimeForSlot(_selectedDay, timeStr);

    await DoseLogService.recordDoseLog(
      medicationId: med['id'].toString(),
      slot: slot,
      doseAmount: doseAmount,
      status: status,
      scheduledFor: scheduledFor,
      isRetroactive: isRetroactive,
    );
    if (status == 'taken' || status == 'skipped') {
      await NotificationService.cancelSlotNotifications(
        medicationId: med['id'].toString(),
        day: scheduledFor,
        slot: slot,
      );
    }
    await _loadData();
    _triggerSync(showToast: false);
  }

  Future<void> _showDoseLockedDialog() async {
    HapticFeedback.lightImpact();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _p.border),
        ),
        title: Text(
          'Dose locked',
          style: TextStyle(
            color: _p.inkPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          "It's been more than 3 days, so this dose can't be changed.",
          style: TextStyle(
            color: _p.inkSecondary,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.inkPrimary,
              foregroundColor: _p.surface,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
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
      ),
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
      aboveBottomNav: true,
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
      builder: (context) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _p.border),
        ),
        title: Text(
          isTake ? 'Mark missed dose as taken?' : 'Mark missed dose as skipped?',
          style: TextStyle(color: _p.inkPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          isTake
              ? 'Did you take $medName ($formattedTime) earlier and forget to log it in the app?'
              : 'Change $medName ($formattedTime) from Missed to Skipped?',
          style: TextStyle(color: _p.inkSecondary, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: TextStyle(color: _p.inkSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.inkPrimary,
              foregroundColor: _p.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            child: Text(isTake ? 'Yes, mark taken' : 'Yes, mark skipped'),
          ),
        ],
      ),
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
      builder: (context) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _p.border),
        ),
        title: Text(
          'Change logged status?',
          style: TextStyle(color: _p.inkPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          'Switch this dose from $currentLabel to $nextLabel?',
          style: TextStyle(color: _p.inkSecondary, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: TextStyle(color: _p.inkSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.inkPrimary,
              foregroundColor: _p.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            child: const Text('Confirm'),
          ),
        ],
      ),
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
      'morning': prefs.getString('morning_dose_time') ?? '08:00',
      'afternoon': prefs.getString('afternoon_dose_time') ?? '13:30',
      'evening': prefs.getString('evening_dose_time') ?? '18:00',
      'night': prefs.getString('night_dose_time') ?? '21:00',
    };
    if (!mounted) return;

    final updated = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _DoseTimingsSheet(initialTimes: initial, palette: _p),
    );

    if (updated == null || !mounted) return;

    await prefs.setString('morning_dose_time', updated['morning']!);
    await prefs.setString('afternoon_dose_time', updated['afternoon']!);
    await prefs.setString('evening_dose_time', updated['evening']!);
    await prefs.setString('night_dose_time', updated['night']!);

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
    await prefs.setString('saved_medications', jsonEncode(_allMeds));
    try {
      await NotificationService().scheduleMedicationReminders(_allMeds);
    } catch (_) {}

    unawaited(
      SyncService.saveUserProfile({
        'morning_dose_time': updated['morning']!,
        'afternoon_dose_time': updated['afternoon']!,
        'night_dose_time': updated['night']!,
      }),
    );

    if (!mounted) return;
    showCareSenseToast(context, 'Dose timings updated', aboveBottomNav: true);
  }

  Future<void> _showExportSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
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
                    color: _p.border,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Export Adherence Report',
                style: TextStyle(
                  color: _p.inkPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Choose the date range to include as CSV',
                style: TextStyle(color: _p.inkSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              _buildSheetOption(
                icon: Icons.date_range_rounded,
                title: 'Last 7 days',
                onTap: () => Navigator.pop(context, '7d'),
              ),
              const SizedBox(height: 8),
              _buildSheetOption(
                icon: Icons.calendar_month_rounded,
                title: 'Last 30 days',
                onTap: () => Navigator.pop(context, '30d'),
              ),
              const SizedBox(height: 8),
              _buildSheetOption(
                icon: Icons.history_rounded,
                title: 'All history',
                onTap: () => Navigator.pop(context, 'all'),
              ),
            ],
          ),
        ),
      ),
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
      if (!mounted) return;
      showCareSenseToast(
        context,
        'Export failed: $e',
        isError: true,
        aboveBottomNav: true,
      );
    }
  }

  Widget _buildSheetOption({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _p.border),
          ),
          child: Row(
            children: [
              Icon(icon, size: 19, color: _p.accentDeep),
              const SizedBox(width: 12),
              Text(
                title,
                style: TextStyle(
                  color: _p.inkPrimary,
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
    final topInset = MediaQuery.paddingOf(context).top;
    final weekDays = _currentWeekDays();
    final today = DateTime.now();

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(0, topInset + 12, 0, 14),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(
          bottom: BorderSide(color: _p.border, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: _headerElevated ? 0.07 : 0.04),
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
                      color: Colors.white,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: _showDoseTimingsSheet,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: _p.border),
                          ),
                          child: Icon(
                            Icons.schedule_rounded,
                            size: 19,
                            color: _p.inkPrimary,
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
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(99),
                    child: InkWell(
                      onTap: _openAskAIMeds,
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        height: 38,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: _p.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 15,
                              color: _p.accentDeep,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Ask AI',
                              style: TextStyle(
                                color: _p.inkPrimary,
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
                            color: selected ? _p.inkPrimary : Colors.transparent,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _weekdayShort[day.weekday % 7],
                                  style: TextStyle(
                                    color: selected ? _p.canvas : _p.inkMuted,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${day.day}',
                                style: TextStyle(
                                  color: selected
                                      ? _p.surface
                                      : (inMonth
                                          ? _p.inkPrimary
                                          : const Color(0xFF9EB09F)),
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
                                    color: selected ? _p.canvas : _p.accentDeep,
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
    return BoxDecoration(
      color: _p.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: _p.border),
      boxShadow: [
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
    return _TactilePress(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _p.border),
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
                color: Colors.white,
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
            onPressed: _openAddPrescription,
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.inkPrimary,
              foregroundColor: _p.surface,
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

      sections.add(
        Column(
          key: _slotKeyFor(slot),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Timeline slot header row
            Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: _p.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: _p.border),
                  ),
                  child: Icon(
                    _slotIcon(slot),
                    size: 16,
                    color: _p.accentDeep,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    NotificationService.formatSlotLabel(slot),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _p.inkPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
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
                    color: _p.accentSoft,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    _formatTime12(headerTimeStr),
                    style: TextStyle(
                      color: _p.accentDeep,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        progressText,
                        key: ValueKey('slot-prog-$slot-$progressText'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _p.inkSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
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
                      child: _TactilePress(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutCubic,
                          decoration: _cardDecoration().copyWith(
                            border: Border.all(
                              color: _highlightedSlotKey == slot
                                  ? const Color(0xFF4D6B4B)
                                  : _p.border,
                              width: _highlightedSlotKey == slot ? 1.5 : 1.0,
                            ),
                          ),
                          child: Column(
                            children: [
                              for (int i = 0; i < entries.length; i++) ...[
                                _buildTimelineMedRow(
                                  med: entries[i].med,
                                  slot: slot,
                                  doseAmount: entries[i].doseAmount,
                                  timeStr: entries[i].timeStr,
                                  isSelectedFuture: isSelectedFuture,
                                ),
                                if (i < entries.length - 1)
                                  Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: _p.accentSoft,
                                    indent: 14,
                                    endIndent: 14,
                                  ),
                              ],
                            ],
                          ),
                        ),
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

    final bool isHighlightedRow = _highlightedRowKey == '${medId}_$slot';
    final Widget rowContent = AnimatedContainer(
      key: _rowKeyFor(medId, slot),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isHighlightedRow
            ? const Color(0xFFECEFD9)
            : const Color(0xFFFAFBF7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isHighlightedRow
              ? const Color(0xFF4D6B4B)
              : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top line: Medicine name + quantity chip + delete button
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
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
                        color: _p.accentSoft,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        qtyLabel,
                        style: TextStyle(
                          color: _p.inkPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: _p.inkMuted,
                  size: 18,
                ),
                tooltip: 'Delete medication',
                onPressed: () => _deleteMedication(med['index'] as int),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              ),
            ],
          ),
          const SizedBox(height: 3),
          // Metadata line
          Text(
            metaParts.join(' · '),
            style: TextStyle(
              color: _p.inkSecondary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 10),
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
                            isLocked: isLocked && isMissed,
                          )
                        : (isUpcoming
                            ? Text(
                                'Available at $unlockTimeStr',
                                style: TextStyle(
                                  color: _p.inkMuted,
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
                    scale:
                        Tween<double>(begin: 0.92, end: 1.0).animate(anim),
                    child: child,
                  ),
                ),
                child: isFinalized
                    ? (isLocked
                        ? Padding(
                            key: ValueKey('final-locked-$medId-$slot'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: Icon(
                              Icons.lock_outline_rounded,
                              size: 16,
                              color: _p.inkMuted,
                            ),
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
                                    foregroundColor: _p.accentDeep,
                                    minimumSize: Size.zero,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 6,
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
                                        color: const Color(0xFFF3F5EC),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        border: Border.all(
                                          color: const Color(0xFFE2E6D6),
                                        ),
                                      ),
                                      child: const Text(
                                        'Take',
                                        style: TextStyle(
                                          color: Color(0xFF9EB09F),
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
                                        color: const Color(0xFFF3F5EC),
                                        borderRadius:
                                            BorderRadius.circular(99),
                                        border: Border.all(
                                          color: const Color(0xFFE2E6D6),
                                        ),
                                      ),
                                      child: const Text(
                                        'Skip',
                                        style: TextStyle(
                                          color: Color(0xFF9EB09F),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ]
                                : [
                                    _TactilePress(
                                      child: Material(
                                        color: isUpcoming
                                            ? const Color(0xFFF3F5EC)
                                            : (isMissed
                                                ? _p.accentSoft
                                                : _p.inkPrimary),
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
                                                ? BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            99),
                                                    border: Border.all(
                                                      color: const Color(
                                                          0xFFE2E6D6),
                                                    ),
                                                  )
                                                : (isMissed
                                                    ? BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(99),
                                                        border: Border.all(
                                                          color: const Color(
                                                              0xFFC8D0B6),
                                                        ),
                                                      )
                                                    : null),
                                            child: Text(
                                              'Take',
                                              style: TextStyle(
                                                color: isUpcoming
                                                    ? const Color(0xFF9EB09F)
                                                    : (isMissed
                                                        ? _p.accentDeep
                                                        : _p.surface),
                                                fontSize: 12,
                                                fontWeight:
                                                    (isMissed || isUpcoming)
                                                        ? FontWeight.w600
                                                        : FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    _TactilePress(
                                      child: Material(
                                        color: isUpcoming
                                            ? const Color(0xFFF3F5EC)
                                            : (isMissed
                                                ? _p.surface
                                                : Colors.white),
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
                                                color: isUpcoming
                                                    ? const Color(0xFFE2E6D6)
                                                    : _p.border,
                                              ),
                                            ),
                                            child: Text(
                                              'Skip',
                                              style: TextStyle(
                                                color: isUpcoming
                                                    ? const Color(0xFF9EB09F)
                                                    : (isMissed
                                                        ? _p.inkMuted
                                                        : _p.inkPrimary),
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

    if (isFuture && status == null) {
      label = 'Upcoming';
      bg = _p.accentSoft;
      fg = _p.inkMuted;
    } else if (status == 'taken') {
      label = clockStr.isNotEmpty ? 'Taken at $clockStr' : 'Taken';
      bg = _p.accentSoft;
      fg = _p.success;
    } else if (status == 'snoozed') {
      label = clockStr.isNotEmpty ? 'Snoozed · $clockStr' : 'Snoozed';
      bg = const Color(0xFFFDF3E1);
      fg = const Color(0xFF9A6316);
    } else if (status == 'skipped') {
      label = 'Skipped';
      bg = const Color(0xFFF1F3EA);
      fg = _p.inkSecondary;
    } else if (status == 'missed') {
      label = 'Missed';
      bg = const Color(0xFFF9EAEA);
      fg = _p.danger;
    } else {
      label = 'Pending';
      bg = _p.accentSoft;
      fg = _p.inkSecondary;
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
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (isLocked) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.lock_outline_rounded,
              size: 12,
              color: fg,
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

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _p.canvas,
        floatingActionButton: isEmpty
            ? null
            : FloatingActionButton.extended(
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
              ),
        body: Column(
          children: [
            _buildHeader(context),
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
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                    _buildAdherenceCard(
                      pct7,
                      pct30,
                      summary30.takenDoses,
                      summary30.skippedDoses,
                      summary30.missedDoses,
                    ),

                    if (!_miuiTipDismissed) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: _p.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _p.warning.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.battery_saver_rounded,
                              size: 18,
                              color: _p.warning,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Xiaomi/MIUI tip: Set CareSense battery saver to "No restrictions" and enable "Autostart" in App Info so reminders still fire after swipe-away or reboot.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: _p.inkSecondary,
                                  height: 1.35,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              icon: const Icon(Icons.close_rounded, size: 16),
                              color: _p.inkMuted,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              tooltip: 'Dismiss tip',
                              onPressed: _dismissMiuiTip,
                            ),
                          ],
                        ),
                      ),
                    ],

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
                                      backgroundColor: _p.inkPrimary,
                                      foregroundColor: _p.surface,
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
  final HomePalette palette;

  const _DoseTimingsSheet({
    required this.initialTimes,
    required this.palette,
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
    final p = widget.palette;

    final picked = await showTimePicker(
      context: context,
      initialTime: current,
      initialEntryMode: TimePickerEntryMode.dial,
      helpText: '${range.label} · ${range.rangeLabel}',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: p.inkPrimary,
              onPrimary: p.surface,
              surface: p.surface,
              onSurface: p.inkPrimary,
            ),
            timePickerTheme: TimePickerThemeData(
              backgroundColor: p.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              dialBackgroundColor: p.accentSoft,
              dialHandColor: p.inkPrimary,
              dialTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? p.surface
                    : p.inkPrimary,
              ),
              hourMinuteColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? p.inkPrimary
                    : p.accentSoft,
              ),
              hourMinuteTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? p.surface
                    : p.inkPrimary,
              ),
              dayPeriodColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? p.accentDeep
                    : p.surface,
              ),
              dayPeriodTextColor: WidgetStateColor.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? p.surface
                    : p.inkSecondary,
              ),
              dayPeriodBorderSide: BorderSide(color: p.border),
              helpTextStyle: TextStyle(
                color: p.inkSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              confirmButtonStyle: TextButton.styleFrom(
                foregroundColor: p.inkPrimary,
                textStyle: const TextStyle(fontWeight: FontWeight.w700),
              ),
              cancelButtonStyle: TextButton.styleFrom(
                foregroundColor: p.inkSecondary,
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
    final p = widget.palette;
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
                  color: p.border,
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
                  color: const Color(0xFFF9EAEA),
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
                  color: Colors.white,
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
                        border: Border.all(color: p.border),
                      ),
                      child: Row(
                        children: [
                          Icon(icon, size: 19, color: p.accentDeep),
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
                  backgroundColor: p.inkPrimary,
                  foregroundColor: p.surface,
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
