import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend/services/notification_service.dart';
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

class _MedsCalendarScreenState extends State<MedsCalendarScreen> {
  DateTime _focusedDay = DateTime.now();
  DateTime _selectedDay = DateTime.now();
  List<dynamic> _allMeds = [];

  @override
  void initState() {
    super.initState();
    _loadMedications();
  }

  Future<void> _loadMedications() async {
    final prefs = await SharedPreferences.getInstance();
    final String medsJson = prefs.getString('saved_medications') ?? '[]';
    setState(() {
      _allMeds = jsonDecode(medsJson);
    });
  }

  Future<void> _deleteMedication(int index) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _allMeds.removeAt(index);
    });
    await prefs.setString('saved_medications', jsonEncode(_allMeds));
    await NotificationService().scheduleMedicationReminders(_allMeds);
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
        dailyMeds.add({'index': i, ...med});
      }
    }

    return {
      'daily': dailyMeds,
      'as_needed': sosMeds,
      'flagged': flaggedMeds,
    };
  }

  String _formatSlotDoses(Map<String, dynamic> med) {
    final slotDoses = med['slot_doses'];
    if (slotDoses is Map && slotDoses.isNotEmpty) {
      final parts = <String>[];
      for (final slot in NotificationService.validSlots) {
        if (slotDoses.containsKey(slot)) {
          parts.add('${NotificationService.formatSlotLabel(slot)}: ${slotDoses[slot]}');
        }
      }
      if (parts.isNotEmpty) return parts.join(' • ');
    }
    return (med['frequency'] ?? 'Daily').toString();
  }

  String _formatSlotTimes(Map<String, dynamic> med) {
    final slotDoses = med['slot_doses'];
    final slotTimes = med['slot_times'];
    if (slotDoses is Map && slotDoses.isNotEmpty) {
      final times = <String>[];
      for (final slot in NotificationService.validSlots) {
        if (slotDoses.containsKey(slot)) {
          final t = (slotTimes is Map ? slotTimes[slot]?.toString() : null) ??
              NotificationService.defaultSlotTimes[slot]!;
          times.add(t);
        }
      }
      if (times.isNotEmpty) return times.join(', ');
    }
    return (med['time'] ?? '').toString();
  }

  bool _hasActiveMedications() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final raw in _allMeds) {
      if (raw is! Map) continue;
      final duration = raw['duration_days'] is int
          ? raw['duration_days'] as int
          : int.tryParse('${raw['duration_days']}') ?? 0;
      final startStr = raw['start_date']?.toString();
      if (duration > 0 && startStr != null && startStr.isNotEmpty) {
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    // System adaptive colors
    final bgColor = isDark ? const Color(0xFF121212) : Colors.white;
    final textColor = isDark ? Colors.white : Colors.black87;
    final subTextColor = isDark ? Colors.grey[400]! : Colors.grey[600]!;
    
    // Teal color matching the Home Screen
    final primaryTeal = const Color(0xFF126E68);
    
    // Card color: very dark grey in light mode according to mockup, 
    // we'll keep it dark in both modes to match the design aesthetics.
    final cardColor = isDark ? const Color(0xFF1E1E1E) : const Color(0xFF222222);

    return Scaffold(
      backgroundColor: bgColor,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                // Top Action Bar
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 16.0),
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
                        icon: Icon(Icons.smart_toy_rounded, size: 18, color: primaryTeal),
                        label: Text(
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
                      selectedDecoration: BoxDecoration(
                        color: primaryTeal,
                        shape: BoxShape.circle,
                      ),
                      todayDecoration: BoxDecoration(
                        color: primaryTeal.withOpacity(0.3),
                        shape: BoxShape.circle,
                      ),
                      outsideDaysVisible: false,
                    ),
                  ),
                ),
                
                const SizedBox(height: 16),
                Divider(color: Colors.grey.withOpacity(0.2), height: 1),
                
                // Medications List
                Expanded(
                  child: Builder(builder: (context) {
                    final categorized = _categorizeMedsForDay(_selectedDay);
                    final dayMeds = categorized['daily'] ?? [];
                    final sosMeds = categorized['as_needed'] ?? [];
                    final flaggedMeds = categorized['flagged'] ?? [];

                    if (dayMeds.isEmpty && sosMeds.isEmpty && flaggedMeds.isEmpty) {
                      return Center(
                        child: Text(
                          'No medications for this day.',
                          style: TextStyle(color: subTextColor),
                        ),
                      );
                    }

                    Widget buildMedCard(
                      Map<String, dynamic> med, {
                      required IconData icon,
                      required Color accent,
                      required String subtitle,
                      required String trailingText,
                    }) {
                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.15),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(icon, color: accent, size: 24),
                            ),
                            const SizedBox(width: 16),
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
                                  const SizedBox(height: 4),
                                  Text(
                                    subtitle,
                                    style: TextStyle(
                                      color: Colors.grey[400],
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (trailingText.isNotEmpty)
                                  Text(
                                    trailingText,
                                    style: TextStyle(
                                      color: accent,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 12,
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                IconButton(
                                  icon: Icon(
                                    Icons.delete_outline,
                                    color: Colors.red[400],
                                    size: 22,
                                  ),
                                  onPressed: () => _deleteMedication(med['index'] as int),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }

                    return ListView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                      children: [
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
                            final dosageStr = (med['dosage'] ?? '').toString();
                            final dosesStr = _formatSlotDoses(med);
                            final subtitle = dosageStr.isNotEmpty
                                ? '$dosageStr • $dosesStr'
                                : dosesStr;
                            return buildMedCard(
                              med,
                              icon: Icons.medication,
                              accent: primaryTeal,
                              subtitle: subtitle,
                              trailingText: _formatSlotTimes(med),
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
                            final dosageStr = (med['dosage'] ?? '').toString();
                            final meal = NotificationService.formatMealTiming(
                              (med['meal_timing'] ?? 'any').toString(),
                            );
                            final subtitle = [
                              if (dosageStr.isNotEmpty) dosageStr,
                              'SOS / PRN',
                              if (meal.isNotEmpty) meal,
                            ].join(' • ');
                            return buildMedCard(
                              med,
                              icon: Icons.healing_outlined,
                              accent: Colors.amber[600]!,
                              subtitle: subtitle,
                              trailingText: 'Manual only',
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
                            final subtitle = dosageStr.isNotEmpty
                                ? '$dosageStr • $note'
                                : note;
                            return buildMedCard(
                              med,
                              icon: Icons.warning_amber_rounded,
                              accent: Colors.orange[500]!,
                              subtitle: subtitle,
                              trailingText: 'No alarms',
                            );
                          }),
                        ],
                      ],
                    );
                  }),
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
                  _loadMedications(); // Refresh the list automatically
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