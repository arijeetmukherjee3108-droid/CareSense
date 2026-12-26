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

  List<Map<String, dynamic>> _getMedsForDay(DateTime day) {
    List<Map<String, dynamic>> activeMeds = [];
    
    // Create day ignoring time for accurate comparison
    final compareDay = DateTime(day.year, day.month, day.day);

    for (int i = 0; i < _allMeds.length; i++) {
      var med = _allMeds[i];
      final startDateStr = med['start_date'];
      if (startDateStr == null) continue;
      
      final startDate = DateTime.parse(startDateStr);
      final compareStart = DateTime(startDate.year, startDate.month, startDate.day);
      
      final duration = med['duration_days'] ?? 0;
      final daysDiff = compareDay.difference(compareStart).inDays;
      
      // If duration is 0, we assume it's an ongoing medication (or just valid for a long time)
      // If duration > 0, it should only show if daysDiff is between 0 and duration-1
      if (daysDiff >= 0 && (duration == 0 || daysDiff < duration)) {
        activeMeds.add({
          'index': i,
          'name': med['name'] ?? 'Unknown',
          'dosage': med['dosage'] ?? '',
          'frequency': med['frequency'] ?? '',
          'time': med['time'] ?? '',
        });
      }
    }
    return activeMeds;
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
                    final dayMeds = _getMedsForDay(_selectedDay);
                    if (dayMeds.isEmpty) {
                      return Center(
                        child: Text(
                          'No medications for this day.',
                          style: TextStyle(color: subTextColor),
                        ),
                      );
                    }
                    return ListView.builder(
                      padding: const EdgeInsets.all(16.0),
                      itemCount: dayMeds.length,
                      itemBuilder: (context, index) {
                        final med = dayMeds[index];
                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              // Icon Container
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: primaryTeal.withOpacity(0.15),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.medication,
                                  color: primaryTeal,
                                  size: 24,
                                ),
                              ),
                              const SizedBox(width: 16),
                              
                              // Med Details
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      med['name'],
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${med['dosage']} • ${med['frequency']}',
                                      style: TextStyle(
                                        color: Colors.grey[400],
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              
                              // Times and Delete Icon
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    med['time'],
                                    style: TextStyle(
                                      color: primaryTeal,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  IconButton(
                                    icon: Icon(
                                      Icons.delete_outline,
                                      color: Colors.red[400],
                                      size: 24,
                                    ),
                                    onPressed: () => _deleteMedication(med['index']),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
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