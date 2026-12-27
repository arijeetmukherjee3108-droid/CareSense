import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final String status; // 'taken' | 'skipped' | 'pending'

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
  });

  bool get isTaken => status == 'taken';
  bool get isPending => status != 'taken' && status != 'skipped';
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
    statusByKey.putIfAbsent(key, () => (rawLog['status'] ?? '').toString());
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

class _NavItemData {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  const _NavItemData({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });
}

class _HomeScreenState extends State<HomeScreen> {
  static const Color _bgWhite = Color(0xFFFFFFFF);
  static const Color _coral = Color(0xFFE11D48);
  static const Color _blush = Color(0xFFFFF1F2);
  static const Color _mutedSlate = Color(0xFF64748B);
  static const Color _border = Color(0xFFEAECEF);

  static const List<_NavItemData> _navItems = [
    _NavItemData(
      icon: Icons.home_outlined,
      activeIcon: Icons.home_rounded,
      label: 'Home',
    ),
    _NavItemData(
      icon: Icons.medication_outlined,
      activeIcon: Icons.medication_rounded,
      label: 'Meds',
    ),
    _NavItemData(
      icon: Icons.chat_bubble_outline_rounded,
      activeIcon: Icons.chat_bubble_rounded,
      label: 'AI Chat',
    ),
    _NavItemData(
      icon: Icons.person_outline_rounded,
      activeIcon: Icons.person_rounded,
      label: 'Profile',
    ),
  ];

  int _selectedIndex = 0;
  int _chatRequestToken = 0;
  int _chatRefreshToken = 0;
  String? _chatInitialPrompt;
  String? _chatInitialCategory;
  Map<String, dynamic>? _chatScreeningContext;
  bool _chatAttachMeds = false;

  @override
  void initState() {
    super.initState();
    HomeScreen._activeChatOpener = _openChatWithContext;
  }

  @override
  void dispose() {
    if (HomeScreen._activeChatOpener == _openChatWithContext) {
      HomeScreen._activeChatOpener = null;
    }
    super.dispose();
  }

