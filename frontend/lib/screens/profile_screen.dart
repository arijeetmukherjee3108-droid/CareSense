import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/main.dart' show themeNotifier;
import 'package:frontend/screens/history_screen.dart';
import 'package:frontend/screens/login_screen.dart';
import 'package:frontend/screens/prescription_history_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';
import 'package:frontend/screens/screening_screen.dart' show computeAgeFromDob;
import 'package:frontend/services/dose_log_service.dart';
import 'package:frontend/services/history_service.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:frontend/widgets/squishy_card.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Counts unique active daily medications scheduled for today using the exact
/// same normalization & course-window rules as the Home / Meds tabs.
int countActiveScheduledMedsToday(
  List<dynamic> rawMeds, {
  DateTime? now,
}) {
  final ref = (now ?? DateTime.now()).toLocal();
  final today = DateTime(ref.year, ref.month, ref.day);
  final seenIds = <String>{};
  int count = 0;

  for (final raw in rawMeds) {
    if (raw is! Map) continue;
    final med = NotificationService.normalizeMedication(raw);
    if (med['schedule_type'] != 'daily') continue;

    final startStr = (med['start_date'] ?? '').toString().trim();
    final int? durationDays = med['duration_days'] as int?;
    if (startStr.isNotEmpty) {
      final parsedStart = DateTime.tryParse(startStr)?.toLocal();
      if (parsedStart != null) {
        final startDay = DateTime(
          parsedStart.year,
          parsedStart.month,
          parsedStart.day,
        );
        if (today.isBefore(startDay)) continue;
        if (durationDays != null && durationDays > 0) {
          final endDay = startDay.add(Duration(days: durationDays - 1));
          if (today.isAfter(endDay)) continue;
        }
      }
    }

    final id = med['id']?.toString().trim() ?? '';
    final dedupeKey = id.isNotEmpty ? id : med['name'].toString().toLowerCase();
    if (seenIds.add(dedupeKey)) {
      count++;
    }
  }
  return count;
}

class ProfileScreen extends StatefulWidget {
  final String? displayNameOverride;
  final String? emailOverride;
  final String? photoUrlOverride;
  final bool? remindersEnabledOverride;
  final VoidCallback? onOpenMeds;
  final int refreshToken;

