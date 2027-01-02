import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/screens/home_screen.dart';
import 'package:frontend/screens/login_screen.dart';
import 'package:frontend/screens/profile_edit_screen.dart';

class SplashScreen extends StatefulWidget {
  final Duration splashDuration;
  final bool? isOnboarded;
  final WidgetBuilder? nextScreenBuilder;

  const SplashScreen({
    super.key,
    this.splashDuration = const Duration(milliseconds: 3200),
    this.isOnboarded,
    this.nextScreenBuilder,
  });

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  static const Color _bgWhite = Color(0xFFFFFFFF);
  static const Color _coralPrimary = Color(0xFF4D6B4B);
  static const Color _coralLight = Color(0xFF789575);
  static const Color _roseGlow = Color(0xFF93AE90);
  static const Color _blushAura = Color(0xFFECEFD9);
  static const Color _blushSurface = Color(0xFFFAFBF7);
  static const Color _midnightNavy = Color(0xFF1F2B21);
  static const Color _taglineNavy = Color(0xFF1F2B21);
  static const Color _coolSlate = Color(0xFF58695A);
  static const Color _trackSlate = Color(0xFFD4DAC2);

  late final AnimationController _mainController;
  late final AnimationController _breathController;

  late final Animation<double> _emblemScale;
  late final Animation<double> _emblemOpacity;
  late final Animation<double> _pulseDraw;
  late final Animation<double> _textOpacity;
  late final Animation<Offset> _textSlide;
  late final Animation<double> _progress;

  Timer? _navTimer;
  bool _navigated = false;
  bool _didPrecacheAssets = false;

  static const List<String> _precachedAssets = [
    'assets/images/rx_scan.png',
    'assets/images/meds_pill.png',
    'assets/images/skin_check.png',
    'assets/images/health_chat.png',
    'assets/images/skin_spot_upload.png',
  ];

  @override
  void initState() {
    super.initState();

    _mainController = AnimationController(
      vsync: this,
      duration: widget.splashDuration,
    );

    _breathController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);

    // 0.0s – 0.8s (0.00 – 0.25 of 3.2s)
    _emblemScale = CurvedAnimation(
      parent: _mainController,
      curve: const Interval(0.0, 0.26, curve: Curves.easeOutBack),
    );
    _emblemOpacity = CurvedAnimation(
      parent: _mainController,
      curve: const Interval(0.0, 0.18, curve: Curves.easeOut),
    );
    _pulseDraw = CurvedAnimation(
      parent: _mainController,
      curve: const Interval(0.08, 0.34, curve: Curves.easeInOutCubic),
    );

