import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();

  Future<void> init() async {
    tz.initializeTimeZones();
    const AndroidInitializationSettings initializationSettingsAndroid = AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings = InitializationSettings(android: initializationSettingsAndroid);
    await flutterLocalNotificationsPlugin.initialize(initializationSettings);
  }

  Future<void> scheduleMedicationReminders(List<dynamic> medicines) async {
    await flutterLocalNotificationsPlugin.cancelAll();

    int id = 0;
    for (var med in medicines) {
      final name = med['name'] ?? 'Medicine';
      final dosage = med['dosage'] ?? 'Dose';
      final duration = med['duration_days'] ?? 0;
      
      // We assume it's scheduled for a week if duration is not found or 0
      final daysToSchedule = duration > 0 ? duration : 7;
      
      // The user wants 07:00 AM, 02:30 PM, 07:30 PM
      final times = [
        const TimeOfDay(hour: 7, minute: 0),
        const TimeOfDay(hour: 14, minute: 30),
        const TimeOfDay(hour: 19, minute: 30),
      ];

      for (int i = 0; i < daysToSchedule; i++) {
        for (var time in times) {
          final scheduledDate = _nextInstanceOfTime(time, i);
          
          await flutterLocalNotificationsPlugin.zonedSchedule(
            id++,
            'Time for $name ($dosage)',
            'Please take your $name $dosage now.',
            scheduledDate,
            const NotificationDetails(
              android: AndroidNotificationDetails(
                'med_reminders',
                'Medication Reminders',
                channelDescription: 'Reminders for taking your medications',
                importance: Importance.max,
                priority: Priority.high,
              ),
            ),
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
            uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          );
        }
      }
    }
  }

  tz.TZDateTime _nextInstanceOfTime(TimeOfDay time, int dayOffset) {
    final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduledDate = tz.TZDateTime(tz.local, now.year, now.month, now.day, time.hour, time.minute);
    
    // Add day offset
    scheduledDate = scheduledDate.add(Duration(days: dayOffset));

    if (dayOffset == 0 && scheduledDate.isBefore(now)) {
      // If it's today but the time has passed, skip it by moving to tomorrow (or just ignore, handled below)
      // Actually we should just let it be in the past, but local notifications will crash if date is in past.
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }
    
    return scheduledDate;
  }
}

class TimeOfDay {
  final int hour;
  final int minute;
  const TimeOfDay({required this.hour, required this.minute});
}