  void _switchTab(int index) {
    if (_selectedIndex != index) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _selectedIndex = index;
      if (index == 2) {
        _chatRefreshToken++;
      }
    });
  }

  void _openChatWithContext({
    String? prompt,
    String? category,
    Map<String, dynamic>? screeningContext,
    bool attachMeds = false,
  }) {
    setState(() {
      _chatInitialPrompt = prompt;
      _chatInitialCategory = category;
      _chatScreeningContext = screeningContext != null
          ? Map<String, dynamic>.from(screeningContext)
          : null;
      _chatAttachMeds = attachMeds;
      _chatRequestToken++;
      _chatRefreshToken++;
      _selectedIndex = 2;
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> pages = [
      HomeDashboard(
        onProfileTap: () => _switchTab(3),
        onOpenMeds: () => _switchTab(1),
        onOpenChat: ({prompt, attachMeds = false}) {
          if (prompt != null && prompt.isNotEmpty) {
            _openChatWithContext(prompt: prompt, attachMeds: attachMeds);
          } else {
            _switchTab(2);
          }
        },
      ),
      MedsCalendarScreen(
        onAskAI: ({prompt, category, attachMeds = false}) {
          _openChatWithContext(
            prompt: prompt,
            category: category,
            attachMeds: attachMeds,
          );
        },
      ),
      AIFirstAidScreen(
        initialPrompt: _chatInitialPrompt,
        initialCategory: _chatInitialCategory,
        screeningContext: _chatScreeningContext,
        attachMedsByDefault: _chatAttachMeds,
        requestToken: _chatRequestToken,
        refreshToken: _chatRefreshToken,
      ),
      const ProfileScreen(),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: pages,
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: _bgWhite,
          border: Border(top: BorderSide(color: _border, width: 1)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 64,
            child: Row(
              children: List.generate(_navItems.length, (i) {
                final item = _navItems[i];
                final active = _selectedIndex == i;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _switchTab(i),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: active ? _blush : Colors.transparent,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Icon(
                            active ? item.activeIcon : item.icon,
                            size: 22,
                            color: active ? _coral : _mutedSlate,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight:
                                active ? FontWeight.w700 : FontWeight.w500,
                            color: active ? _coral : _mutedSlate,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean 4-block Home Dashboard using custom illustrations.
class HomeDashboard extends StatefulWidget {
  final VoidCallback onProfileTap;
  final VoidCallback onOpenMeds;
  final void Function({String? prompt, bool attachMeds}) onOpenChat;
  final String? displayNameOverride;
  final DateTime? nowOverride;
  final List<ScheduledDoseItem>? doseItemsOverride;
  final Map<String, dynamic>? profileOverride;

  const HomeDashboard({
    super.key,
    required this.onProfileTap,
    required this.onOpenMeds,
    required this.onOpenChat,
    this.displayNameOverride,
    this.nowOverride,
    this.doseItemsOverride,
    this.profileOverride,
  });

  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard> {
  static const Color _bgCanvas = Color(0xFFF5F6F8);
  static const Color _bgWhite = Color(0xFFFFFFFF);
  static const Color _coral = Color(0xFFE11D48);
  static const Color _blush = Color(0xFFFFF1F2);
  static const Color _navy = Color(0xFF0F172A);
  static const Color _slate = Color(0xFF64748B);
  static const Color _chipText = Color(0xFF334155);
  static const Color _border = Color(0xFFEAECEF);
  static const Color _inputBorder = Color(0xFFE2E8F0);
  static const Color _success = Color(0xFF16A34A);

  static const List<String> _weekdayNames = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  static const List<String> _monthNames = [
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

  final ScrollController _scrollController = ScrollController();
  bool _showFrostedBar = false;
  List<ScheduledDoseItem> _todayItems = [];
  String? _bloodGroup;
  int _allergyCount = 0;
  String? _markingKey;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    SyncService.syncCompletedTick.addListener(_onSyncTick);
    _loadDashboardData();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    SyncService.syncCompletedTick.removeListener(_onSyncTick);
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final shouldShow = _scrollController.offset > 84;
    if (shouldShow != _showFrostedBar && mounted) {
      setState(() => _showFrostedBar = shouldShow);
    }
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
          color: Colors.black.withValues(alpha: 0.03),
          blurRadius: 12,
          offset: const Offset(0, 4),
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
      }
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final rawMedsStr = prefs.getString('saved_medications') ?? '[]';
      final decodedMeds = jsonDecode(rawMedsStr);
      final List<dynamic> meds = decodedMeds is List ? decodedMeds : [];
      final logs = await DoseLogService.getDoseLogs(lastDays: 2);
      final items = buildTodayDoseItems(meds, logs, now: widget.nowOverride);
      if (mounted) {
        setState(() => _todayItems = items);
      }
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  Future<void> _onRefresh() async {
    try {
      await SyncService.syncAll();
    } catch (_) {}
    await _loadDashboardData();
  }

  Future<void> _markDoseTaken(ScheduledDoseItem item) async {
    final key = '${item.medicationId}|${item.slot}';
    if (_markingKey == key || item.isTaken) return;
    HapticFeedback.lightImpact();

    setState(() => _markingKey = key);
    try {
      if (widget.doseItemsOverride == null) {
        await DoseLogService.recordDoseLog(
          medicationId: item.medicationId,
          slot: item.slot,
          doseAmount: item.doseAmount,
          status: 'taken',
          scheduledFor: item.scheduledFor,
        );
        unawaited(SyncService.syncAll());
        await _loadDashboardData();
      } else {
        setState(() {
          _todayItems = _todayItems
              .map(
                (e) => (e.medicationId == item.medicationId &&
                        e.slot == item.slot)
                    ? ScheduledDoseItem(
                        medicationId: e.medicationId,
                        name: e.name,
                        dosage: e.dosage,
                        slot: e.slot,
                        slotLabel: e.slotLabel,
                        doseAmount: e.doseAmount,
                        time24: e.time24,
                        time12: e.time12,
                        scheduledFor: e.scheduledFor,
                        status: 'taken',
                      )
                    : e,
              )
              .toList();
        });
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Marked ${item.name} as taken'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _markingKey = null);
    }
  }

  User? _safeCurrentUser() {
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  String _formatDateLabel(DateTime d) {
    final shortDay = _weekdayNames[d.weekday - 1].substring(0, 3);
    return '$shortDay, ${d.day} ${_monthNames[d.month - 1]}';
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
      MaterialPageRoute(builder: (context) => const PrescriptionScreen()),
    );
    if (mounted) _loadDashboardData();
  }

  Future<void> _openSkinCheck() async {
    HapticFeedback.lightImpact();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const ScreeningScreen()),
    );
  }

  Future<void> _openHealthProfile() async {
    HapticFeedback.lightImpact();
    final updated = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => const ProfileEditScreen(isEditMode: true),
      ),
    );
    if (updated == true && mounted) {
      _loadDashboardData();
    }
  }

  void _showRemindersSheet() {
    HapticFeedback.lightImpact();
    final pending = _todayItems.where((e) => e.isPending).toList();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _bgWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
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
                    color: _inputBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                "Today's Reminders",
                style: TextStyle(
                  color: _navy,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              if (pending.isEmpty) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: _bgCanvas,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "You're all caught up — no pending reminders",
                        style: TextStyle(
                          color: _navy,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      GestureDetector(
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          widget.onOpenMeds();
                        },
                        child: const Text(
                          'Open Meds →',
                          style: TextStyle(
                            color: _coral,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                ...pending.map(
                  (item) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: _bgCanvas,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: _border),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: _coral,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _navy,
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${item.time12} · ${item.slotLabel}',
                                  style: const TextStyle(
                                    color: _slate,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              Navigator.pop(sheetCtx);
                              widget.onOpenMeds();
                            },
                            style: TextButton.styleFrom(
                              foregroundColor: _coral,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text(
                              'View',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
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
          border: Border.all(
            color: _coral.withValues(alpha: 0.25),
            width: 1.5,
          ),
        ),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _blush,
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
                      color: _coral,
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

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _bgWhite,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: const Border(
          bottom: BorderSide(color: _border, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 16,
            offset: const Offset(0, 6),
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
                      _blush.withValues(alpha: 0.55),
                      _blush.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, topInset + 10, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Micro-Row (height: 26)
                SizedBox(
                  height: 26,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: _coral,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Text(
                            'CareSense',
                            style: TextStyle(
                              color: _navy,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: _bgCanvas,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: _border),
                        ),
                        child: Text(
                          _formatDateLabel(now),
                          style: const TextStyle(
                            color: Color(0xFF475569),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Main Greeting Row
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _greetingLeadIn(now),
                            style: const TextStyle(
                              color: _slate,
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
                            style: const TextStyle(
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
                    // Reminders Bell Button
                    GestureDetector(
                      onTap: _showRemindersSheet,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: _bgCanvas,
                              shape: BoxShape.circle,
                              border: Border.all(color: _border),
                            ),
                            child: const Icon(
                              Icons.notifications_none_rounded,
                              color: _navy,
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
                                    color: _bgCanvas,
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
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUpNextCard() {
    ScheduledDoseItem? nextDose;
    for (final item in _todayItems) {
      if (item.isPending) {
        nextDose = item;
        break;
      }
    }
    final int total = _todayItems.length;
    final int taken = _todayItems.where((e) => e.isTaken).length;

    Widget content;
    if (nextDose != null) {
      final isMarking =
          _markingKey == '${nextDose.medicationId}|${nextDose.slot}';
      final subtitle = nextDose.dosage != null
          ? '${nextDose.dosage} · ${nextDose.time12} · ${nextDose.slotLabel}'
          : '${nextDose.time12} · ${nextDose.slotLabel}';
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'UP NEXT',
            style: TextStyle(
              color: _coral,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            nextDose.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _navy,
              fontSize: 17,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _slate,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: [
              SizedBox(
                height: 36,
                child: ElevatedButton(
                  onPressed: isMarking ? null : () => _markDoseTaken(nextDose!),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _coral,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  child: isMarking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Mark taken',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
              ),
              GestureDetector(
                onTap: widget.onOpenMeds,
                child: const Text(
                  'Schedule →',
                  style: TextStyle(
                    color: _slate,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    } else if (total > 0) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "TODAY'S MEDS",
            style: TextStyle(
              color: _success,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 5),
          const Text(
            'All caught up',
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
            style: const TextStyle(color: _slate, fontSize: 13),
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: widget.onOpenMeds,
            child: const Text(
              'View schedule →',
              style: TextStyle(
                color: _coral,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'No medicines scheduled',
            style: TextStyle(
              color: _navy,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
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
            child: const Text(
              'Open Meds →',
              style: TextStyle(
                color: _coral,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(radius: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: content),
          const SizedBox(width: 12),
          Image.asset(
            'assets/images/meds_pill.png',
            width: 72,
            height: 72,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) => const SizedBox(
              width: 72,
              height: 72,
              child: Icon(Icons.medication_rounded, color: _coral, size: 44),
            ),
          ),
        ],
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
            actionColor: _coral,
            assetPath: 'assets/images/rx_scan.png',
            fallbackIcon: Icons.document_scanner_rounded,
            decoration: _cardDecoration(radius: 18),
            onTap: _openScanRx,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _ToolCard(
            title: 'Skin Spot Check',
            subtitle: 'Quick visual check',
            actionLabel: 'Check →',
            actionColor: _navy,
            assetPath: 'assets/images/skin_check.png',
            fallbackIcon: Icons.camera_alt_outlined,
            decoration: _cardDecoration(radius: 18),
            onTap: _openSkinCheck,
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

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(radius: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset(
                'assets/images/health_chat.png',
                width: 58,
                height: 58,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) => const SizedBox(
                  width: 58,
                  height: 58,
                  child: Icon(Icons.chat_bubble_outline_rounded,
                      color: _coral, size: 36),
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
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
                    SizedBox(height: 2),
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
          GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onOpenChat();
            },
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: _bgCanvas,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: _inputBorder),
              ),
              child: const Row(
                children: [
                  Icon(Icons.search_rounded, color: _slate, size: 19),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Ask CareSense anything...',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _slate,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chips.map((chip) {
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  widget.onOpenChat(
                    prompt: chip.prompt,
                    attachMeds: chip.attachMeds,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: _inputBorder),
                  ),
                  child: Text(
                    chip.label,
                    style: const TextStyle(
                      color: _chipText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildHealthProfileStrip() {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _openHealthProfile,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: _cardDecoration(radius: 16),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(
                  color: _blush,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.favorite_border_rounded,
                  color: _coral,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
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
                      style: const TextStyle(
                        color: _slate,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: _slate,
                size: 22,
              ),
            ],
          ),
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
    final topInset = MediaQuery.of(context).padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Container(
        color: _bgCanvas,
        child: Stack(
          children: [
            RefreshIndicator(
              color: _coral,
              backgroundColor: _bgWhite,
              edgeOffset: topInset,
              onRefresh: _onRefresh,
              child: CustomScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: _buildSculptedHeader(now, user, rawName, topInset),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    sliver: SliverList(
                      delegate: SliverChildListDelegate([
                        _buildUpNextCard(),
                        const SizedBox(height: 14),
                        _buildCoreToolCards(),
                        const SizedBox(height: 14),
                        _buildChatCard(),
                        const SizedBox(height: 14),
                        _buildHealthProfileStrip(),
                      ]),
                    ),
                  ),
                ],
              ),
            ),
            // Smooth sticky frosted top bar on scroll
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_showFrostedBar,
                child: AnimatedOpacity(
                  opacity: _showFrostedBar ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                      child: Container(
                        padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.88),
                          border: const Border(
                            bottom: BorderSide(color: _border, width: 1),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: const BoxDecoration(
                                    color: _coral,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Text(
                                  'CareSense',
                                  style: TextStyle(
                                    color: _navy,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                              ],
                            ),
                            _buildAvatar(user, rawName, size: 32),
                          ],
                        ),
                      ),
                    ),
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

class _ToolCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String actionLabel;
  final Color actionColor;
  final String assetPath;
  final IconData fallbackIcon;
  final BoxDecoration decoration;
  final VoidCallback onTap;

  const _ToolCard({
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.actionColor,
    required this.assetPath,
    required this.fallbackIcon,
    required this.decoration,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 178,
      decoration: decoration,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF0F172A),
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
                      style: const TextStyle(
                        color: Color(0xFF64748B),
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
                    child: Image.asset(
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
        ),
      ),
    );
  }
}
