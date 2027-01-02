import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/user_storage.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/care_sense_toast.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'home_screen.dart';
import 'profile_edit_screen.dart';

class _OnboardingSlide {
  final String title;
  final String subtitle;
  final Widget illustration;

  const _OnboardingSlide({
    required this.title,
    required this.subtitle,
    required this.illustration,
  });
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const Color _bgWhite = Color(0xFFFAFBF7);
  static const Color _coralPrimary = Color(0xFF789575);
  static const Color _blushSoft = Color(0xFFE5E8CE);
  static const Color _blushTint = Color(0xFFECEFD9);
  static const Color _navy = Color(0xFF1F2B21);
  static const Color _slate = Color(0xFF58695A);
  static const Color _mutedSlate = Color(0xFF7D8E7E);
  static const Color _border = Color(0xFFD4DAC2);
  static const Color _surface = Color(0xFFFAFBF7);
  static const Color _success = Color(0xFF3F7D58);

  static const int _initialPage = 4000;

  final PageController _pageController = PageController(
    initialPage: _initialPage,
  );
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  Timer? _autoSlideTimer;
  int _currentVirtualPage = _initialPage;
  bool _isSignUp = false;
  bool _obscurePassword = true;
  bool _isEmailLoading = false;
  bool _isGoogleLoading = false;
  bool _passwordMeetsLength = false;
  String? _authError;

  late final List<_OnboardingSlide> _slides = [
    const _OnboardingSlide(
      title: 'Scan Prescriptions in Seconds',
      subtitle: 'Snap a photo and auto-build your schedule with AI.',
      illustration: _ScanIllustration(),
    ),
    const _OnboardingSlide(
      title: 'Never Miss a Dose',
      subtitle: 'Smart reminders & daily adherence tracking that works offline.',
      illustration: _ReminderIllustration(),
    ),
    const _OnboardingSlide(
      title: 'AI Health Companion',
      subtitle: 'Ask medication & symptom questions backed by medical guidance.',
      illustration: _ChatIllustration(),
    ),
    const _OnboardingSlide(
      title: 'Private Cloud Sync',
      subtitle: 'Your records stay synced securely across devices, anytime.',
      illustration: _SyncIllustration(),
    ),
  ];

  @override
  void initState() {
    super.initState();
    _passwordController.addListener(_onPasswordChanged);
    _startAutoSlide();
  }

  void _onPasswordChanged() {
    final meets = _passwordController.text.length >= 6;
    if (meets != _passwordMeetsLength && mounted) {
      setState(() => _passwordMeetsLength = meets);
    }
  }

