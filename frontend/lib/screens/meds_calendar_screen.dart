import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_calendar/table_calendar.dart';

import 'ai_first_aid_screen.dart';
import 'home_screen.dart';
import 'prescription_screen.dart';

class MedsCalendarScreen extends StatefulWidget {
  final void Function({
    String? prompt,
    String? category,
    bool attachMeds,
  })? onAskAI;

  const MedsCalendarScreen({super.key, this.onAskAI});

  @override
  State<MedsCalendarScreen> createState() => _MedsCalendarScreenState();
}

class _MedsCalendarScreenState extends State<MedsCalendarScreen>
    with WidgetsBindingObserver {
  static const String _miuiTipKey = 'miui_battery_tip_dismissed';

  DateTime _focusedDay = DateTime.now();
  DateTime _selectedDay = DateTime.now();
  List<dynamic> _allMeds = [];
  List<Map<String, dynamic>> _doseLogs = [];
  bool _miuiTipDismissed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadData();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Reload SharedPreferences so background Taken/Skip/Snooze taps appear immediately.
      _loadData();
    }
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}

    final String medsJson = prefs.getString('saved_medications') ?? '[]';
    final List<dynamic> meds = jsonDecode(medsJson) is List
        ? jsonDecode(medsJson) as List<dynamic>
        : <dynamic>[];
    final logs = await DoseLogService.getDoseLogs();
    final dismissed = prefs.getBool(_miuiTipKey) ?? false;

    if (!mounted) return;
    setState(() {
      _allMeds = meds;
      _doseLogs = logs;
      _miuiTipDismissed = dismissed;
    });
  }

  Future<void> _dismissMiuiTip() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_miuiTipKey, true);
    if (!mounted) return;
    setState(() => _miuiTipDismissed = true);
  }

  Future<void> _deleteMedication(int index) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _allMeds.removeAt(index);
    });
    await prefs.setString('saved_medications', jsonEncode(_allMeds));
    await NotificationService().scheduleMedicationReminders(_allMeds);
  }

  DateTime _scheduledDateTimeForSlot(
    DateTime day,
    String timeStr,
  ) {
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
  }) async {
    final slotTimes = med['slot_times'] is Map
        ? Map<String, String>.from(
            (med['slot_times'] as Map).map((k, v) => MapEntry('$k', '$v')),
          )
        : NotificationService.defaultSlotTimes;
    final timeStr = slotTimes[slot] ?? NotificationService.defaultSlotTimes[slot]!;
    final scheduledFor = _scheduledDateTimeForSlot(_selectedDay, timeStr);

    await DoseLogService.recordDoseLog(
      medicationId: med['id'].toString(),
      slot: slot,
      doseAmount: doseAmount,
      status: status,
      scheduledFor: scheduledFor,
    );
    await _loadData();
  }

  Future<void> _logSosDose(Map<String, dynamic> med) async {
    await DoseLogService.recordDoseLog(
      medicationId: med['id'].toString(),
      slot: 'as_needed',
      doseAmount: '1',
      status: 'taken',
      scheduledFor: null,
    );
    await _loadData();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Logged SOS dose for ${med['name']}.'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String? _statusForSlotOnDay(String medId, DateTime day, String slot) {
    final targetKey = DoseLogService.localDateKey(day);
    for (final log in _doseLogs) {
      if (log['medication_id']?.toString() != medId) continue;
      if (log['slot']?.toString() != slot) continue;
      final ts = DateTime.tryParse(
        (log['scheduled_for'] ?? log['logged_at'] ?? '').toString(),
      );
      if (ts != null && DoseLogService.localDateKey(ts) == targetKey) {
        return log['status']?.toString();
      }
    }
    return null;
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

  Future<void> _showExportSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Export Adherence Report (CSV)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text('Choose the date range to include'),
            ),
            ListTile(
              leading: const Icon(Icons.date_range),
              title: const Text('Last 7 days'),
              onTap: () => Navigator.pop(context, '7d'),
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month),
              title: const Text('Last 30 days'),
              onTap: () => Navigator.pop(context, '30d'),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('All history'),
              onTap: () => Navigator.pop(context, 'all'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;

    final int? lastDays = choice == '7d' ? 7 : (choice == '30d' ? 30 : null);
    final String rangeLabel = choice == '7d'
        ? 'Last 7 days'
        : (choice == '30d' ? 'Last 30 days' : 'All history');

    try {
      final logs = await DoseLogService.getDoseLogs(lastDays: lastDays);
      final patientName =
          FirebaseAuth.instance.currentUser?.displayName?.trim().isNotEmpty == true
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    }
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
      final String scheduleType = (med['schedule_type'] ?? 'needs_review').toString();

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
      final compareStart = DateTime(localStart.year, localStart.month, localStart.day);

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

  bool _hasActiveMedications() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final raw in _allMeds) {
      if (raw is! Map) continue;
      final med = NotificationService.normalizeMedication(raw);
      final duration = med['duration_days'] is int ? med['duration_days'] as int : null;
      final startStr = med['start_date']?.toString();
      if (duration != null && duration > 0 && startStr != null && startStr.isNotEmpty) {
        final parsed = DateTime.tryParse(startStr);
        if (parsed != null) {
          final localStart = parsed.toLocal();
          final startDay = DateTime(localStart.year, localStart.month, localStart.day);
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
        MaterialPageRoute(
          builder: (context) => AIFirstAidScreen(
            initialPrompt: prompt,
            initialCategory: 'medication',
            attachMedsByDefault: true,
          ),
        ),
      );
    }
  }

  Widget _buildStatusBadge(String? status) {
    final String label;
    final Color color;
    switch (status) {
      case 'taken':
        label = 'Taken';
        color = Colors.greenAccent;
        break;
      case 'skipped':
        label = 'Skipped';
        color = Colors.grey;
        break;
      case 'snoozed':
        label = 'Snoozed';
        color = Colors.amber;
        break;
      default:
        label = 'Pending';
        color = Colors.blueGrey[300]!;
        break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF121212) : Colors.white;
    final textColor = isDark ? Colors.white : Colors.black87;
    final subTextColor = isDark ? Colors.grey[400]! : Colors.grey[600]!;
    const primaryTeal = Color(0xFF126E68);
    final cardColor = isDark ? const Color(0xFF1E1E1E) : const Color(0xFF222222);

    final summary7 = DoseLogService.computeAdherenceSummary(_allMeds, _doseLogs, days: 7);
    final summary30 = DoseLogService.computeAdherenceSummary(_allMeds, _doseLogs, days: 30);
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

    return Scaffold(
      backgroundColor: bgColor,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                // Top Action Bar
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 12.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          'Medical Calendar',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: textColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: _openAskAIMeds,
                        icon: const Icon(Icons.smart_toy_rounded, size: 18, color: primaryTeal),
                        label: const Text(
                          'Ask AI about my meds',
                          style: TextStyle(
                            color: primaryTeal,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          backgroundColor: primaryTeal.withValues(alpha: 0.12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Calendar Week View
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0),
                  child: TableCalendar(
                    firstDay: DateTime.utc(2020, 1, 1),
                    lastDay: DateTime.utc(2030, 12, 31),
                    focusedDay: _focusedDay,
                    calendarFormat: CalendarFormat.week,
                    startingDayOfWeek: StartingDayOfWeek.sunday,
                    headerVisible: false,
                    selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
                    onDaySelected: (selectedDay, focusedDay) {
                      setState(() {
                        _selectedDay = selectedDay;
                        _focusedDay = focusedDay;
                      });
                    },
                    daysOfWeekStyle: DaysOfWeekStyle(
                      weekdayStyle: TextStyle(color: subTextColor, fontWeight: FontWeight.w500),
                      weekendStyle: TextStyle(color: subTextColor, fontWeight: FontWeight.w500),
                    ),
                    calendarStyle: CalendarStyle(
                      defaultTextStyle: TextStyle(color: textColor, fontWeight: FontWeight.bold, fontSize: 16),
                      weekendTextStyle: TextStyle(color: textColor, fontWeight: FontWeight.bold, fontSize: 16),
                      selectedDecoration: const BoxDecoration(
                        color: primaryTeal,
                        shape: BoxShape.circle,
                      ),
                      todayDecoration: BoxDecoration(
                        color: primaryTeal.withValues(alpha: 0.3),
                        shape: BoxShape.circle,
                      ),
                      outsideDaysVisible: false,
                    ),
                  ),
                ),

                const SizedBox(height: 10),
                Divider(color: Colors.grey.withValues(alpha: 0.2), height: 1),

                // Scrollable Adherence Summary + Tip + Medications
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                    children: [
                      // Adherence Summary Card
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'Adherence Summary',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: _showExportSheet,
                                  icon: const Icon(Icons.download_rounded, size: 16, color: Color(0xFF27C7B8)),
                                  label: const Text(
                                    'Export CSV',
                                    style: TextStyle(
                                      color: Color(0xFF27C7B8),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        pct7,
                                        style: const TextStyle(
                                          color: Color(0xFF27C7B8),
                                          fontSize: 22,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        '7-Day Adherence',
                                        style: TextStyle(color: Colors.grey[400], fontSize: 11),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        pct30,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 22,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        '30-Day Adherence',
                                        style: TextStyle(color: Colors.grey[400], fontSize: 11),
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  flex: 2,
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    alignment: WrapAlignment.end,
                                    children: [
                                      Text(
                                        'Taken: ${summary7.takenDoses}',
                                        style: const TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        'Skip: ${summary7.skippedDoses}',
                                        style: TextStyle(color: Colors.grey[300], fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        'Missed: ${summary7.missedDoses}',
                                        style: const TextStyle(color: Colors.orangeAccent, fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),

                      // Dismissible MIUI / Xiaomi Battery Tip
                      if (!_miuiTipDismissed) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: isDark ? const Color(0xFF2A1C16) : Colors.amber[50],
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.amber[700]!.withValues(alpha: 0.45)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.battery_saver_rounded, size: 18, color: Colors.amber[600]),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Xiaomi/MIUI tip: Set CareSense battery saver to "No restrictions" and enable "Autostart" in App Info so reminders still fire after swipe-away or reboot.',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: isDark ? Colors.amber[100] : Colors.amber[900],
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                color: isDark ? Colors.amber[200] : Colors.amber[900],
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                tooltip: 'Dismiss tip',
                                onPressed: _dismissMiuiTip,
                              ),
                            ],
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),

                      if (dayMeds.isEmpty && sosMeds.isEmpty && flaggedMeds.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: Text(
                              'No medications for this day.',
                              style: TextStyle(color: subTextColor),
                            ),
                          ),
                        ),

                      if (dayMeds.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            'Scheduled Today',
                            style: TextStyle(
                              color: textColor,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        ...dayMeds.map((med) {
                          final medId = med['id'].toString();
                          final dosageStr = (med['dosage'] ?? '').toString();
                          final int? duration = med['duration_days'] is int
                              ? med['duration_days'] as int
                              : null;
                          final int dayNum = med['day_number'] is int
                              ? med['day_number'] as int
                              : 1;
                          final progressText = (duration != null && duration > 0)
                              ? 'Day $dayNum of $duration'
                              : 'Ongoing';
                          final slotDoses = med['slot_doses'] is Map
                              ? Map<String, String>.from(
                                  (med['slot_doses'] as Map)
                                      .map((k, v) => MapEntry('$k', '$v')),
                                )
                              : <String, String>{};
                          final slotTimes = med['slot_times'] is Map
                              ? Map<String, String>.from(
                                  (med['slot_times'] as Map)
                                      .map((k, v) => MapEntry('$k', '$v')),
                                )
                              : NotificationService.defaultSlotTimes;

                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: primaryTeal.withValues(alpha: 0.18),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(Icons.medication, color: primaryTeal, size: 22),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            (med['name'] ?? 'Unknown').toString(),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            [
                                              if (dosageStr.isNotEmpty) dosageStr,
                                              progressText,
                                            ].join(' • '),
                                            style: TextStyle(color: Colors.grey[400], fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.delete_outline, color: Colors.red[400], size: 22),
                                      onPressed: () => _deleteMedication(med['index'] as int),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                ...NotificationService.validSlots
                                    .where((s) => slotDoses.containsKey(s))
                                    .map((slot) {
                                  final doseAmount = slotDoses[slot]!;
                                  final timeStr = slotTimes[slot] ??
                                      NotificationService.defaultSlotTimes[slot]!;
                                  final status =
                                      _statusForSlotOnDay(medId, _selectedDay, slot);

                                  return Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.05),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  '${NotificationService.formatSlotLabel(slot)} ($timeStr) — $doseAmount dose',
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                _buildStatusBadge(status),
                                              ],
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: () => _logDailyDose(
                                              med: med,
                                              slot: slot,
                                              doseAmount: doseAmount,
                                              status: 'taken',
                                            ),
                                            style: TextButton.styleFrom(
                                              foregroundColor: Colors.greenAccent,
                                              minimumSize: Size.zero,
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                            ),
                                            child: const Text('Taken', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                          ),
                                          TextButton(
                                            onPressed: () => _logDailyDose(
                                              med: med,
                                              slot: slot,
                                              doseAmount: doseAmount,
                                              status: 'skipped',
                                            ),
                                            style: TextButton.styleFrom(
                                              foregroundColor: Colors.grey[300],
                                              minimumSize: Size.zero,
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                            ),
                                            child: const Text('Skip', style: TextStyle(fontSize: 12)),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }),
                              ],
                            ),
                          );
                        }),
                      ],

                      if (sosMeds.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 10),
                          child: Text(
                            'As Needed (SOS — No Auto Reminders)',
                            style: TextStyle(
                              color: textColor,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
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
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: Colors.amber.withValues(alpha: 0.16),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(Icons.healing_outlined, color: Colors.amber[600], size: 22),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            (med['name'] ?? 'Unknown').toString(),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            subtitle,
                                            style: TextStyle(color: Colors.grey[400], fontSize: 12.5),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.delete_outline, color: Colors.red[400], size: 22),
                                      onPressed: () => _deleteMedication(med['index'] as int),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      lastLog != null ? 'Last logged: $lastLog' : 'No doses logged yet',
                                      style: TextStyle(color: Colors.grey[400], fontSize: 11.5),
                                    ),
                                    ElevatedButton.icon(
                                      onPressed: () => _logSosDose(med),
                                      icon: const Icon(Icons.add_task, size: 16),
                                      label: const Text('Log Dose Taken', style: TextStyle(fontSize: 12)),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.amber[700],
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        minimumSize: Size.zero,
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
                          padding: const EdgeInsets.only(top: 8, bottom: 10),
                          child: Text(
                            'Needs Manual Review (No Auto Reminders)',
                            style: TextStyle(
                              color: Colors.amber[700],
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        ...flaggedMeds.map((med) {
                          final dosageStr = (med['dosage'] ?? '').toString();
                          final note = (med['warning_note'] ?? med['schedule_type'] ?? 'Needs review').toString();
                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cardColor,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.withValues(alpha: 0.16),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(Icons.warning_amber_rounded, color: Colors.orange[500], size: 22),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        (med['name'] ?? 'Unknown').toString(),
                                        style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        dosageStr.isNotEmpty ? '$dosageStr • $note' : note,
                                        style: TextStyle(color: Colors.grey[400], fontSize: 12.5),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  icon: Icon(Icons.delete_outline, color: Colors.red[400], size: 22),
                                  onPressed: () => _deleteMedication(med['index'] as int),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            // Add Prescription FAB
            Positioned(
              bottom: 24,
              right: 24,
              child: ElevatedButton.icon(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (context) => const PrescriptionScreen()),
                  );
                  _loadData();
                },
                icon: const Icon(Icons.document_scanner_outlined, color: Colors.white),
                label: const Text(
                  'Add Prescription',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: primaryTeal,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                  elevation: 4,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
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