  const ProfileScreen({
    super.key,
    this.displayNameOverride,
    this.emailOverride,
    this.photoUrlOverride,
    this.remindersEnabledOverride,
    this.onOpenMeds,
    this.refreshToken = 0,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final HomePalette _p = HomePalette.active;

  int _totalScreenings = 0;
  int _activeMedsCount = 0;
  String? _metaSummary;
  bool _remindersEnabled = true;
  bool _isDarkMode = false;
  bool _isDeletingData = false;

  @override
  void initState() {
    super.initState();
    _remindersEnabled = widget.remindersEnabledOverride ?? true;
    _isDarkMode = themeNotifier.value == ThemeMode.dark;
    themeNotifier.addListener(_onThemeChanged);
    SyncService.syncCompletedTick.addListener(_onSyncCompleted);
    DoseLogService.changesTick.addListener(_onSyncCompleted);
    _loadProfileData();
  }

  @override
  void didUpdateWidget(covariant ProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken != oldWidget.refreshToken) {
      _loadProfileData();
    }
  }

  @override
  void dispose() {
    themeNotifier.removeListener(_onThemeChanged);
    SyncService.syncCompletedTick.removeListener(_onSyncCompleted);
    DoseLogService.changesTick.removeListener(_onSyncCompleted);
    super.dispose();
  }

  void _onThemeChanged() {
    if (!mounted) return;
    final dark = themeNotifier.value == ThemeMode.dark;
    if (_isDarkMode != dark) {
      setState(() => _isDarkMode = dark);
    }
  }

  Future<void> _toggleDarkMode(bool value) async {
    setState(() => _isDarkMode = value);
    themeNotifier.value = value ? ThemeMode.dark : ThemeMode.light;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_dark_mode', value);
  }

  void _onSyncCompleted() {
    if (mounted) {
      _loadProfileData();
    }
  }

  User? _safeCurrentUser() {
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  String? _buildMetaSummary(Map<String, dynamic> profile) {
    final parts = <String>[];
    final age = computeAgeFromDob(profile['date_of_birth']?.toString());
    if (age != null) parts.add('$age yrs');

    final sex = (profile['biological_sex'] ?? '').toString().trim();
    if (sex.isNotEmpty) parts.add(sex);

    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  Future<void> _rescheduleSavedReminders(SharedPreferences prefs) async {
    try {
      final rawMeds = prefs.getString('saved_medications') ?? '[]';
      final decoded = jsonDecode(rawMeds);
      final List<dynamic> meds = decoded is List ? decoded : [];
      await NotificationService().scheduleMedicationReminders(meds);
    } catch (e) {
      debugPrint('Failed to reschedule medication reminders: $e');
    }
  }

  Future<void> _toggleReminders(bool value) async {
    setState(() => _remindersEnabled = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(NotificationService.remindersEnabledKey, value);

    if (!value) {
      unawaited(NotificationService().cancelAllReminders());
      if (mounted) {
        showCareSenseToast(
          context,
          'Medication reminders paused',
          aboveBottomNav: true,
        );
      }
      return;
    }

    unawaited(_rescheduleSavedReminders(prefs));
    if (mounted) {
      showCareSenseToast(
        context,
        'Medication reminders enabled',
        aboveBottomNav: true,
      );
    }
  }

  Future<void> _loadProfileData() async {
    final history = await HistoryService.getHistory();
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}
    final rawMedsJson = prefs.getString('saved_medications') ?? '[]';
    List<dynamic> decodedMeds = [];
    try {
      final parsed = jsonDecode(rawMedsJson);
      if (parsed is List) decodedMeds = parsed;
    } catch (_) {}

    final profile = await SyncService.loadLocalProfile();
    final savedReminders =
        prefs.getBool(NotificationService.remindersEnabledKey);
    final savedDark = prefs.getBool('is_dark_mode');

    if (!mounted) return;
    setState(() {
      _totalScreenings = history.length;
      _activeMedsCount = countActiveScheduledMedsToday(decodedMeds);
      _metaSummary = _buildMetaSummary(profile);
      _remindersEnabled =
          savedReminders ?? widget.remindersEnabledOverride ?? true;
      _isDarkMode = savedDark ?? (themeNotifier.value == ThemeMode.dark);
    });
  }

  Future<void> _openEditProfile() async {
    final updated = await Navigator.push<bool>(
      context,
      CareSensePageRoute(
        builder: (context) => ProfileEditScreen(
          isEditMode: true,
          onSaved: _loadProfileData,
        ),
      ),
    );
    if (updated == true) {
      _loadProfileData();
    }
  }

  Future<void> _openScreeningHistory() async {
    await Navigator.push(
      context,
      CareSensePageRoute(builder: (context) => const HistoryScreen()),
    );
    _loadProfileData();
  }

  Future<void> _openPrescriptionHistory() async {
    await Navigator.push(
      context,
      CareSensePageRoute(
        builder: (context) => const PrescriptionHistoryScreen(),
      ),
    );
    _loadProfileData();
  }

  void _openMedsTab() {
    HapticFeedback.selectionClick();
    if (widget.onOpenMeds != null) {
      widget.onOpenMeds!();
    }
  }

  void _showAboutDisclaimerSheet() {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _p.border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: _p.accentSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.science_outlined,
                        color: _p.accentDeep,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Medical Disclaimer & About',
                            style: TextStyle(
                              color: _p.inkPrimary,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                            ),
                          ),
                          Text(
                            'CareSense · Informational Research Preview',
                            style: TextStyle(
                              color: _p.inkSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'CareSense is an informational research preview designed to '
                  'support daily medication organization and visual skin checks. '
                  'It is not a medical device and does not provide a medical '
                  'diagnosis or replace evaluation by a qualified doctor, '
                  'dermatologist, or pharmacist.',
                  style: TextStyle(
                    color: _p.inkPrimary,
                    fontSize: 13.5,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _p.accentSoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _p.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Models & Pipeline',
                        style: TextStyle(
                          color: _p.inkPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '• Skin Screening: EfficientNetB0 trained on HAM10000 '
                        'dermoscopic images with band-pass DullRazor hair filtering '
                        'and pre-softmax Grad-CAM overlays.\n'
                        '• Prescriptions: Hybrid Vision + deterministic OCR fusion '
                        'for structured schedule extraction.',
                        style: TextStyle(
                          color: _p.inkSecondary,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _p.inkPrimary,
                      foregroundColor: _p.surface,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style:
                          TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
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

  Future<void> _confirmAndSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _p.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Sign Out?',
          style: TextStyle(
            color: _p.inkPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          'You will need to sign back in to sync your medications and health profile.',
          style: TextStyle(color: _p.inkSecondary, fontSize: 13.5, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: _p.inkSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: _p.inkPrimary,
              foregroundColor: _p.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text(
              'Sign Out',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _logout(context);
  }

  Future<void> _confirmAndDeleteAllData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _DeleteAllDataDialog(palette: _p),
    );
    if (confirmed != true) return;

    setState(() => _isDeletingData = true);
    try {
      await SyncService.deleteAllUserData();
      if (!mounted) return;
      showCareSenseToast(
        context,
        'All saved CareSense data has been permanently deleted.',
        aboveBottomNav: true,
      );
      _loadProfileData();
    } catch (e) {
      if (!mounted) return;
      showCareSenseToast(
        context,
        'Could not delete data: $e',
        isError: true,
        aboveBottomNav: true,
      );
    } finally {
      if (mounted) setState(() => _isDeletingData = false);
    }
  }

  Future<void> _logout(BuildContext context) async {
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_logged_in', false);
    await prefs.setBool('is_onboarded', false);
    await prefs.remove('user_phone');
    await prefs.remove('user_prior_disease');
    await prefs.remove('user_medical_reports');

    if (!context.mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (context) => const LoginScreen()),
      (route) => false,
    );
  }

  void _showDeveloperDialog() {
    final controller = TextEditingController(text: ApiConstants.baseUrl);
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: _p.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            'Developer Settings',
            style: TextStyle(color: _p.inkPrimary, fontWeight: FontWeight.w800),
          ),
          content: TextField(
            controller: controller,
            decoration: const InputDecoration(
              labelText: 'API Base URL (Pinggy/Ngrok)',
              hintText: 'https://...',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text('Cancel', style: TextStyle(color: _p.inkSecondary)),
            ),
            ElevatedButton(
              onPressed: () async {
                await ApiConstants.updateBaseUrl(controller.text.trim());
                SyncService.syncAll();
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (mounted) {
                  showCareSenseToast(
                    context,
                    'API URL updated successfully!',
                    aboveBottomNav: true,
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: _p.inkPrimary,
                foregroundColor: _p.surface,
              ),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(20, topPadding + 12, 20, 14),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        border: Border(bottom: BorderSide(color: _p.border, width: 1)),
        boxShadow: [
          BoxShadow(
            color: _p.inkPrimary.withValues(alpha: 0.045),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Text(
        'My Profile',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: _p.inkPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.35,
        ),
      ),
    );
  }

  Widget _buildHeroCard({
    required String displayName,
    required String email,
    required String? photoUrl,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _p.border),
        boxShadow: [
          BoxShadow(
            color: _p.inkPrimary.withValues(alpha: 0.04),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        children: [
          GestureDetector(
            onLongPress: _showDeveloperDialog,
            child: Container(
              width: 58,
              height: 58,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: _p.accent.withValues(alpha: 0.45),
                  width: 2,
                ),
              ),
              child: CircleAvatar(
                backgroundColor: _p.accentSoft,
                backgroundImage: photoUrl != null && photoUrl.isNotEmpty
                    ? NetworkImage(photoUrl)
                    : null,
                child: (photoUrl == null || photoUrl.isEmpty)
                    ? Icon(
                        Icons.person_rounded,
                        size: 30,
                        color: _p.accentDeep,
                      )
                    : null,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _p.inkPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.25,
                  ),
                ),
                if (email.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _p.inkSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                if (_metaSummary != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    _metaSummary!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _p.inkMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _openEditProfile,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Edit profile',
                          style: TextStyle(
                            color: _p.accentDeep,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.arrow_right_rounded,
                          size: 18,
                          color: _p.accentDeep,
                        ),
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

  Widget _buildStatTile({
    required IconData icon,
    required int value,
    required String label,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: SquishyCard(
        pressedScale: 0.96,
        selectionHaptic: true,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: _p.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _p.border),
            boxShadow: [
              BoxShadow(
                color: _p.inkPrimary.withValues(alpha: 0.035),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: _p.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 19, color: _p.accentDeep),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$value',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _p.inkPrimary,
                        fontSize: 22,
                        height: 1.05,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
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
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionCard({
    required String title,
    required List<Widget> rows,
  }) {
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 18,
              decoration: BoxDecoration(
                color: _p.accentDeep,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(width: 9),
            Text(
              title,
              style: TextStyle(
                color: _p.inkPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
          ],
        ),
      ),
    ];

    for (int i = 0; i < rows.length; i++) {
      children.add(rows[i]);
      if (i < rows.length - 1) {
        children.add(
          Divider(
            height: 1,
            thickness: 1,
            indent: 50,
            endIndent: 16,
            color: _p.border.withValues(alpha: 0.65),
          ),
        );
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: _p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _p.border),
        boxShadow: [
          BoxShadow(
            color: _p.inkPrimary.withValues(alpha: 0.035),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _buildSectionRow({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    Widget? trailing,
    Color? labelColor,
    Color? iconColor,
    bool showChevron = true,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: iconColor ?? _p.inkSecondary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: labelColor ?? _p.inkPrimary,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing,
            ],
            if (showChevron) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: _p.inkMuted,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = _safeCurrentUser();
    final displayName =
        widget.displayNameOverride ?? user?.displayName ?? 'Arijeet Mukherjee';
    final email = widget.emailOverride ?? user?.email ?? '';
    final photoUrl = widget.photoUrlOverride ?? user?.photoURL;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _p.canvas,
        body: Column(
          children: [
            _buildHeader(context),
            Expanded(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 118),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Clean Horizontal Hero Card (single Edit profile entry point)
                    _buildHeroCard(
                      displayName: displayName,
                      email: email,
                      photoUrl: photoUrl,
                    ),
                    const SizedBox(height: 14),

                    // 2. 2-Column Quick-Stat Row
                    Row(
                      children: [
                        _buildStatTile(
                          icon: Icons.fact_check_outlined,
                          value: _totalScreenings,
                          label: 'Screenings',
                          onTap: _openScreeningHistory,
                        ),
                        const SizedBox(width: 12),
                        _buildStatTile(
                          icon: Icons.medication_outlined,
                          value: _activeMedsCount,
                          label: 'Active Meds',
                          onTap: _openMedsTab,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 3. Your Records
                    _buildSectionCard(
                      title: 'Your Records',
                      rows: [
                        _buildSectionRow(
                          icon: Icons.receipt_long_outlined,
                          label: 'Prescription History',
                          onTap: _openPrescriptionHistory,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 4. Preferences (Medication Reminders + Dark Mode switches)
                    _buildSectionCard(
                      title: 'Preferences',
                      rows: [
                        _buildSectionRow(
                          icon: Icons.notifications_outlined,
                          label: 'Medication Reminders',
                          showChevron: false,
                          trailing: SizedBox(
                            height: 28,
                            child: Switch.adaptive(
                              value: _remindersEnabled,
                              activeThumbColor: _p.surface,
                              activeTrackColor: _p.accentDeep,
                              inactiveThumbColor: _p.surface,
                              inactiveTrackColor: _p.border,
                              onChanged: _toggleReminders,
                            ),
                          ),
                          onTap: () => _toggleReminders(!_remindersEnabled),
                        ),
                        _buildSectionRow(
                          icon: Icons.dark_mode_outlined,
                          label: 'Dark Mode',
                          showChevron: false,
                          trailing: SizedBox(
                            height: 28,
                            child: Switch.adaptive(
                              value: _isDarkMode,
                              activeThumbColor: _p.surface,
                              activeTrackColor: _p.accentDeep,
                              inactiveThumbColor: _p.surface,
                              inactiveTrackColor: _p.border,
                              onChanged: _toggleDarkMode,
                            ),
                          ),
                          onTap: () => _toggleDarkMode(!_isDarkMode),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 5. Account & Privacy
                    _buildSectionCard(
                      title: 'Account & Privacy',
                      rows: [
                        _buildSectionRow(
                          icon: Icons.info_outline_rounded,
                          label: 'Medical Disclaimer & About',
                          onTap: _showAboutDisclaimerSheet,
                        ),
                        _buildSectionRow(
                          icon: Icons.logout_rounded,
                          label: 'Sign Out',
                          iconColor: _p.inkSecondary,
                          labelColor: _p.inkPrimary,
                          onTap: _confirmAndSignOut,
                        ),
                        _buildSectionRow(
                          icon: Icons.delete_outline_rounded,
                          label: _isDeletingData
                              ? 'Deleting Data...'
                              : 'Delete My Data',
                          iconColor: _p.danger.withValues(alpha: 0.85),
                          labelColor: _p.danger.withValues(alpha: 0.9),
                          showChevron: false,
                          trailing: _isDeletingData
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _p.danger,
                                  ),
                                )
                              : null,
                          onTap: _isDeletingData
                              ? null
                              : _confirmAndDeleteAllData,
                        ),
                      ],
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

class _DeleteAllDataDialog extends StatefulWidget {
  final HomePalette palette;

  const _DeleteAllDataDialog({required this.palette});

  @override
  State<_DeleteAllDataDialog> createState() => _DeleteAllDataDialogState();
}

class _DeleteAllDataDialogState extends State<_DeleteAllDataDialog> {
  final TextEditingController _confirmController = TextEditingController();
  bool _canDelete = false;

  @override
  void initState() {
    super.initState();
    _confirmController.addListener(() {
      final matches = _confirmController.text.trim().toUpperCase() == 'DELETE';
      if (matches != _canDelete) {
        setState(() => _canDelete = matches);
      }
    });
  }

  @override
  void dispose() {
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return AlertDialog(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: p.border),
      ),
      title: Text(
        'Delete My Data?',
        style: TextStyle(color: p.inkPrimary, fontWeight: FontWeight.w800),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This will permanently erase all skin screenings, uploaded '
            'prescriptions, medication schedules, adherence logs, and saved '
            'profile data from this device and the cloud. This cannot be undone.',
            style: TextStyle(color: p.inkSecondary, fontSize: 13.5, height: 1.4),
          ),
          const SizedBox(height: 14),
          Text(
            'Type DELETE below to confirm:',
            style: TextStyle(
              color: p.inkPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _confirmController,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            decoration: InputDecoration(
              hintText: 'DELETE',
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: p.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: p.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: p.danger, width: 1.4),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(
            'Cancel',
            style: TextStyle(color: p.inkSecondary, fontWeight: FontWeight.w600),
          ),
        ),
        ElevatedButton(
          onPressed: _canDelete ? () => Navigator.pop(context, true) : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: p.danger,
            foregroundColor: Colors.white,
            disabledBackgroundColor: p.border,
            disabledForegroundColor: p.inkMuted,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: const Text(
            'Delete Permanently',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}
