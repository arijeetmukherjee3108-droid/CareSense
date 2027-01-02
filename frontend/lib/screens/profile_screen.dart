import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/core/user_storage.dart';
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
  final GlobalKey? quickStatsKey;
  final GlobalKey? preferencesKey;
  final VoidCallback? onStartWalkthrough;
  final bool? isGoogleAccountOverride;
  final Future<String?> Function(String? password)? onDeleteAccountOverride;

  const ProfileScreen({
    super.key,
    this.displayNameOverride,
    this.emailOverride,
    this.photoUrlOverride,
    this.remindersEnabledOverride,
    this.onOpenMeds,
    this.refreshToken = 0,
    this.quickStatsKey,
    this.preferencesKey,
    this.onStartWalkthrough,
    this.isGoogleAccountOverride,
    this.onDeleteAccountOverride,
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
    UserStorage.accountChangedTick.addListener(_onAccountChanged);
    _loadProfileData();
  }

  @override
  void didUpdateWidget(covariant ProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken != oldWidget.refreshToken) {
      _loadProfileData();
    }
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {
      _totalScreenings = 0;
      _activeMedsCount = 0;
      _metaSummary = null;
    });
    _loadProfileData();
  }

  @override
  void dispose() {
    UserStorage.accountChangedTick.removeListener(_onAccountChanged);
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
      final rawMeds =
          prefs.getString(UserStorage.key('saved_medications')) ?? '[]';
      final decoded = jsonDecode(rawMeds);
      final List<dynamic> meds = decoded is List ? decoded : [];
      final ok = await NotificationService().scheduleMedicationReminders(meds);
      if (!ok && mounted) {
        CareSenseToast.showBanner(
          context,
          message: 'Notifications paused',
          actionLabel: 'Enable',
          dismissOnAction: false,
          onAction: () => unawaited(() async {
            final enabled =
                await NotificationService().requestOrOpenNotificationSettings();
            if (enabled) {
              await NotificationService()
                  .scheduleMedicationReminders(meds, promptIfDenied: false);
              CareSenseToast.dismissBanner();
            }
          }()),
        );
      }
    } catch (e) {
      debugPrint('Failed to reschedule medication reminders: $e');
      if (mounted) {
        CareSenseToast.showBanner(
          context,
          message: 'Notifications paused',
          actionLabel: 'Enable',
          dismissOnAction: false,
          onAction: () => unawaited(() async {
            final enabled =
                await NotificationService().requestOrOpenNotificationSettings();
            if (enabled) {
              await _rescheduleSavedReminders(prefs);
              CareSenseToast.dismissBanner();
            }
          }()),
        );
      }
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
    final rawMedsJson =
        prefs.getString(UserStorage.key('saved_medications')) ?? '[]';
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

  Widget _buildGradientButton({
    required String label,
    required VoidCallback onTap,
    double height = 46,
    double radius = 14,
  }) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E844E), Color(0xFF16693D)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showAboutDisclaimerSheet() {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
        final sheetBg = isDark ? const Color(0xFF18191F) : _p.surface;
        final sheetBorder = isDark ? const Color(0xFF2B2E3B) : _p.border;
        final titleColor = isDark ? const Color(0xFFF4F5F8) : _p.inkPrimary;
        final bodyColor = isDark ? const Color(0xFFA8AAB8) : _p.inkPrimary;
        final subColor = isDark ? const Color(0xFF8C8F9E) : _p.inkSecondary;
        final boxBg = isDark ? const Color(0xFF1E2029) : _p.accentSoft;
        final badgeBg = isDark ? const Color(0xFF252834) : _p.accentSoft;
        final badgeFg = isDark ? const Color(0xFF34C77B) : _p.accentDeep;

        return Container(
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: isDark
                ? Border(top: BorderSide(color: sheetBorder))
                : null,
          ),
          child: SafeArea(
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
                          color: isDark ? const Color(0xFF343848) : _p.border,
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
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.science_outlined,
                            color: badgeFg,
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
                                  color: titleColor,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              Text(
                                'CareSense · Informational Research Preview',
                                style: TextStyle(
                                  color: subColor,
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
                        color: bodyColor,
                        fontSize: 13.5,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: boxBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: sheetBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Models & Pipeline',
                            style: TextStyle(
                              color: titleColor,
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
                              color: isDark
                                  ? const Color(0xFFA8AAB8)
                                  : _p.inkSecondary,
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
                      child: isDark
                          ? _buildGradientButton(
                              label: 'Close',
                              onTap: () => Navigator.pop(sheetContext),
                            )
                          : ElevatedButton(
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
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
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
      },
    );
  }

  Future<void> _confirmAndSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E2029) : Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: isDark
                ? const BorderSide(color: Color(0xFF2B2E3B))
                : BorderSide.none,
          ),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
          contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          title: Text(
            'Sign Out?',
            style: TextStyle(
              color: isDark ? Colors.white : const Color(0xFF14161B),
              fontSize: 19,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            'You will need to sign back in to sync your medications and health profile.',
            style: TextStyle(
              color: isDark
                  ? const Color(0xFFA8AAB8)
                  : const Color(0xFF5E616B),
              fontSize: 14,
              height: 1.45,
            ),
          ),
          actions: [
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: isDark
                            ? const Color(0xFF262936)
                            : const Color(0xFFF2F1EA),
                        foregroundColor: isDark
                            ? const Color(0xFFDCE0EA)
                            : const Color(0xFF2A2E2C),
                        side: BorderSide(
                          color: isDark
                              ? const Color(0xFF35394A)
                              : const Color(0xFFE2E0D6),
                        ),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        'Cancel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isDark
                            ? const Color(0xFFC93B44)
                            : const Color(0xFFB91C1C),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        'Sign Out',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _logout(context);
  }

  bool _isGoogleAccount() {
    if (widget.isGoogleAccountOverride != null) {
      return widget.isGoogleAccountOverride!;
    }
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return false;
      return user.providerData.any(
        (p) => p.providerId.toLowerCase() == 'google.com',
      ) && !user.providerData.any(
        (p) => p.providerId.toLowerCase() == 'password',
      );
    } catch (_) {
      return false;
    }
  }

  Future<String?> _performReauthAndDeleteAccount(String? password) async {
    if (widget.onDeleteAccountOverride != null) {
      return widget.onDeleteAccountOverride!(password);
    }

    final User? user;
    try {
      user = FirebaseAuth.instance.currentUser;
    } catch (_) {
      return 'You must be signed in to delete your account.';
    }
    if (user == null) {
      return 'You must be signed in to delete your account.';
    }

    final isGoogle = _isGoogleAccount();
    final uid = user.uid;

    // 1. Re-authenticate BEFORE touching the backend DB so a failed password
    //    or cancelled Google prompt can never leave the account half-deleted.
    try {
      if (isGoogle) {
        final googleUser = await GoogleSignIn().signIn();
        if (googleUser == null) {
          return 'Google confirmation cancelled.';
        }
        final googleAuth = await googleUser.authentication;
        final credential = GoogleAuthProvider.credential(
          accessToken: googleAuth.accessToken,
          idToken: googleAuth.idToken,
        );
        await user.reauthenticateWithCredential(credential);
      } else {
        final email = (user.email ?? '').trim();
        final trimmedPwd = (password ?? '').trim();
        if (email.isEmpty) {
          return 'Could not determine your account email. Please sign in again.';
        }
        if (trimmedPwd.isEmpty) {
          return 'Please enter your current password.';
        }
        final credential = EmailAuthProvider.credential(
          email: email,
          password: password!,
        );
        await user.reauthenticateWithCredential(credential);
      }
    } on FirebaseAuthException catch (e) {
      if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
        return 'Incorrect password. Please try again.';
      }
      if (e.code == 'too-many-requests') {
        return 'Too many attempts. Please wait a moment and try again.';
      }
      if (e.code == 'network-request-failed') {
        return 'Network error. Check your connection and try again.';
      }
      return e.message ?? 'Re-authentication failed. Please try again.';
    } catch (e) {
      debugPrint('Delete account re-auth failed: $e');
      return 'Re-authentication failed. Please try again.';
    }

    // 2. Cascade-delete all server-side user data via DELETE /user.
    try {
      await SyncService.deleteAccountOnServer();
    } catch (e) {
      debugPrint('Server account deletion failed: $e');
      final sanitized = sanitizeToastMessage(e.toString());
      return sanitized == e.toString()
          ? 'Could not delete your cloud data. Please try again.'
          : sanitized;
    }

    // 3. Cancel local reminders & wipe scoped UserStorage (keeps is_dark_mode).
    await SyncService.clearLocalAccountDataForDeletion(uid);

    // 4. Delete Firebase Auth account and sign out of GoogleSignIn if applicable.
    try {
      await user.delete();
    } on FirebaseAuthException catch (e) {
      return e.message ?? 'Could not remove Firebase account. Please try again.';
    }
    if (isGoogle) {
      try {
        await GoogleSignIn().signOut();
      } catch (_) {}
    }
    return null;
  }

  Future<void> _confirmAndDeleteAccount() async {
    final isGoogle = _isGoogleAccount();
    final deleted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DeleteAccountDialog(
        palette: _p,
        isGoogleAccount: isGoogle,
        onConfirmDelete: _performReauthAndDeleteAccount,
      ),
    );
    if (deleted != true || !mounted) return;

    // 5. Clear navigation stack to LoginScreen and show confirmation toast.
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
    CareSenseToast.show(
      context,
      'Your account has been deleted.',
      bottomOffset: 28,
    );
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
      debugPrint('Delete data failed: $e');
      if (!mounted) return;
      final sanitized = sanitizeToastMessage(e.toString());
      final msg = sanitized == e.toString()
          ? 'Could not delete data. Please try again.'
          : sanitized;
      CareSenseToast.show(
        context,
        msg,
        isError: true,
        aboveBottomNav: true,
      );
    } finally {
      if (mounted) setState(() => _isDeletingData = false);
    }
  }

  Future<void> _logout(BuildContext context) async {
    try {
      await NotificationService().cancelAllReminders();
    } catch (_) {}
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    await UserStorage.clearActiveSession(prefs);
    SyncService.resetInMemoryState();

    if (mounted) {
      setState(() {
        _totalScreenings = 0;
        _activeMedsCount = 0;
        _metaSummary = null;
      });
    }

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
        final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E2029) : _p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: isDark
                ? const BorderSide(color: Color(0xFF2B2E3B))
                : BorderSide.none,
          ),
          title: Text(
            'Developer Settings',
            style: TextStyle(
              color: isDark ? const Color(0xFFF4F5F8) : _p.inkPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: TextField(
            controller: controller,
            style: TextStyle(
              color: isDark ? Colors.white : _p.inkPrimary,
            ),
            decoration: InputDecoration(
              labelText: 'API Base URL (Pinggy/Ngrok)',
              labelStyle: isDark
                  ? const TextStyle(color: Color(0xFFA8AAB8))
                  : null,
              hintText: 'https://...',
              hintStyle: isDark
                  ? const TextStyle(color: Color(0xFF7E8190))
                  : null,
              filled: isDark,
              fillColor: isDark ? const Color(0xFF131419) : null,
              border: isDark
                  ? OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFF2B2E3B)),
                    )
                  : null,
              enabledBorder: isDark
                  ? OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFF2B2E3B)),
                    )
                  : null,
              focusedBorder: isDark
                  ? OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: Color(0xFF2EB872),
                        width: 1.2,
                      ),
                    )
                  : null,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () async {
                await ApiConstants.updateBaseUrl(controller.text.trim());
                SyncService.syncAll();
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext);
                }
                if (mounted) {
                  CareSenseToast.show(
                    context,
                    'API URL updated',
                    aboveBottomNav: true,
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor:
                    isDark ? const Color(0xFF2B2E3B) : _p.inkPrimary,
                foregroundColor:
                    isDark ? const Color(0xFFF4F5F8) : _p.surface,
                elevation: 0,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(20, topPadding + 12, 20, 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18191F) : _p.surface,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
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
          color: isDark ? Colors.white : _p.inkPrimary,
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
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2029) : _p.surface,
        borderRadius: BorderRadius.circular(isDark ? 18 : 20),
        border: Border.all(
          color: isDark ? const Color(0xFF2B2E3B) : _p.border,
        ),
        boxShadow: isDark
            ? null
            : [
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
                  color: isDark
                      ? const Color(0xFF343848)
                      : _p.accent.withValues(alpha: 0.45),
                  width: isDark ? 1.5 : 2,
                ),
              ),
              child: CircleAvatar(
                backgroundColor:
                    isDark ? const Color(0xFF252834) : _p.accentSoft,
                backgroundImage: photoUrl != null && photoUrl.isNotEmpty
                    ? NetworkImage(photoUrl)
                    : null,
                child: (photoUrl == null || photoUrl.isEmpty)
                    ? Icon(
                        Icons.person_rounded,
                        size: 30,
                        color: isDark
                            ? const Color(0xFF9A9CA8)
                            : _p.accentDeep,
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
                    color: isDark ? Colors.white : _p.inkPrimary,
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
                      color: isDark
                          ? const Color(0xFFB4B7C5)
                          : _p.inkSecondary,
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
                      color: isDark ? const Color(0xFF8C8F9E) : _p.inkMuted,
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
                            color: isDark
                                ? const Color(0xFF34C77B)
                                : _p.accentDeep,
                            fontSize: 13,
                            fontWeight: isDark
                                ? FontWeight.w600
                                : FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.arrow_right_rounded,
                          size: 18,
                          color: isDark
                              ? const Color(0xFF34C77B)
                              : _p.accentDeep,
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
    required bool isDark,
  }) {
    return Expanded(
      child: SquishyCard(
        pressedScale: 0.96,
        selectionHaptic: true,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E2029) : _p.surface,
            borderRadius: BorderRadius.circular(isDark ? 16 : 18),
            border: Border.all(
              color: isDark ? const Color(0xFF2B2E3B) : _p.border,
            ),
            boxShadow: isDark
                ? null
                : [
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
                  color: isDark ? const Color(0xFF252834) : _p.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  size: 19,
                  color: isDark ? const Color(0xFF34C77B) : _p.accentDeep,
                ),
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
                        color: isDark ? Colors.white : _p.inkPrimary,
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
                        color: isDark
                            ? const Color(0xFF9A9CA8)
                            : _p.inkSecondary,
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
    required bool isDark,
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
                color: isDark ? const Color(0xFF2EB872) : _p.accentDeep,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(width: 9),
            Text(
              title,
              style: TextStyle(
                color: isDark ? Colors.white : _p.inkPrimary,
                fontSize: 15,
                fontWeight: isDark ? FontWeight.w600 : FontWeight.w800,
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
            color: isDark
                ? const Color(0xFF272A36)
                : _p.border.withValues(alpha: 0.65),
          ),
        );
      }
    }

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2029) : _p.surface,
        borderRadius: BorderRadius.circular(isDark ? 18 : 20),
        border: Border.all(
          color: isDark ? const Color(0xFF2B2E3B) : _p.border,
        ),
        boxShadow: isDark
            ? null
            : [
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
    required bool isDark,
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
              color: iconColor ??
                  (isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: labelColor ??
                      (isDark ? const Color(0xFFF2F3F7) : _p.inkPrimary),
                  fontSize: 14.5,
                  fontWeight: isDark ? FontWeight.w500 : FontWeight.w600,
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
                color: isDark ? const Color(0xFF6E7180) : _p.inkMuted,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSwitch({
    required bool value,
    required bool isDark,
    required ValueChanged<bool> onChanged,
  }) {
    if (!isDark) {
      return SizedBox(
        height: 28,
        child: Switch.adaptive(
          value: value,
          activeThumbColor: _p.surface,
          activeTrackColor: _p.accentDeep,
          inactiveThumbColor: _p.surface,
          inactiveTrackColor: _p.border,
          onChanged: onChanged,
        ),
      );
    }
    return SizedBox(
      height: 28,
      child: Switch(
        value: value,
        activeThumbColor: Colors.white,
        activeTrackColor: const Color(0xFF1E844E),
        inactiveThumbColor: const Color(0xFF9A9CA8),
        inactiveTrackColor: const Color(0xFF2D303E),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : const Color(0xFF3B3F50),
        ),
        trackOutlineWidth: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? 0.0 : 1.0,
        ),
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final user = _safeCurrentUser();
    final displayName =
        widget.displayNameOverride ?? user?.displayName ?? 'Arijeet Mukherjee';
    final email = widget.emailOverride ?? user?.email ?? '';
    final photoUrl = widget.photoUrlOverride ?? user?.photoURL;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121215) : _p.canvas,
        body: Column(
          children: [
            _buildHeader(context, isDark),
            Expanded(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Clean Horizontal Hero Card (single Edit profile entry point)
                    _buildHeroCard(
                      displayName: displayName,
                      email: email,
                      photoUrl: photoUrl,
                      isDark: isDark,
                    ),
                    const SizedBox(height: 14),

                    // 2. 2-Column Quick-Stat Row
                    Row(
                      key: widget.quickStatsKey,
                      children: [
                        _buildStatTile(
                          icon: Icons.fact_check_outlined,
                          value: _totalScreenings,
                          label: 'Screenings',
                          onTap: _openScreeningHistory,
                          isDark: isDark,
                        ),
                        const SizedBox(width: 12),
                        _buildStatTile(
                          icon: Icons.medication_outlined,
                          value: _activeMedsCount,
                          label: 'Active Meds',
                          onTap: _openMedsTab,
                          isDark: isDark,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 3. Your Records
                    _buildSectionCard(
                      title: 'Your Records',
                      isDark: isDark,
                      rows: [
                        _buildSectionRow(
                          icon: Icons.receipt_long_outlined,
                          label: 'Prescription History',
                          onTap: _openPrescriptionHistory,
                          isDark: isDark,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 4. Preferences (Medication Reminders + Dark Mode switches)
                    KeyedSubtree(
                      key: widget.preferencesKey,
                      child: _buildSectionCard(
                        title: 'Preferences',
                        isDark: isDark,
                        rows: [
                          _buildSectionRow(
                            icon: Icons.notifications_outlined,
                            label: 'Medication Reminders',
                            showChevron: false,
                            isDark: isDark,
                            trailing: _buildSwitch(
                              value: _remindersEnabled,
                              isDark: isDark,
                              onChanged: _toggleReminders,
                            ),
                            onTap: () => _toggleReminders(!_remindersEnabled),
                          ),
                          _buildSectionRow(
                            icon: Icons.dark_mode_outlined,
                            label: 'Dark Mode',
                            showChevron: false,
                            isDark: isDark,
                            trailing: _buildSwitch(
                              value: _isDarkMode,
                              isDark: isDark,
                              onChanged: _toggleDarkMode,
                            ),
                            onTap: () => _toggleDarkMode(!_isDarkMode),
                          ),
                          if (widget.onStartWalkthrough != null)
                            _buildSectionRow(
                              icon: Icons.auto_awesome_outlined,
                              label: 'App Walkthrough',
                              onTap: widget.onStartWalkthrough,
                              isDark: isDark,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 5. Account & Privacy
                    _buildSectionCard(
                      title: 'Account & Privacy',
                      isDark: isDark,
                      rows: [
                        _buildSectionRow(
                          icon: Icons.info_outline_rounded,
                          label: 'Medical Disclaimer & About',
                          onTap: _showAboutDisclaimerSheet,
                          isDark: isDark,
                        ),
                        _buildSectionRow(
                          icon: Icons.logout_rounded,
                          label: 'Sign Out',
                          isDark: isDark,
                          iconColor: isDark
                              ? const Color(0xFF9A9CA8)
                              : _p.inkSecondary,
                          labelColor: isDark
                              ? const Color(0xFFF2F3F7)
                              : _p.inkPrimary,
                          onTap: _confirmAndSignOut,
                        ),
                        _buildSectionRow(
                          icon: Icons.person_remove_outlined,
                          label: 'Delete Account',
                          isDark: isDark,
                          iconColor: isDark
                              ? const Color(0xFFE07A7A)
                              : _p.danger.withValues(alpha: 0.78),
                          labelColor: isDark
                              ? const Color(0xFFE07A7A)
                              : _p.danger.withValues(alpha: 0.82),
                          showChevron: false,
                          onTap: _confirmAndDeleteAccount,
                        ),
                        _buildSectionRow(
                          icon: Icons.delete_outline_rounded,
                          label: _isDeletingData
                              ? 'Deleting Data...'
                              : 'Delete My Data',
                          isDark: isDark,
                          iconColor: isDark
                              ? const Color(0xFFF87171)
                              : _p.danger.withValues(alpha: 0.85),
                          labelColor: isDark
                              ? const Color(0xFFF87171)
                              : _p.danger.withValues(alpha: 0.9),
                          showChevron: false,
                          trailing: _isDeletingData
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: isDark
                                        ? const Color(0xFFF87171)
                                        : _p.danger,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF1E2029) : Colors.white;
    final border = isDark ? const Color(0xFF2B2E3B) : p.border;
    final titleColor = isDark ? Colors.white : const Color(0xFF14161B);
    final bodyColor =
        isDark ? const Color(0xFFA8AAB8) : const Color(0xFF5E616B);

    return AlertDialog(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: isDark ? BorderSide(color: border) : BorderSide.none,
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      title: Text(
        'Delete My Data?',
        style: TextStyle(
          color: titleColor,
          fontSize: 19,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This will permanently erase all skin screenings, uploaded '
            'prescriptions, medication schedules, adherence logs, and saved '
            'profile data from this device and the cloud. This cannot be undone.',
            style: TextStyle(color: bodyColor, fontSize: 14, height: 1.45),
          ),
          const SizedBox(height: 14),
          Text(
            'Type DELETE below to confirm:',
            style: TextStyle(
              color: titleColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _confirmController,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            style: TextStyle(color: isDark ? Colors.white : p.inkPrimary),
            decoration: InputDecoration(
              hintText: 'DELETE',
              hintStyle: isDark
                  ? const TextStyle(color: Color(0xFF7E8190))
                  : null,
              filled: true,
              fillColor: isDark ? const Color(0xFF131419) : Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: isDark ? const Color(0xFFC93B44) : const Color(0xFFB91C1C),
                  width: 1.4,
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: isDark
                        ? const Color(0xFF262936)
                        : const Color(0xFFF2F1EA),
                    foregroundColor: isDark
                        ? const Color(0xFFDCE0EA)
                        : const Color(0xFF2A2E2C),
                    side: BorderSide(
                      color: isDark
                          ? const Color(0xFF35394A)
                          : const Color(0xFFE2E0D6),
                    ),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Cancel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed:
                      _canDelete ? () => Navigator.pop(context, true) : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isDark
                        ? const Color(0xFFC93B44)
                        : const Color(0xFFB91C1C),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor:
                        isDark ? const Color(0xFF2A2D3A) : p.border,
                    disabledForegroundColor:
                        isDark ? const Color(0xFF6E7180) : p.inkMuted,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Delete Permanently',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _DeleteAccountDialog extends StatefulWidget {
  final HomePalette palette;
  final bool isGoogleAccount;
  final Future<String?> Function(String? password) onConfirmDelete;

  const _DeleteAccountDialog({
    required this.palette,
    required this.isGoogleAccount,
    required this.onConfirmDelete,
  });

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _isSubmitting = false;
  String? _errorText;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    if (!widget.isGoogleAccount && _passwordController.text.trim().isEmpty) {
      setState(() => _errorText = 'Please enter your current password.');
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorText = null;
    });

    final error = await widget.onConfirmDelete(
      widget.isGoogleAccount ? null : _passwordController.text,
    );

    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _isSubmitting = false;
        _errorText = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF1E2029) : Colors.white;
    final border = isDark ? const Color(0xFF2B2E3B) : p.border;
    final titleColor = isDark ? Colors.white : const Color(0xFF14161B);
    final bodyColor =
        isDark ? const Color(0xFFA8AAB8) : const Color(0xFF5E616B);
    final dangerBg =
        isDark ? const Color(0xFFC93B44) : const Color(0xFFB91C1C);

    return AlertDialog(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: isDark ? BorderSide(color: border) : BorderSide.none,
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      title: Text(
        'Delete Account?',
        style: TextStyle(
          color: titleColor,
          fontSize: 19,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'All medications, dose logs, skin screenings, and health profile '
            'data will be permanently erased and cannot be undone.',
            style: TextStyle(color: bodyColor, fontSize: 14, height: 1.45),
          ),
          const SizedBox(height: 14),
          if (widget.isGoogleAccount)
            Text(
              "You'll be asked to confirm with Google before deletion.",
              style: TextStyle(
                color: titleColor,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            )
          else ...[
            Text(
              'Enter your current password to confirm:',
              style: TextStyle(
                color: titleColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              enabled: !_isSubmitting,
              autocorrect: false,
              enableSuggestions: false,
              style: TextStyle(color: isDark ? Colors.white : p.inkPrimary),
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: 'Current password',
                hintStyle: isDark
                    ? const TextStyle(color: Color(0xFF7E8190))
                    : null,
                filled: true,
                fillColor: isDark ? const Color(0xFF131419) : Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                suffixIcon: IconButton(
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                    color: isDark
                        ? const Color(0xFF8C8F9E)
                        : const Color(0xFF6C6E78),
                  ),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: dangerBg, width: 1.4),
                ),
              ),
            ),
          ],
          if (_errorText != null) ...[
            const SizedBox(height: 8),
            Text(
              _errorText!,
              style: TextStyle(
                color: isDark ? const Color(0xFFF87171) : dangerBg,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
      actions: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed:
                      _isSubmitting ? null : () => Navigator.pop(context, false),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: isDark
                        ? const Color(0xFF262936)
                        : const Color(0xFFF2F1EA),
                    foregroundColor: isDark
                        ? const Color(0xFFDCE0EA)
                        : const Color(0xFF2A2E2C),
                    side: BorderSide(
                      color: isDark
                          ? const Color(0xFF35394A)
                          : const Color(0xFFE2E0D6),
                    ),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Cancel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed: _isSubmitting ? null : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: dangerBg,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: dangerBg.withValues(alpha: 0.6),
                    disabledForegroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Delete permanently',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
