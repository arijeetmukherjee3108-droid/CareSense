import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/sync_service.dart';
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
  static const Color _trackBg = Color(0xFFECEFD9);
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

  Future<void> _completePostLogin({String? fullNameOverride}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_logged_in', true);
    unawaited(SyncService.syncUserProfile(fullNameOverride: fullNameOverride));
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
        return 'No account found for this email. Switch to Sign up.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password. Please try again.';
      case 'email-already-in-use':
        return 'An account already exists with this email. Try logging in.';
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

  Future<void> _showForgotPasswordDialog() async {
    final resetController = TextEditingController(
      text: _emailController.text.trim(),
    );
    bool isSending = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: _bgWhite,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Text(
            'Reset password',
            style: TextStyle(
              color: _navy,
              fontWeight: FontWeight.w800,
              fontSize: 19,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Enter your email address and we\'ll send you a link to reset your password.',
                style: TextStyle(color: _slate, fontSize: 13.5, height: 1.4),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: resetController,
                keyboardType: TextInputType.emailAddress,
                style: const TextStyle(color: _navy, fontSize: 14.5),
                decoration: _inputDecoration(
                  label: 'Email address',
                  hint: 'you@example.com',
                  prefixIcon: Icons.mail_outline_rounded,
                ),
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 8),
                Text(
                  dialogError!,
                  style: const TextStyle(
                    color: _coralPrimary,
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
              child: const Text('Cancel', style: TextStyle(color: _mutedSlate)),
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
                        await FirebaseAuth.instance
                            .sendPasswordResetEmail(email: email);
                        if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Password reset link sent to $email.',
                              ),
                            ),
                          );
                        }
                      } on FirebaseAuthException catch (e) {
                        setDialogState(() {
                          isSending = false;
                          dialogError = _friendlyAuthError(e);
                        });
                      } catch (e) {
                        setDialogState(() {
                          isSending = false;
                          dialogError = 'Could not send reset email: $e';
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: _coralPrimary,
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
        ),
      ),
    );
    resetController.dispose();
  }

  Future<void> _submitEmailAuth() async {
    setState(() => _authError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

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
      await _completePostLogin(fullNameOverride: fullNameOverride);
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        setState(() => _authError = _friendlyAuthError(e));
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

      await FirebaseAuth.instance.signInWithCredential(credential);
      await _completePostLogin();
    } catch (e) {
      if (mounted) {
        final msg = 'Error signing in with Google: $e';
        setState(() => _authError = msg);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
    } finally {
      if (mounted) setState(() => _isGoogleLoading = false);
    }
  }

  InputDecoration _inputDecoration({
    required String label,
    required String hint,
    required IconData prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: _slate, fontSize: 13.5),
      hintStyle: TextStyle(
        color: _mutedSlate.withValues(alpha: 0.7),
        fontSize: 13.5,
      ),
      prefixIcon: Icon(prefixIcon, color: _mutedSlate, size: 20),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: _bgWhite,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: _coralPrimary, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFB84A4A)),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFB84A4A), width: 1.6),
      ),
    );
  }

  Widget _buildGlidingSwitcher() {
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _trackBg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pillWidth = constraints.maxWidth / 2;
          return Stack(
            children: [
              // Smoothly gliding active white pill
              AnimatedAlign(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                alignment: _isSignUp
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Container(
                  width: pillWidth,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    color: _bgWhite,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: [
                      BoxShadow(
                        color: _navy.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _switchMode(false),
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: !_isSignUp
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: !_isSignUp ? _coralPrimary : _mutedSlate,
                          ),
                          child: const Text('Log in'),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _switchMode(true),
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: _isSignUp
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _isSignUp ? _coralPrimary : _mutedSlate,
                          ),
                          child: const Text('Sign up'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isBusy = _isEmailLoading || _isGoogleLoading;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _bgWhite,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top Half: Auto-sliding visual feature carousel
                Container(
                  height: 344,
                  decoration: const BoxDecoration(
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
                          const TextSpan(
                            children: [
                              TextSpan(
                                text: 'Care',
                                style: TextStyle(color: _navy),
                              ),
                              TextSpan(
                                text: 'Sense',
                                style: TextStyle(color: _coralPrimary),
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
                                    style: const TextStyle(
                                      color: _navy,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.3,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    slide.subtitle,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: _slate,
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
                              color: active ? _coralPrimary : _border,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(height: 14),
                    ],
                  ),
                ),

                // Bottom Half: Clean Auth Form
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Dynamic Header with smooth 200ms fade
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: Text(
                          _isSignUp ? 'Create your account' : 'Welcome back',
                          key: ValueKey<bool>(_isSignUp),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: _navy,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Gliding Segmented Control (Log in | Sign up)
                      _buildGlidingSwitcher(),

                      const SizedBox(height: 16),

                      Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Conditional Full Name field (Sign up only)
                            AnimatedSize(
                              duration: const Duration(milliseconds: 250),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topCenter,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                transitionBuilder: (child, animation) =>
                                    FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, -0.12),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                                child: _isSignUp
                                    ? Padding(
                                        key: const ValueKey('full_name_field'),
                                        padding: const EdgeInsets.only(bottom: 12),
                                        child: TextFormField(
                                          controller: _nameController,
                                          textCapitalization:
                                              TextCapitalization.words,
                                          textInputAction: TextInputAction.next,
                                          style: const TextStyle(
                                            color: _navy,
                                            fontSize: 14.5,
                                          ),
                                          decoration: _inputDecoration(
                                            label: 'Full name',
                                            hint: 'e.g., Ananya Rao',
                                            prefixIcon:
                                                Icons.person_outline_rounded,
                                          ),
                                          validator: (val) {
                                            if (!_isSignUp) return null;
                                            if ((val ?? '').trim().isEmpty) {
                                              return 'Enter your full name';
                                            }
                                            return null;
                                          },
                                        ),
                                      )
                                    : const SizedBox.shrink(
                                        key: ValueKey('no_name_field'),
                                      ),
                              ),
                            ),

                            // Email address (preserved across mode switches)
                            TextFormField(
                              controller: _emailController,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: TextInputAction.next,
                              style: const TextStyle(
                                color: _navy,
                                fontSize: 14.5,
                              ),
                              decoration: _inputDecoration(
                                label: 'Email address',
                                hint: 'you@example.com',
                                prefixIcon: Icons.mail_outline_rounded,
                              ),
                              validator: (val) {
                                final text = (val ?? '').trim();
                                if (text.isEmpty) {
                                  return 'Enter your email address';
                                }
                                if (!text.contains('@') || !text.contains('.')) {
                                  return 'Enter a valid email address';
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 12),

                            // Password field
                            TextFormField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              textInputAction: TextInputAction.done,
                              onFieldSubmitted: (_) =>
                                  isBusy ? null : _submitEmailAuth(),
                              style: const TextStyle(
                                color: _navy,
                                fontSize: 14.5,
                              ),
                              decoration: _inputDecoration(
                                label: 'Password',
                                hint: _isSignUp
                                    ? 'Create a password'
                                    : 'Enter your password',
                                prefixIcon: Icons.lock_outline_rounded,
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                    color: _mutedSlate,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                ),
                              ),
                              validator: (val) {
                                final text = val ?? '';
                                if (text.isEmpty) return 'Enter your password';
                                if (_isSignUp && text.length < 6) {
                                  return 'Password must be at least 6 characters';
                                }
                                return null;
                              },
                            ),

                            // Conditional footer row: Forgot password? (Log in) vs live hint (Sign up)
                            AnimatedSize(
                              duration: const Duration(milliseconds: 250),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.topCenter,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                transitionBuilder: (child, animation) =>
                                    FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, -0.1),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                                child: _isSignUp
                                    ? Padding(
                                        key: const ValueKey('pw_hint'),
                                        padding: const EdgeInsets.only(top: 8),
                                        child: Row(
                                          children: [
                                            AnimatedSwitcher(
                                              duration: const Duration(
                                                milliseconds: 180,
                                              ),
                                              child: Icon(
                                                _passwordMeetsLength
                                                    ? Icons.check_circle_rounded
                                                    : Icons.info_outline_rounded,
                                                key: ValueKey<bool>(
                                                  _passwordMeetsLength,
                                                ),
                                                size: 15,
                                                color: _passwordMeetsLength
                                                    ? _success
                                                    : _mutedSlate,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            AnimatedDefaultTextStyle(
                                              duration: const Duration(
                                                milliseconds: 180,
                                              ),
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: _passwordMeetsLength
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                                color: _passwordMeetsLength
                                                    ? _success
                                                    : _mutedSlate,
                                              ),
                                              child: const Text(
                                                'At least 6 characters',
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    : Align(
                                        key: const ValueKey('forgot_pw'),
                                        alignment: Alignment.centerRight,
                                        child: TextButton(
                                          onPressed: isBusy
                                              ? null
                                              : _showForgotPasswordDialog,
                                          style: TextButton.styleFrom(
                                            foregroundColor: _coralPrimary,
                                            splashFactory: NoSplash.splashFactory,
                                            padding: const EdgeInsets.only(
                                              top: 6,
                                              bottom: 2,
                                              left: 8,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize:
                                                MaterialTapTargetSize.shrinkWrap,
                                          ),
                                          child: const Text(
                                            'Forgot password?',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      if (_authError != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: _blushSoft,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: _coralPrimary.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: _coralPrimary,
                                size: 17,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _authError!,
                                  style: const TextStyle(
                                    color: _navy,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),

                      // Tactile Primary Heartbeat Coral CTA
                      _TactilePressButton(
                        enabled: !isBusy,
                        onPressed: _submitEmailAuth,
                        child: Container(
                          height: 52,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isBusy
                                ? _coralPrimary.withValues(alpha: 0.6)
                                : _coralPrimary,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: isBusy
                                ? null
                                : [
                                    BoxShadow(
                                      color: _coralPrimary.withValues(
                                        alpha: 0.24,
                                      ),
                                      blurRadius: 14,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                          ),
                          child: _isEmailLoading
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2.3,
                                  ),
                                )
                              : AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  child: Text(
                                    _isSignUp ? 'Sign up' : 'Log in',
                                    key: ValueKey<bool>(_isSignUp),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      // Subtle divider
                      Row(
                        children: [
                          const Expanded(child: Divider(color: _border)),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text(
                              'or',
                              style: TextStyle(
                                color: _mutedSlate.withValues(alpha: 0.9),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const Expanded(child: Divider(color: _border)),
                        ],
                      ),

                      const SizedBox(height: 14),

                      // Tactile Outlined Google Sign-In Button
                      _TactilePressButton(
                        enabled: !isBusy,
                        onPressed: _signInWithGoogle,
                        child: Container(
                          height: 50,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          decoration: BoxDecoration(
                            color: _bgWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: _border, width: 1.2),
                          ),
                          child: _isGoogleLoading
                              ? const Center(
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: _coralPrimary,
                                    ),
                                  ),
                                )
                              : const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    _GoogleGMark(size: 19),
                                    SizedBox(width: 10),
                                    Flexible(
                                      child: Text(
                                        'Continue with Google',
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: _navy,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      // Footer disclaimer + legal caption
                      const Text(
                        'For informational support only — not a medical diagnosis.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _mutedSlate,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Terms of Service · Privacy Policy',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _mutedSlate,
                          fontSize: 11,
                        ),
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
    return Container(
      width: 244,
      height: 144,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _LoginScreenState._blushTint, width: 1.5),
        boxShadow: [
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
                        color: _LoginScreenState._blushTint,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Center(
                        child: Text(
                          'Rx',
                          style: TextStyle(
                            color: _LoginScreenState._coralPrimary,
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
                          color: _LoginScreenState._border,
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
                    color: _LoginScreenState._surface,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 7),
                Container(
                  height: 7,
                  width: 92,
                  decoration: BoxDecoration(
                    color: _LoginScreenState._surface,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  height: 18,
                  width: 108,
                  decoration: BoxDecoration(
                    color: _LoginScreenState._blushSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Center(
                    child: Text(
                      '500 mg • 1-0-1',
                      style: TextStyle(
                        color: _LoginScreenState._coralPrimary,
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
                    _LoginScreenState._coralPrimary.withValues(alpha: 0.0),
                    _LoginScreenState._coralPrimary,
                    _LoginScreenState._coralPrimary.withValues(alpha: 0.0),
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
                  decoration: const BoxDecoration(
                    color: _LoginScreenState._blushTint,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.notifications_active_rounded,
                    color: _LoginScreenState._coralPrimary,
                    size: 16,
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '08:00 AM • Morning',
                        style: TextStyle(
                          color: _LoginScreenState._navy,
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                      Text(
                        'Take 1 dose after meal',
                        style: TextStyle(
                          color: _LoginScreenState._mutedSlate,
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
                      color: _LoginScreenState._success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Center(
                      child: Text(
                        'Taken ✓',
                        style: TextStyle(
                          color: _LoginScreenState._success,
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
                      color: _LoginScreenState._surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _LoginScreenState._border),
                    ),
                    child: const Center(
                      child: Text(
                        'Snooze 15m',
                        style: TextStyle(
                          color: _LoginScreenState._slate,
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
                  color: _LoginScreenState._coralPrimary,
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
                  color: _LoginScreenState._blushSoft,
                  borderRadius: BorderRadius.circular(12).copyWith(
                    bottomLeft: Radius.zero,
                  ),
                  border: Border.all(color: _LoginScreenState._blushTint),
                ),
                child: const Text(
                  'Morning & night — 1 dose each.',
                  style: TextStyle(
                    color: _LoginScreenState._navy,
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
    return _IllustrationCardFrame(
      child: Center(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _LoginScreenState._surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _LoginScreenState._border),
              ),
              child: const Icon(
                Icons.smartphone_rounded,
                color: _LoginScreenState._navy,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            const Icon(
              Icons.sync_rounded,
              color: _LoginScreenState._coralPrimary,
              size: 24,
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: const BoxDecoration(
                color: _LoginScreenState._blushTint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_done_rounded,
                color: _LoginScreenState._coralPrimary,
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