    // 0.4s – 1.1s (0.125 – 0.344 of 3.2s)
    _textOpacity = CurvedAnimation(
      parent: _mainController,
      curve: const Interval(0.125, 0.344, curve: Curves.easeOut),
    );
    _textSlide = Tween<Offset>(
      begin: const Offset(0, 12),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _mainController,
        curve: const Interval(0.125, 0.344, curve: Curves.easeOutCubic),
      ),
    );

    // Full glide through splash duration
    _progress = CurvedAnimation(
      parent: _mainController,
      curve: const Interval(0.10, 1.0, curve: Curves.easeInOut),
    );

    _mainController.forward();
    _navTimer = Timer(widget.splashDuration, _navigateNext);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didPrecacheAssets) return;
    _didPrecacheAssets = true;
    for (final path in _precachedAssets) {
      precacheImage(
        AssetImage(path),
        context,
        onError: (_, _) {},
      );
    }
  }

  Widget _resolveNextScreen(BuildContext context) {
    if (widget.nextScreenBuilder != null) {
      return widget.nextScreenBuilder!(context);
    }

    User? user;
    try {
      user = FirebaseAuth.instance.currentUser;
    } catch (_) {
      user = null;
    }

    if (user != null) {
      if (widget.isOnboarded == false) {
        return ProfileEditScreen(onSaved: () {}, isFromLogin: true);
      }
      return const HomeScreen();
    }
    return const LoginScreen();
  }

  void _navigateNext() {
    if (!mounted || _navigated) return;
    _navigated = true;

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 450),
        pageBuilder: (context, animation, secondaryAnimation) =>
            _resolveNextScreen(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(
          opacity: CurvedAnimation(
            parent: animation,
            curve: Curves.easeInOut,
          ),
          child: child,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _navTimer?.cancel();
    _mainController.dispose();
    _breathController.dispose();
    super.dispose();
  }

  Widget _buildWatermark(double size) {
    return Transform.rotate(
      angle: -0.28,
      child: Opacity(
        opacity: 0.055,
        child: CustomPaint(
          size: Size(size, size),
          painter: const _CareSenseEmblemPainter(
            strokeColor: _coralPrimary,
            fillColor: _blushAura,
            sparkColor: _coralPrimary,
            pulseProgress: 1.0,
            isWatermark: true,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _bgWhite,
        body: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            // Balanced low-opacity edge watermark pattern behind foreground content
            Positioned.fill(
              child: IgnorePointer(
                child: ClipRect(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final w = constraints.maxWidth;
                      final h = constraints.maxHeight;
                      final topLeftSize = (w * 0.48).clamp(165.0, 210.0);
                      final upperRightSize = (w * 0.52).clamp(180.0, 225.0);
                      final lowerRightSize = (w * 0.44).clamp(155.0, 195.0);
                      return Stack(
                        clipBehavior: Clip.hardEdge,
                        children: [
                          // Original signature watermark tucked off bottom-left
                          Positioned(
                            left: -88,
                            bottom: -96,
                            child: _buildWatermark(310),
                          ),
                          // Top-left accent watermark bleeding off left/top edge
                          Positioned(
                            left: -topLeftSize * 0.38,
                            top: -topLeftSize * 0.24,
                            child: _buildWatermark(topLeftSize),
                          ),
                          // Upper-right watermark above the center wordmark
                          Positioned(
                            right: -upperRightSize * 0.40,
                            top: h * 0.13,
                            child: _buildWatermark(upperRightSize),
                          ),
                          // Lower-right watermark below tagline & above progress bar
                          Positioned(
                            right: -lowerRightSize * 0.38,
                            bottom: h * 0.15,
                            child: _buildWatermark(lowerRightSize),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),

            // Centered brand lockup + two-line tagline
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        AnimatedBuilder(
                          animation: Listenable.merge([
                            _emblemScale,
                            _emblemOpacity,
                            _pulseDraw,
                            _breathController,
                          ]),
                          builder: (context, _) {
                            final glowAlpha =
                                0.30 + (_breathController.value * 0.12);
                            return Opacity(
                              opacity: _emblemOpacity.value.clamp(0.0, 1.0),
                              child: Transform.scale(
                                scale: _emblemScale.value.clamp(0.0, 1.2),
                                child: Container(
                                  width: 64,
                                  height: 64,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: _roseGlow.withValues(
                                          alpha: glowAlpha,
                                        ),
                                        blurRadius: 24,
                                        spreadRadius: 2,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  child: CustomPaint(
                                    painter: _CareSenseEmblemPainter(
                                      strokeColor: _coralPrimary,
                                      fillColor: _blushSurface,
                                      sparkColor: _coralLight,
                                      pulseProgress: _pulseDraw.value,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: 14),
                        AnimatedBuilder(
                          animation: Listenable.merge([_textOpacity, _textSlide]),
                          builder: (context, child) {
                            return Opacity(
                              opacity: _textOpacity.value.clamp(0.0, 1.0),
                              child: Transform.translate(
                                offset: _textSlide.value,
                                child: child,
                              ),
                            );
                          },
                          child: const Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: 'Care',
                                  style: TextStyle(
                                    color: _midnightNavy,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                TextSpan(
                                  text: 'Sense',
                                  style: TextStyle(
                                    color: _coralPrimary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                            style: TextStyle(
                              fontSize: 38,
                              letterSpacing: -1.0,
                              height: 1.05,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    AnimatedBuilder(
                      animation: Listenable.merge([_textOpacity, _textSlide]),
                      builder: (context, child) {
                        return Opacity(
                          opacity: _textOpacity.value.clamp(0.0, 1.0),
                          child: Transform.translate(
                            offset: _textSlide.value,
                            child: child,
                          ),
                        );
                      },
                      child: const Column(
                        children: [
                          Text(
                            'Smarter daily care',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _taglineNavy,
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.2,
                              height: 1.3,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'for every dose & checkup',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _coolSlate,
                              fontSize: 15,
                              fontWeight: FontWeight.w400,
                              letterSpacing: 0.1,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Minimal footer with ultra-thin animated progress indicator
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(64, 0, 64, 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedBuilder(
                        animation: _progress,
                        builder: (context, _) {
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: Container(
                              height: 2.5,
                              width: double.infinity,
                              color: _trackSlate,
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: _progress.value.clamp(0.0, 1.0),
                                child: Container(
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [_coralPrimary, _coralLight],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'AI Health Companion',
                        style: TextStyle(
                          color: _coolSlate,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          letterSpacing: 1.1,
                        ),
                      ),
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

/// Original geometric CareSense brand emblem:
/// Rounded medical hexagon shield housing an ECG pulse & AI spark node.
class _CareSenseEmblemPainter extends CustomPainter {
  final Color strokeColor;
  final Color fillColor;
  final Color sparkColor;
  final double pulseProgress;
  final bool isWatermark;

  const _CareSenseEmblemPainter({
    required this.strokeColor,
    required this.fillColor,
    required this.sparkColor,
    required this.pulseProgress,
    this.isWatermark = false,
  });

  Path _buildRoundedHexShield(Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final cy = h / 2;
    final r = math.min(w, h) * 0.44;

    final pts = <Offset>[];
    for (int i = 0; i < 6; i++) {
      final angle = -math.pi / 2 + (math.pi / 3) * i;
      pts.add(Offset(cx + r * math.cos(angle), cy + r * math.sin(angle)));
    }

    final path = Path();
    const cornerFraction = 0.22;
    for (int i = 0; i < 6; i++) {
      final prev = pts[(i + 5) % 6];
      final curr = pts[i];
      final next = pts[(i + 1) % 6];

      final start = Offset.lerp(curr, prev, cornerFraction)!;
      final end = Offset.lerp(curr, next, cornerFraction)!;
      if (i == 0) {
        path.moveTo(start.dx, start.dy);
      } else {
        path.lineTo(start.dx, start.dy);
      }
      path.quadraticBezierTo(curr.dx, curr.dy, end.dx, end.dy);
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final shieldPath = _buildRoundedHexShield(size);

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    canvas.drawPath(shieldPath, fillPaint);

    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isWatermark ? 12.0 : 3.2
      ..strokeJoin = StrokeJoin.round
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF789575), Color(0xFF4D6B4B)],
      ).createShader(Offset.zero & size);
    if (isWatermark) {
      borderPaint.shader = null;
      borderPaint.color = strokeColor;
    }
    canvas.drawPath(shieldPath, borderPaint);

    // ECG pulse line across the center
    final pulse = Path()
      ..moveTo(w * 0.22, h * 0.52)
      ..lineTo(w * 0.35, h * 0.52)
      ..lineTo(w * 0.42, h * 0.33)
      ..lineTo(w * 0.51, h * 0.67)
      ..lineTo(w * 0.58, h * 0.46)
      ..lineTo(w * 0.64, h * 0.52)
      ..lineTo(w * 0.78, h * 0.52);

    final pulsePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = isWatermark ? 10.0 : 3.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (pulseProgress >= 0.99) {
      canvas.drawPath(pulse, pulsePaint);
    } else if (pulseProgress > 0.0) {
      for (final metric in pulse.computeMetrics()) {
        final extract = metric.extractPath(0, metric.length * pulseProgress);
        canvas.drawPath(extract, pulsePaint);
      }
    }

    // Minimal AI spark node at the upper right of the pulse peak
    if (pulseProgress > 0.55) {
      final sparkOpacity = ((pulseProgress - 0.55) / 0.45).clamp(0.0, 1.0);
      final sparkCenter = Offset(w * 0.69, h * 0.34);
      final sr = isWatermark ? 18.0 : 4.2;
      final sparkPath = Path()
        ..moveTo(sparkCenter.dx, sparkCenter.dy - sr)
        ..quadraticBezierTo(
          sparkCenter.dx,
          sparkCenter.dy,
          sparkCenter.dx + sr,
          sparkCenter.dy,
        )
        ..quadraticBezierTo(
          sparkCenter.dx,
          sparkCenter.dy,
          sparkCenter.dx,
          sparkCenter.dy + sr,
        )
        ..quadraticBezierTo(
          sparkCenter.dx,
          sparkCenter.dy,
          sparkCenter.dx - sr,
          sparkCenter.dy,
        )
        ..quadraticBezierTo(
          sparkCenter.dx,
          sparkCenter.dy,
          sparkCenter.dx,
          sparkCenter.dy - sr,
        )
        ..close();

      canvas.drawPath(
        sparkPath,
        Paint()..color = sparkColor.withValues(alpha: sparkOpacity),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CareSenseEmblemPainter oldDelegate) {
    return oldDelegate.pulseProgress != pulseProgress ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.sparkColor != sparkColor;
  }
}