  void _startAutoSlide() {
    _autoSlideTimer?.cancel();
    _autoSlideTimer = Timer.periodic(const Duration(milliseconds: 3500), (_) {
      if (!mounted || !_pageController.hasClients) return;
      _pageController.nextPage(
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  void _switchMode(bool signUp) {
    if (_isSignUp == signUp) return;
    HapticFeedback.selectionClick();
    setState(() {
      _isSignUp = signUp;
      _authError = null;
    });
  }

  @override
  void dispose() {
    _autoSlideTimer?.cancel();
    _pageController.dispose();
    _passwordController.removeListener(_onPasswordChanged);
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _completePostLogin({
    String? fullNameOverride,
    bool isNewSignUp = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final uid = FirebaseAuth.instance.currentUser?.uid;

    // Always cancel prior local reminders, clear stale in-memory state, and
    // force a fresh Firebase ID token when signing into any account.
    try {
      await NotificationService().cancelAllReminders();
    } catch (_) {}
    SyncService.resetInMemoryState();
    SyncService.forceTokenRefreshForNextRequest();

    // Theme mode is strictly device-level: never reset or override
    // `themeNotifier` or `is_dark_mode` when signing into any account.
    if (uid != null && uid.isNotEmpty) {
      await UserStorage.activateUser(prefs, uid: uid);
    } else {
      await prefs.setBool('is_logged_in', true);
    }

    if (isNewSignUp) {
      await SyncService.syncUserProfile(fullNameOverride: fullNameOverride);
    } else {
      unawaited(SyncService.syncUserProfile(fullNameOverride: fullNameOverride));
    }
    // Pull fresh profile, medications, and dose logs for the signed-in account.
    await SyncService.fetchUserProfile();
    unawaited(SyncService.syncAll());

    bool isOnboarded = await SyncService.isProfileCompletedLocally();
    if (!isOnboarded) {
      final remoteProfile = await SyncService.fetchUserProfile();
      if (remoteProfile != null && remoteProfile['profile_completed'] == true) {
        isOnboarded = true;
      }
    }

    if (!mounted) return;
    if (isOnboarded) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const HomeScreen()),
      );
    } else {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => ProfileEditScreen(
            onSaved: () {},
            isFromLogin: true,
          ),
        ),
      );
    }
  }

  String _friendlyAuthError(FirebaseAuthException e) {
    switch (e.code) {
      case 'user-not-found':
        return 'No account found for this email. Please sign up first.';
      case 'wrong-password':
        return 'Incorrect password. Try again or tap Forgot?';
      case 'invalid-credential':
        return 'Incorrect email or password. Try again or tap Forgot?';
      case 'email-already-in-use':
        return 'An account with this email already exists. Log in instead.';
      case 'weak-password':
        return 'Password is too weak. Use at least 6 characters.';
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait a moment and try again.';
      case 'network-request-failed':
        return 'Network error. Check your connection and try again.';
      default:
        return e.message ?? 'Authentication failed. Please try again.';
    }
  }

  /// Cross-verifies email/password failure causes against backend `POST /auth/check-email`
  /// so Firebase Email Enumeration Protection (`invalid-credential`) still yields
  /// crisp, actionable guidance for all 4 edge cases.
  Future<String> _resolveDetailedAuthError(
    FirebaseAuthException e,
    String email, {
    required bool isSignUp,
  }) async {
    if (e.code == 'user-not-found') {
      return 'No account found for this email. Please sign up first.';
    }

    final shouldCheck = isSignUp
        ? e.code == 'email-already-in-use'
        : (e.code == 'invalid-credential' || e.code == 'wrong-password');
    if (!shouldCheck) {
      return _friendlyAuthError(e);
    }

    final status = await SyncService.checkEmailStatus(email);
    if (status == null) {
      if (e.code == 'wrong-password') {
        return 'Incorrect password. Try again or tap Forgot?';
      }
      return _friendlyAuthError(e);
    }

    final exists = status['exists'] == true;
    final hasGoogle = status['has_google'] == true;
    final hasPassword = status['has_password'] == true;

    if (isSignUp) {
      if (exists && hasGoogle && !hasPassword) {
        return 'This email is linked to Google Sign-In. Tap the Google button to log in.';
      }
      return 'An account with this email already exists. Log in instead.';
    }

    if (!exists) {
      return 'No account found for this email. Please sign up first.';
    }
    if (hasGoogle && !hasPassword) {
      return 'This email is linked to Google Sign-In. Tap the Google button to log in.';
    }
    return 'Incorrect password. Try again or tap Forgot?';
  }

  Future<void> _showForgotPasswordDialog() async {
    final resetController = TextEditingController(
      text: _emailController.text.trim(),
    );
    bool isSending = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isDark = Theme.of(ctx).brightness == Brightness.dark;
          return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E2029) : _bgWhite,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: isDark
                ? const BorderSide(color: Color(0xFF2B2E3B))
                : BorderSide.none,
          ),
          title: Text(
            'Reset password',
            style: TextStyle(
              color: isDark ? Colors.white : _navy,
              fontWeight: FontWeight.w800,
              fontSize: 19,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Enter your email address and we\'ll send you a link to reset your password.',
                style: TextStyle(
                  color: isDark ? const Color(0xFF9A9CA8) : _slate,
                  fontSize: 13.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: resetController,
                keyboardType: TextInputType.emailAddress,
                cursorColor: isDark ? const Color(0xFF34C77B) : null,
                style: TextStyle(
                  color: isDark ? Colors.white : _navy,
                  fontSize: 14.5,
                ),
                decoration: _inputDecoration(
                  isDark: isDark,
                  label: 'Email address',
                  hint: 'you@example.com',
                  prefixIcon: Icons.mail_outline_rounded,
                ),
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 8),
                Text(
                  dialogError!,
                  style: TextStyle(
                    color: isDark ? const Color(0xFFF87171) : _coralPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: isSending ? null : () => Navigator.pop(dialogCtx),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: isDark ? const Color(0xFF9A9CA8) : _mutedSlate,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: isSending
                  ? null
                  : () async {
                      final email = resetController.text.trim();
                      if (email.isEmpty ||
                          !email.contains('@') ||
                          !email.contains('.')) {
                        setDialogState(
                          () => dialogError = 'Please enter a valid email address.',
                        );
                        return;
                      }
                      setDialogState(() {
                        isSending = true;
                        dialogError = null;
                      });
                      try {
                        final status =
                            await SyncService.checkEmailStatus(email);
                        if (status != null) {
                          final exists = status['exists'] == true;
                          final hasGoogle = status['has_google'] == true;
                          final hasPassword = status['has_password'] == true;
                          if (!exists) {
                            setDialogState(() {
                              isSending = false;
                              dialogError =
                                  'No account found for this email. Please sign up first.';
                            });
                            return;
                          }
                          if (hasGoogle && !hasPassword) {
                            setDialogState(() {
                              isSending = false;
                              dialogError =
                                  'This email is linked to Google Sign-In. Tap the Google button to log in.';
                            });
                            return;
                          }
                        }
                        await FirebaseAuth.instance
                            .sendPasswordResetEmail(email: email);
                        if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                        if (mounted) {
                          CareSenseToast.show(
                            context,
                            'Password reset link sent to $email',
                            bottomOffset: 28,
                          );
                        }
                      } on FirebaseAuthException catch (e) {
                        final msg = await _resolveDetailedAuthError(
                          e,
                          email,
                          isSignUp: false,
                        );
                        setDialogState(() {
                          isSending = false;
                          dialogError = msg;
                        });
                      } catch (e) {
                        setDialogState(() {
                          isSending = false;
                          dialogError = 'Could not send reset email: $e';
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor:
                    isDark ? const Color(0xFF1E844E) : _coralPrimary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: isSending
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Text('Send link'),
            ),
          ],
        );
        },
      ),
    );
    resetController.dispose();
  }

  bool _validateFields() {
    if (_isSignUp && _nameController.text.trim().isEmpty) {
      setState(() => _authError = 'Enter your full name');
      return false;
    }
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      setState(() => _authError = 'Enter your email address');
      return false;
    }
    if (!email.contains('@') || !email.contains('.')) {
      setState(() => _authError = 'Enter a valid email address');
      return false;
    }
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _authError = 'Enter your password');
      return false;
    }
    if (_isSignUp && password.length < 6) {
      setState(() => _authError = 'Password must be at least 6 characters');
      return false;
    }
    return true;
  }

  Future<void> _submitEmailAuth() async {
    setState(() => _authError = null);
    if (!_validateFields()) return;

    FocusScope.of(context).unfocus();
    setState(() => _isEmailLoading = true);

    try {
      final email = _emailController.text.trim();
      final password = _passwordController.text;
      String? fullNameOverride;
      if (_isSignUp) {
        final fullName = _nameController.text.trim();
        final cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: email,
          password: password,
        );
        await WalkthroughService.enableForUser(
          cred.user?.uid ?? await WalkthroughService.currentUserId(),
        );
        if (fullName.isNotEmpty) {
          await cred.user?.updateDisplayName(fullName);
          fullNameOverride = fullName;
        }
      } else {
        await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
      }
      await _completePostLogin(
        fullNameOverride: fullNameOverride,
        isNewSignUp: _isSignUp,
      );
    } on FirebaseAuthException catch (e) {
      final message = await _resolveDetailedAuthError(
        e,
        _emailController.text.trim(),
        isSignUp: _isSignUp,
      );
      if (mounted) {
        setState(() => _authError = message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _authError = 'Could not authenticate: $e');
      }
    } finally {
      if (mounted) setState(() => _isEmailLoading = false);
    }
  }

  Future<void> _signInWithGoogle() async {
    setState(() {
      _authError = null;
      _isGoogleLoading = true;
    });

    try {
      final GoogleSignInAccount? googleUser = await GoogleSignIn().signIn();
      if (googleUser == null) {
        if (mounted) setState(() => _isGoogleLoading = false);
        return;
      }

      final GoogleSignInAuthentication googleAuth =
          await googleUser.authentication;
      final AuthCredential credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );

      final cred = await FirebaseAuth.instance.signInWithCredential(credential);
      if (cred.additionalUserInfo?.isNewUser ?? false) {
        await WalkthroughService.enableForUser(
          cred.user?.uid ?? await WalkthroughService.currentUserId(),
        );
      }
      await _completePostLogin();
    } catch (e) {
      debugPrint('Google sign-in failed: $e');
      if (mounted) {
        final sanitized = sanitizeToastMessage(e.toString());
        final msg = sanitized == e.toString()
            ? 'Could not sign in with Google. Please try again.'
            : sanitized;
        setState(() => _authError = msg);
        CareSenseToast.show(
          context,
          msg,
          isError: true,
          bottomOffset: 28,
        );
      }
    } finally {
      if (mounted) setState(() => _isGoogleLoading = false);
    }
  }

  InputDecoration _inputDecoration({
    required bool isDark,
    required String label,
    required String hint,
    required IconData prefixIcon,
    Widget? suffixIcon,
  }) {
    final errorBorderColor =
        isDark ? const Color(0xFFF87171) : const Color(0xFFB84A4A);
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(
        color: isDark ? const Color(0xFF9A9CA8) : _slate,
        fontSize: 13.5,
      ),
      hintStyle: TextStyle(
        color: isDark
            ? const Color(0xFF868C9B)
            : _mutedSlate.withValues(alpha: 0.7),
        fontSize: 13.5,
      ),
      errorStyle: isDark ? const TextStyle(color: Color(0xFFF87171)) : null,
      prefixIcon: Icon(
        prefixIcon,
        color: isDark ? const Color(0xFF868C9B) : _mutedSlate,
        size: 20,
      ),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: isDark ? const Color(0xFF1A1D24) : _bgWhite,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isDark ? const Color(0xFF2D323E) : _border,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isDark ? const Color(0xFF2D323E) : _border,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: isDark ? const Color(0xFF2E8B57) : _coralPrimary,
          width: isDark ? 1.5 : 1.6,
        ),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: errorBorderColor),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: errorBorderColor, width: 1.6),
      ),
    );
  }

  InputDecoration _groupedFieldDecoration({
    required bool isDark,
    required String hint,
  }) {
    final muted = isDark ? const Color(0xFF7E8494) : const Color(0xFF7A7D85);
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: muted,
        fontSize: 14.5,
        fontWeight: FontWeight.w400,
      ),
      filled: false,
      fillColor: Colors.transparent,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 15),
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      errorBorder: InputBorder.none,
      focusedErrorBorder: InputBorder.none,
    );
  }

  Widget _buildGroupedFieldRow({
    required bool isDark,
    required IconData icon,
    required Widget field,
    Widget? trailing,
  }) {
    final iconColor =
        isDark ? const Color(0xFF7E8494) : const Color(0xFF7A7D85);
    return SizedBox(
      height: 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const SizedBox(width: 15),
          Icon(icon, color: iconColor, size: 19),
          const SizedBox(width: 12),
          Expanded(child: field),
          if (trailing != null) ...[
            trailing,
            const SizedBox(width: 10),
          ] else
            const SizedBox(width: 14),
        ],
      ),
    );
  }

  Widget _buildBottomAuthSheet(bool isDark, bool isBusy) {
    final sheetBg = isDark ? const Color(0xFF181A20) : Colors.white;
    final sheetTopBorder =
        isDark ? const Color(0xFF272B36) : const Color(0xFFE4E2D8);
    final groupBg =
        isDark ? const Color(0xFF121318) : const Color(0xFFF7F6F1);
    final groupBorder =
        isDark ? const Color(0xFF2A2E3B) : const Color(0xFFE2E0D6);
    final hairline =
        isDark ? const Color(0xFF232632) : const Color(0xFFE6E4DC);
    final inputText = isDark ? Colors.white : const Color(0xFF14161B);
    final cursorColor =
        isDark ? const Color(0xFF34C77B) : const Color(0xFF18241D);
    final accentLink =
        isDark ? const Color(0xFF34C77B) : const Color(0xFF1F6E43);
    final mutedText =
        isDark ? const Color(0xFF9A9CA8) : const Color(0xFF6A6D76);
    final errorColor =
        isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);

    return Container(
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(
          top: BorderSide(color: sheetTopBorder, width: 1),
        ),
        boxShadow: isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 16,
                  offset: Offset(0, -4),
                ),
              ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Clean left-aligned header
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    ...previousChildren,
                    ?currentChild,
                  ],
                ),
                child: Text(
                  _isSignUp ? 'Create account' : 'Welcome back',
                  key: ValueKey<bool>(_isSignUp),
                  style: TextStyle(
                    color: isDark ? Colors.white : const Color(0xFF14161B),
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Unified Credential Block
              Form(
                key: _formKey,
                child: Container(
                  decoration: BoxDecoration(
                    color: groupBg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: groupBorder, width: 1),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Sign up only: Full name row + divider
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: _isSignUp
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _buildGroupedFieldRow(
                                    isDark: isDark,
                                    icon: Icons.person_outline_rounded,
                                    field: TextField(
                                      controller: _nameController,
                                      textCapitalization:
                                          TextCapitalization.words,
                                      textInputAction: TextInputAction.next,
                                      cursorColor: cursorColor,
                                      style: TextStyle(
                                        color: inputText,
                                        fontSize: 14.5,
                                      ),
                                      decoration: _groupedFieldDecoration(
                                        isDark: isDark,
                                        hint: 'Full name',
                                      ),
                                    ),
                                  ),
                                  Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: hairline,
                                  ),
                                ],
                              )
                            : const SizedBox.shrink(),
                      ),

                      // Email address row
                      _buildGroupedFieldRow(
                        isDark: isDark,
                        icon: Icons.mail_outline_rounded,
                        field: TextField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          cursorColor: cursorColor,
                          style: TextStyle(
                            color: inputText,
                            fontSize: 14.5,
                          ),
                          decoration: _groupedFieldDecoration(
                            isDark: isDark,
                            hint: 'Email address',
                          ),
                        ),
                      ),
                      Divider(height: 1, thickness: 1, color: hairline),

                      // Password row (visibility eye + inline Forgot? link in Log in mode)
                      _buildGroupedFieldRow(
                        isDark: isDark,
                        icon: Icons.lock_outline_rounded,
                        field: TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) =>
                              isBusy ? null : _submitEmailAuth(),
                          cursorColor: cursorColor,
                          style: TextStyle(
                            color: inputText,
                            fontSize: 14.5,
                          ),
                          decoration: _groupedFieldDecoration(
                            isDark: isDark,
                            hint: 'Password',
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!_isSignUp)
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap:
                                    isBusy ? null : _showForgotPasswordDialog,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 8,
                                  ),
                                  child: Text(
                                    'Forgot?',
                                    style: TextStyle(
                                      color: accentLink,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            InkWell(
                              onTap: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              borderRadius: BorderRadius.circular(20),
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  color: isDark
                                      ? const Color(0xFF7E8494)
                                      : const Color(0xFF7A7D85),
                                  size: 19,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Quiet password hint (Sign up mode)
              if (_isSignUp && _authError == null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      _passwordMeetsLength
                          ? Icons.check_circle_rounded
                          : Icons.info_outline_rounded,
                      size: 14,
                      color: _passwordMeetsLength ? accentLink : mutedText,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'At least 6 characters',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: _passwordMeetsLength
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: _passwordMeetsLength ? accentLink : mutedText,
                      ),
                    ),
                  ],
                ),
              ],

              // Inline validation / auth error cleanly below the unified box
              if (_authError != null) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5),
                      child: Icon(
                        Icons.error_outline_rounded,
                        color: errorColor,
                        size: 15,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _authError!,
                        style: TextStyle(
                          color: errorColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ],

              const SizedBox(height: 16),

              // Side-by-side Primary CTA + Compact Google Button
              SizedBox(
                height: 52,
                child: Row(
                  children: [
                    Expanded(
                      child: _TactilePressButton(
                        enabled: !isBusy,
                        onPressed: _submitEmailAuth,
                        child: Container(
                          height: 52,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isDark
                                ? null
                                : (isBusy
                                    ? const Color(0xFF18241D)
                                        .withValues(alpha: 0.6)
                                    : const Color(0xFF18241D)),
                            gradient: isDark
                                ? LinearGradient(
                                    colors: isBusy
                                        ? [
                                            const Color(0xFF1F8750)
                                                .withValues(alpha: 0.6),
                                            const Color(0xFF16693D)
                                                .withValues(alpha: 0.6),
                                          ]
                                        : const [
                                            Color(0xFF1F8750),
                                            Color(0xFF16693D),
                                          ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  )
                                : null,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: _isEmailLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2.2,
                                  ),
                                )
                              : AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 160),
                                  child: Text(
                                    _isSignUp ? 'Create account' : 'Log in',
                                    key: ValueKey<bool>(_isSignUp),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Tooltip(
                      message: 'Continue with Google',
                      child: _TactilePressButton(
                        enabled: !isBusy,
                        onPressed: _signInWithGoogle,
                        child: Container(
                          width: 54,
                          height: 52,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF222530)
                                : Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isDark
                                  ? const Color(0xFF333848)
                                  : const Color(0xFFDDDAD0),
                              width: 1,
                            ),
                          ),
                          child: _isGoogleLoading
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: accentLink,
                                  ),
                                )
                              : const _GoogleGMark(size: 20),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // Mode switch link
              Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _isSignUp
                          ? 'Already have an account? '
                          : 'New to CareSense? ',
                      style: TextStyle(
                        color: mutedText,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _switchMode(!_isSignUp),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          _isSignUp ? 'Log in' : 'Sign up',
                          style: TextStyle(
                            color: accentLink,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Quiet legal footer
              Text(
                'For informational support only — not a medical diagnosis.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: mutedText,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Terms of Service · Privacy Policy',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: mutedText.withValues(alpha: 0.8),
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final bool isBusy = _isEmailLoading || _isGoogleLoading;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121215) : _bgWhite,
        resizeToAvoidBottomInset: true,
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: isDark
                ? const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.0, 0.28, 0.48, 1.0],
                    colors: [
                      Color(0xFF16241D),
                      Color(0xFF131A17),
                      Color(0xFF121215),
                      Color(0xFF121215),
                    ],
                  )
                : null,
          ),
          child: SafeArea(
            bottom: false,
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                // Top Half: Auto-sliding visual feature carousel
                Container(
                  height: 344,
                  decoration: isDark
                      ? null
                      : const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [_blushSoft, _bgWhite],
                          ),
                        ),
                  child: Column(
                    children: [
                      const SizedBox(height: 12),
                      Center(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: 'Care',
                                style: TextStyle(
                                  color: isDark ? Colors.white : _navy,
                                ),
                              ),
                              TextSpan(
                                text: 'Sense',
                                style: TextStyle(
                                  color: isDark
                                      ? const Color(0xFF34C77B)
                                      : _coralPrimary,
                                ),
                              ),
                            ],
                          ),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                      Expanded(
                        child: PageView.builder(
                          controller: _pageController,
                          onPageChanged: (index) {
                            setState(() => _currentVirtualPage = index);
                            _startAutoSlide();
                          },
                          itemBuilder: (context, index) {
                            final slide = _slides[index % _slides.length];
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 28),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Flexible(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: slide.illustration,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    slide.title,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: isDark ? Colors.white : _navy,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.3,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    slide.subtitle,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: isDark
                                          ? const Color(0xFF9A9CA8)
                                          : _slate,
                                      fontSize: 13,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      // Apollo-style segmented progress bars
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(_slides.length, (i) {
                          final activeIndex =
                              _currentVirtualPage % _slides.length;
                          final active = i == activeIndex;
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 280),
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            height: 4,
                            width: active ? 28 : 16,
                            decoration: BoxDecoration(
                              color: active
                                  ? (isDark
                                      ? const Color(0xFF34C77B)
                                      : _coralPrimary)
                                  : (isDark
                                      ? const Color(0xFF333942)
                                      : _border),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(height: 14),
                    ],
                  ),
                ),

                // Bottom Half: Sleek Rounded Bottom Auth Sheet
                Expanded(
                  child: _buildBottomAuthSheet(isDark, isBusy),
                ),
                    ],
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

/// Springy tactile press-scale wrapper (`0.98` on press down, `1.0` on release).
class _TactilePressButton extends StatefulWidget {
  final Widget child;
  final VoidCallback onPressed;
  final bool enabled;

  const _TactilePressButton({
    required this.child,
    required this.onPressed,
    this.enabled = true,
  });

  @override
  State<_TactilePressButton> createState() => _TactilePressButtonState();
}

class _TactilePressButtonState extends State<_TactilePressButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: widget.enabled
          ? (_) {
              setState(() => _pressed = false);
              HapticFeedback.lightImpact();
              widget.onPressed();
            }
          : null,
      onTapCancel: widget.enabled
          ? () => setState(() => _pressed = false)
          : null,
      child: AnimatedScale(
        scale: _pressed ? 0.98 : 1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Custom vector carousel illustrations (no external images, crisp at all DPIs)
// ---------------------------------------------------------------------------

class _IllustrationCardFrame extends StatelessWidget {
  final Widget child;
  const _IllustrationCardFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 244,
      height: 144,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1C2126) : Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isDark ? const Color(0xFF2C3633) : _LoginScreenState._blushTint,
          width: isDark ? 1.0 : 1.5,
        ),
        boxShadow: isDark
            ? const [
                BoxShadow(
                  color: Color(0x55000000),
                  blurRadius: 20,
                  offset: Offset(0, 8),
                ),
              ]
            : [
                BoxShadow(
                  color: _LoginScreenState._coralPrimary.withValues(alpha: 0.08),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
      ),
      child: child,
    );
  }
}

class _ScanIllustration extends StatelessWidget {
  const _ScanIllustration();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent =
        isDark ? const Color(0xFF4ADE80) : _LoginScreenState._coralPrimary;
    return _IllustrationCardFrame(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF173325)
                            : _LoginScreenState._blushTint,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Center(
                        child: Text(
                          'Rx',
                          style: TextStyle(
                            color: accent,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF2B323B)
                              : _LoginScreenState._border,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  height: 7,
                  width: 120,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF2B323B)
                        : _LoginScreenState._surface,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 7),
                Container(
                  height: 7,
                  width: 92,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF2B323B)
                        : _LoginScreenState._surface,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  height: 18,
                  width: 108,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF173325)
                        : _LoginScreenState._blushSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Center(
                    child: Text(
                      '500 mg • 1-0-1',
                      style: TextStyle(
                        color: accent,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: 70,
            child: Container(
              height: 2.5,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    accent.withValues(alpha: 0.0),
                    accent,
                    accent.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReminderIllustration extends StatelessWidget {
  const _ReminderIllustration();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final successColor =
        isDark ? const Color(0xFF4ADE80) : _LoginScreenState._success;
    return _IllustrationCardFrame(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF173325)
                        : _LoginScreenState._blushTint,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.notifications_active_rounded,
                    color: isDark
                        ? const Color(0xFF4ADE80)
                        : _LoginScreenState._coralPrimary,
                    size: 16,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '08:00 AM • Morning',
                        style: TextStyle(
                          color: isDark ? Colors.white : _LoginScreenState._navy,
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                      Text(
                        'Take 1 dose after meal',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF9A9CA8)
                              : _LoginScreenState._mutedSlate,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF173325)
                          : _LoginScreenState._success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Center(
                      child: Text(
                        'Taken ✓',
                        style: TextStyle(
                          color: successColor,
                          fontWeight: FontWeight.w700,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF131419)
                          : _LoginScreenState._surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isDark
                            ? const Color(0xFF2B2E3B)
                            : _LoginScreenState._border,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        'Snooze 15m',
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF9A9CA8)
                              : _LoginScreenState._slate,
                          fontWeight: FontWeight.w600,
                          fontSize: 10.5,
                        ),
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
}

class _ChatIllustration extends StatelessWidget {
  const _ChatIllustration();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return _IllustrationCardFrame(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E844E)
                      : _LoginScreenState._coralPrimary,
                  borderRadius: BorderRadius.circular(12).copyWith(
                    bottomRight: Radius.zero,
                  ),
                ),
                child: const Text(
                  'What does 1-0-1 mean?',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF252834)
                      : _LoginScreenState._blushSoft,
                  borderRadius: BorderRadius.circular(12).copyWith(
                    bottomLeft: Radius.zero,
                  ),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF35394A)
                        : _LoginScreenState._blushTint,
                  ),
                ),
                child: Text(
                  'Morning & night — 1 dose each.',
                  style: TextStyle(
                    color: isDark ? Colors.white : _LoginScreenState._navy,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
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

class _SyncIllustration extends StatelessWidget {
  const _SyncIllustration();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent =
        isDark ? const Color(0xFF4ADE80) : _LoginScreenState._coralPrimary;
    return _IllustrationCardFrame(
      child: Center(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF131419)
                    : _LoginScreenState._surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isDark
                      ? const Color(0xFF2B2E3B)
                      : _LoginScreenState._border,
                ),
              ),
              child: Icon(
                Icons.smartphone_rounded,
                color: isDark ? Colors.white : _LoginScreenState._navy,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              Icons.sync_rounded,
              color: accent,
              size: 24,
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF173325)
                    : _LoginScreenState._blushTint,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.cloud_done_rounded,
                color: accent,
                size: 24,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GoogleGMark extends StatelessWidget {
  final double size;
  const _GoogleGMark({required this.size});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _GoogleGPainter()),
    );
  }
}

class _GoogleGPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.22;
    final rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;

    paint.color = const Color(0xFFEA4335); // Red
    canvas.drawArc(rect, -math.pi * 0.78, math.pi * 0.52, false, paint);

    paint.color = const Color(0xFFFBBC05); // Yellow
    canvas.drawArc(rect, math.pi * 0.78, math.pi * 0.44, false, paint);

    paint.color = const Color(0xFF34A853); // Green
    canvas.drawArc(rect, math.pi * 0.24, math.pi * 0.54, false, paint);

    paint.color = const Color(0xFF4285F4); // Blue
    canvas.drawArc(rect, -math.pi * 0.04, math.pi * 0.28, false, paint);

    final barPaint = Paint()
      ..color = const Color(0xFF4285F4)
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(
      Offset(size.width * 0.50, size.height * 0.50),
      Offset(size.width * 0.94, size.height * 0.50),
      barPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
