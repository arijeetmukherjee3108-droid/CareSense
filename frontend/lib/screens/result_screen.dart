import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend/core/app_routes.dart';
import 'package:frontend/core/home_palette.dart';
import 'package:frontend/widgets/app_walkthrough_overlay.dart';
import 'package:frontend/widgets/squishy_card.dart';

import 'ai_first_aid_screen.dart';
import 'home_screen.dart';

enum _GradCamViewMode { split, heatmap, original }

const Map<String, String> _kClassNames = {
  'nv': 'Melanocytic Nevus',
  'mel': 'Melanoma',
  'bkl': 'Benign Keratosis-like Lesion',
  'bcc': 'Basal Cell Carcinoma',
  'akiec': 'Actinic Keratoses',
  'vasc': 'Vascular Lesion',
  'df': 'Dermatofibroma',
};

const Map<String, String> _kClassPlainLabels = {
  'nv': 'Common pigmented mole',
  'mel': 'Pigment-cell skin lesion — prompt check advised',
  'bkl': 'Non-cancerous age-related or waxy skin growth',
  'bcc': 'Slow-growing skin lesion — dermatologist check advised',
  'akiec': 'Sun-damaged rough spot — medical review advised',
  'vasc': 'Benign blood-vessel skin mark',
  'df': 'Harmless firm skin bump',
};

class ResultScreen extends StatefulWidget {
  final String prediction;
  final double confidence;
  final String riskTier;
  final String message;
  final String? heatmapBase64;
  final String? originalImagePath;
  final Uint8List? originalImageBytes;
  final int? age;
  final String? gender;
  final String? localization;
  final double? hairRatio;
  final String? occlusionZone;
  final bool hairRemovalApplied;
  final String? qualityWarning;

  const ResultScreen({
    super.key,
    required this.prediction,
    required this.confidence,
    required this.riskTier,
    required this.message,
    this.heatmapBase64,
    this.originalImagePath,
    this.originalImageBytes,
    this.age,
    this.gender,
    this.localization,
    this.hairRatio,
    this.occlusionZone,
    this.hairRemovalApplied = false,
    this.qualityWarning,
  });

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen>
    with TickerProviderStateMixin {
  static const Color _researchBannerBg = Color(0xFFF4F5EA);
  static const Color _deepForest = Color(0xFF1E2B22);
  static const Color _titleInk = Color(0xFF18241C);
  static const Color _subtitleInk = Color(0xFF5B685E);
  static const Color _metaInk = Color(0xFF647066);
  static const Color _guidanceInk = Color(0xFF334037);
  static const Color _subtleDivider = Color(0xFFEAEFE3);
  static const Color _ringTrack = Color(0xFFEEF1E8);
  static const Color _outlineBorder = Color(0xFFCFD7C5);

  final HomePalette _p = HomePalette.active;

  late final AnimationController _entranceController;
  late final AnimationController _nudgeController;
  late final Animation<double> _nudgeAnimation;

  Uint8List? _heatmapBytes;
  Uint8List? _originalBytes;
  _GradCamViewMode _viewMode = _GradCamViewMode.split;
  double _splitFraction = 0.55;
  bool _crossedMidpoint = false;
  bool _userDraggedSplit = false;
  bool _didStartAnimations = false;

  // Contextual first-visit walkthrough keys & controller.
  final GlobalKey _wkVerdictKey = GlobalKey();
  final GlobalKey _wkGradCamKey = GlobalKey();
  final GlobalKey _wkAskAiKey = GlobalKey();
  late final AppWalkthroughController _walkthroughController;

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  bool get _hasOriginal =>
      _originalBytes != null && _originalBytes!.isNotEmpty;

  bool get _hasHeatmap => _heatmapBytes != null && _heatmapBytes!.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _walkthroughController = AppWalkthroughController(
      contextProvider: () => context,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeStartPageWalkthrough();
    });

    _heatmapBytes = _decodeBase64Safe(widget.heatmapBase64);
    _originalBytes = _loadOriginalBytes();
    if (!_hasOriginal) {
      _viewMode = _GradCamViewMode.heatmap;
    }

    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    );

    _nudgeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _nudgeAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.35, end: 0.62)
            .chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.62, end: 0.50)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 50,
      ),
    ]).animate(_nudgeController);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didStartAnimations) {
      _didStartAnimations = true;
      if (_reduceMotion) {
        _entranceController.value = 1.0;
        _splitFraction = 0.50;
      } else {
        _entranceController.forward();
        if (_hasOriginal && _hasHeatmap) {
          _nudgeController.forward();
        }
      }
    }
  }

  Future<void> _maybeStartPageWalkthrough() async {
    final userId = await WalkthroughService.currentUserId();
    final shouldShow = await WalkthroughService.shouldShowForTab(
      'result',
      userId: userId,
    );
    if (!shouldShow || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 260));
    if (!mounted) return;
    await _walkthroughController.startTabTour(
      userId: userId,
      tabKey: 'result',
      tabLabel: 'Result',
      steps: [
        WalkthroughStep(
          targetKey: _wkVerdictKey,
          title: 'Confidence & Risk Summary',
          description:
              'Informational screening result — not a medical diagnosis.',
          borderRadius: 18,
        ),
        WalkthroughStep(
          targetKey: _wkGradCamKey,
          isAvailable: () => _hasHeatmap,
          title: 'AI Attention Map',
          description:
              'Drag the slider or switch between Split, Heatmap, and Original.',
          borderRadius: 18,
        ),
        WalkthroughStep(
          targetKey: _wkAskAiKey,
          title: 'Ask AI About Result',
          description:
              'Jump straight to Dermatology AI chat with this result attached.',
          borderRadius: 14,
        ),
      ],
    );
  }

  @override
  void dispose() {
    _walkthroughController.dispose();
    _entranceController.dispose();
    _nudgeController.dispose();
    super.dispose();
  }

  Uint8List? _decodeBase64Safe(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return base64Decode(raw.trim());
    } catch (_) {
      return null;
    }
  }

  Uint8List? _loadOriginalBytes() {
    if (widget.originalImageBytes != null &&
        widget.originalImageBytes!.isNotEmpty) {
      return widget.originalImageBytes;
    }
    final path = widget.originalImagePath;
    if (path != null && path.trim().isNotEmpty) {
      try {
        final file = File(path);
        if (file.existsSync()) {
          return file.readAsBytesSync();
        }
      } catch (_) {}
    }
    return null;
  }

  String _formatLocation(String raw) {
    if (raw.isEmpty) return raw;
    return raw.substring(0, 1).toUpperCase() + raw.substring(1);
  }

  _VerdictStyle _resolveVerdict(bool isDark) {
    final conf = widget.confidence.clamp(0.0, 1.0);
    final isHigh = widget.riskTier.toLowerCase().contains('high');

    if (isHigh) {
      if (conf >= 0.75) {
        return _VerdictStyle(
          label: 'HIGH RISK',
          accent: isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C),
          recommendation:
              'Prompt dermatologist consultation is strongly advised.',
        );
      }
      return _VerdictStyle(
        label: 'POSSIBLE HIGH RISK',
        accent: isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C),
        recommendation:
            'Prompt dermatologist evaluation is recommended.',
      );
    }

    if (conf >= 0.85) {
      return _VerdictStyle(
        label: 'BENIGN',
        accent: isDark ? const Color(0xFF4ADE80) : const Color(0xFF1F6E43),
        recommendation:
            'Routine monitoring recommended. Consult a doctor if you notice any changes.',
      );
    }

    if (conf >= 0.50) {
      return _VerdictStyle(
        label: 'LOW / MODERATE',
        accent: isDark ? const Color(0xFFF5B041) : const Color(0xFFB4690E),
        recommendation:
            'Routine monitoring recommended. Consult a doctor if you notice any changes.',
      );
    }

    return _VerdictStyle(
      label: 'UNCERTAIN',
      accent: isDark ? const Color(0xFFF5B041) : const Color(0xFFB4690E),
      recommendation:
          'Confidence is low — consider a clearer photo or a dermatologist check.',
    );
  }

  Widget _buildStaggeredBlock({
    required int index,
    required Widget child,
    double slideY = 0.06,
  }) {
    final start = (index * 0.11).clamp(0.0, 0.5);
    final end = (start + 0.50).clamp(0.0, 1.0);
    final animation = CurvedAnimation(
      parent: _entranceController,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (_, inner) {
        final t = animation.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - t) * (slideY * 220)),
            child: inner,
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(10, topPadding + 8, 16, 14),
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
      child: Row(
        children: [
          IconButton(
            onPressed: () {
              HapticFeedback.selectionClick();
              Navigator.maybePop(context);
            },
            icon: Icon(
              Icons.arrow_back_rounded,
              color: isDark ? Colors.white : _p.inkPrimary,
            ),
            tooltip: 'Back',
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Analysis Result',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? Colors.white : _p.inkPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  'Skin Spot Check',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? const Color(0xFF9A9CA8)
                        : _p.inkSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool get _hasQualityWarning =>
      widget.qualityWarning != null && widget.qualityWarning!.trim().isNotEmpty;

  Widget _buildQualityWarningBanner(bool isDark) {
    if (!_hasQualityWarning) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2B2114) : const Color(0xFFFDF6E7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? const Color(0xFF5A411F) : const Color(0xFFE7D3A8),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.photo_camera_outlined,
              size: 16,
              color:
                  isDark ? const Color(0xFFF5B041) : const Color(0xFF9A6A1F),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              widget.qualityWarning!.trim(),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: isDark
                    ? const Color(0xFFFDE68A)
                    : const Color(0xFF5D4316),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResearchNotice(bool isDark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A1C24) : _researchBannerBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? const Color(0xFF2B2E3B) : _p.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.science_outlined,
              size: 14,
              color: isDark ? const Color(0xFF9A9CA8) : _p.accentDeep,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Research preview · Trained on HAM10000 dermoscopic images (not validated for phone photos).',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.3,
                fontWeight: FontWeight.w500,
                color: isDark ? const Color(0xFF9A9CA8) : _p.inkSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroCard(
    _VerdictStyle verdict,
    String displayName,
    String plainLabel,
    bool isDark,
  ) {
    final conf = widget.confidence.clamp(0.0, 1.0);
    final metaParts = <String>[
      if (widget.age != null && widget.age! > 0) '${widget.age} yrs',
      if (widget.gender != null && widget.gender!.trim().isNotEmpty)
        widget.gender!.trim(),
      if (widget.localization != null && widget.localization!.trim().isNotEmpty)
        _formatLocation(widget.localization!.trim()),
    ];

    return SquishyCard(
      pressedScale: 0.98,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E2029) : Colors.white,
          borderRadius: BorderRadius.circular(isDark ? 18 : 24),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Editorial asymmetric split row
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Status kicker (no pill/box)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: verdict.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Flexible(
                            child: Text(
                              verdict.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: verdict.accent,
                                letterSpacing: 1.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        displayName,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: isDark ? Colors.white : _titleInk,
                          letterSpacing: -0.4,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        plainLabel,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: isDark
                              ? const Color(0xFF9A9CA8)
                              : _subtitleInk,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                // Compact 94x94 animated confidence ring
                SizedBox(
                  width: 94,
                  height: 94,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(
                      begin: _reduceMotion ? conf : 0.0,
                      end: conf,
                    ),
                    duration: _reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 900),
                    curve: Curves.easeOutCubic,
                    builder: (_, animatedValue, _) {
                      return CustomPaint(
                        painter: _ConfidenceRingPainter(
                          progress: animatedValue,
                          accentColor: verdict.accent,
                          trackColor:
                              isDark ? const Color(0xFF2A2D3A) : _ringTrack,
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(13),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${(animatedValue * 100).toStringAsFixed(1)}%',
                                    style: TextStyle(
                                      fontSize: 17,
                                      height: 1.05,
                                      fontWeight: FontWeight.w800,
                                      color: isDark ? Colors.white : _titleInk,
                                      letterSpacing: -0.3,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'CONFIDENCE',
                                    style: TextStyle(
                                      fontSize: 8.5,
                                      fontWeight: FontWeight.w600,
                                      color: isDark
                                          ? const Color(0xFF8C8F9E)
                                          : _metaInk,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),

            // Typographic metadata line (no chips/boxes)
            if (metaParts.isNotEmpty) ...[
              Container(
                height: 1,
                width: double.infinity,
                margin: const EdgeInsets.symmetric(vertical: 14),
                color: isDark ? const Color(0xFF272A36) : _subtleDivider,
              ),
              Row(
                children: [
                  Icon(
                    Icons.person_outline_rounded,
                    size: 14,
                    color: isDark ? const Color(0xFFA8AAB8) : _metaInk,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      metaParts.join('  ·  '),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: isDark ? const Color(0xFFA8AAB8) : _metaInk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ] else
              const SizedBox(height: 16),

            // Left accent bar guidance note (no inner box)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: verdict.accent,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      '${verdict.recommendation} Informational only — not a medical diagnosis.',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color:
                            isDark ? const Color(0xFFDCE0EA) : _guidanceInk,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openZoomableHeatmap() {
    if (!_hasHeatmap) return;
    HapticFeedback.selectionClick();
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.82),
      builder: (dialogContext) => GestureDetector(
        onTap: () => Navigator.pop(dialogContext),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              Center(
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.0,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Image.memory(
                      _heatmapBytes!,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
              Positioned(
                top: MediaQuery.paddingOf(dialogContext).top + 12,
                right: 16,
                child: IconButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.16),
                  ),
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModePill(_GradCamViewMode mode, String label, bool isDark) {
    final selected = _viewMode == mode;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_viewMode == mode) return;
        HapticFeedback.selectionClick();
        setState(() => _viewMode = mode);
      },
      child: AnimatedContainer(
        duration:
            _reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isDark
              ? (selected ? const Color(0xFF1E844E) : const Color(0xFF131419))
              : (selected ? _deepForest : _p.surface),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: isDark
                ? (selected
                    ? const Color(0xFF1E844E)
                    : const Color(0xFF2B2E3B))
                : (selected ? _deepForest : _p.border),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected
                ? (isDark ? FontWeight.w600 : FontWeight.w700)
                : FontWeight.w500,
            color: isDark
                ? (selected ? Colors.white : const Color(0xFFC8CAD6))
                : (selected ? _p.surface : _p.inkSecondary),
          ),
        ),
      ),
    );
  }

  Widget _buildCornerTag(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xB3121215),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: Colors.white,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _buildSplitComparator(double fraction, bool isDark) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final dividerX = width * fraction;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) {
            if (!_userDraggedSplit) {
              _userDraggedSplit = true;
              _nudgeController.stop();
            }
          },
          onHorizontalDragUpdate: (details) {
            if (width <= 0) return;
            final next = (details.localPosition.dx / width).clamp(0.05, 0.95);
            final nowPastMid = next >= 0.5;
            if (nowPastMid != _crossedMidpoint) {
              _crossedMidpoint = nowPastMid;
              HapticFeedback.selectionClick();
            }
            setState(() => _splitFraction = next);
          },
          child: SizedBox(
            height: 230,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Base layer: Grad-CAM Heatmap
                Image.memory(
                  _heatmapBytes!,
                  fit: BoxFit.cover,
                ),
                // Top layer: Original clipped horizontally
                ClipRect(
                  clipper: _HorizontalSplitClipper(fraction),
                  child: Image.memory(
                    _originalBytes!,
                    fit: BoxFit.cover,
                  ),
                ),
                // Subtle corner micro-tags
                Positioned(
                  top: 10,
                  left: 10,
                  child: _buildCornerTag('Original'),
                ),
                Positioned(
                  top: 10,
                  right: 10,
                  child: _buildCornerTag('AI Focus'),
                ),
                // Divider line
                Positioned(
                  left: dividerX - 1,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 2,
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
                // Circular drag handle
                Positioned(
                  left: dividerX - 18,
                  top: (230 - 36) / 2,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isDark ? const Color(0xFF2E3140) : _p.border,
                        width: 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.swap_horiz_rounded,
                      size: 19,
                      color: isDark ? const Color(0xFF121215) : _deepForest,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildGradCamCard(bool isDark) {
    Widget visual;
    if (_hasOriginal && _viewMode == _GradCamViewMode.split) {
      visual = AnimatedBuilder(
        animation: _nudgeController,
        builder: (_, _) {
          final activeFraction = (!_userDraggedSplit &&
                  !_reduceMotion &&
                  _nudgeController.isAnimating)
              ? _nudgeAnimation.value
              : _splitFraction;
          return _buildSplitComparator(activeFraction, isDark);
        },
      );
    } else if (_hasOriginal && _viewMode == _GradCamViewMode.original) {
      visual = SizedBox(
        height: 230,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.memory(_originalBytes!, fit: BoxFit.cover),
            Positioned(
              top: 10,
              left: 10,
              child: _buildCornerTag('Original'),
            ),
          ],
        ),
      );
    } else {
      visual = GestureDetector(
        onTap: _openZoomableHeatmap,
        child: SizedBox(
          height: 230,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(_heatmapBytes!, fit: BoxFit.cover),
              Positioned(
                top: 10,
                right: 10,
                child: _buildCornerTag('AI Focus'),
              ),
              if (!_hasOriginal)
                Positioned(
                  bottom: 10,
                  right: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xB3121215),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.zoom_in_rounded,
                          size: 13,
                          color: Colors.white,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'Tap to zoom',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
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

    return SquishyCard(
      pressedScale: 0.985,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E2029) : Colors.white,
          borderRadius: BorderRadius.circular(isDark ? 18 : 24),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'AI Attention Map (Grad-CAM)',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : _p.inkPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
                if (_hasOriginal)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _buildModePill(_GradCamViewMode.split, 'Split', isDark),
                      _buildModePill(
                        _GradCamViewMode.heatmap,
                        'Heatmap',
                        isDark,
                      ),
                      _buildModePill(
                        _GradCamViewMode.original,
                        'Original',
                        isDark,
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: isDark
                    ? Border.all(color: const Color(0xFF2E3140), width: 1)
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              child: RepaintBoundary(child: visual),
            ),
            const SizedBox(height: 14),
            // Thermal attention legend bar
            Container(
              height: 8,
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(99),
                gradient: const LinearGradient(
                  colors: [
                    Color(0xFF3B4CC0),
                    Color(0xFF2AB7CA),
                    Color(0xFFF4D35E),
                    Color(0xFFD93829),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Low focus',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: isDark ? const Color(0xFF8C8F9E) : _p.inkMuted,
                  ),
                ),
                Text(
                  'High AI focus',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color:
                        isDark ? const Color(0xFF8C8F9E) : _p.inkSecondary,
                  ),
                ),
              ],
            ),
            if (widget.hairRemovalApplied) ...[
              const SizedBox(height: 10),
              Text(
                'Hair-artifact filter applied for analysis; original photo preserved.',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.3,
                  fontWeight: FontWeight.w500,
                  color: isDark ? const Color(0xFF8C8F9E) : _p.inkMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openAiChat(String displayName, bool isDark) {
    final key = widget.prediction.toLowerCase();
    final verdict = _resolveVerdict(isDark);
    final plainLabel = _kClassPlainLabels[key];
    final Map<String, dynamic> skinContext = {
      'predicted_class': widget.prediction,
      'predicted_label': displayName,
      'description': ?plainLabel,
      'risk_level': widget.riskTier,
      'status': verdict.label,
      'confidence': widget.confidence,
      if (widget.age != null && widget.age! > 0) 'age': widget.age,
      if (widget.gender != null && widget.gender!.trim().isNotEmpty)
        'gender': widget.gender!.trim(),
      if (widget.localization != null && widget.localization!.trim().isNotEmpty)
        'body_location': _formatLocation(widget.localization!.trim()),
      'guidance': verdict.recommendation,
    };

    final handled = HomeScreen.openChatWithContext(
      prompt: null,
      category: 'dermatology',
      screeningContext: skinContext,
      attachMeds: false,
    );
    if (handled) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    } else {
      Navigator.push(
        context,
        CareSensePageRoute(
          builder: (context) => AIFirstAidScreen(
            initialCategory: 'dermatology',
            screeningContext: skinContext,
          ),
        ),
      );
    }
  }

  Widget _buildBottomActionBar(String displayName, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18191F) : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF262832) : _p.border,
            width: 1,
          ),
        ),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: _p.inkPrimary.withValues(alpha: 0.05),
                  blurRadius: 14,
                  offset: const Offset(0, -4),
                ),
              ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: SquishyCard(
                  pressedScale: 0.96,
                  selectionHaptic: true,
                  onTap: () =>
                      Navigator.of(context).popUntil((route) => route.isFirst),
                  child: Container(
                    height: 50,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF262936) : Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isDark
                            ? const Color(0xFF35394A)
                            : _outlineBorder,
                        width: 1.2,
                      ),
                    ),
                    child: Text(
                      'Done',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: isDark
                            ? FontWeight.w600
                            : FontWeight.w700,
                        color: isDark
                            ? const Color(0xFFE6E8F0)
                            : _deepForest,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 7,
                child: SquishyCard(
                  key: _wkAskAiKey,
                  pressedScale: 0.97,
                  lightHaptic: true,
                  onTap: () => _openAiChat(displayName, isDark),
                  child: Container(
                    height: 50,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isDark ? null : _deepForest,
                      gradient: isDark
                          ? const LinearGradient(
                              colors: [Color(0xFF1E844E), Color(0xFF16693D)],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            )
                          : null,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: isDark
                          ? null
                          : [
                              BoxShadow(
                                color: _deepForest.withValues(alpha: 0.16),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 17,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Ask AI about result',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: isDark
                                  ? FontWeight.w600
                                  : FontWeight.w700,
                              color: Colors.white,
                            ),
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final key = widget.prediction.toLowerCase();
    final displayName = _kClassNames[key] ?? widget.prediction.toUpperCase();
    final plainLabel = _kClassPlainLabels[key] ??
        'Predicted skin pattern — consult a dermatologist for evaluation.';
    final verdict = _resolveVerdict(isDark);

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
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildStaggeredBlock(
                      index: 0,
                      child: _buildResearchNotice(isDark),
                    ),
                    if (_hasQualityWarning) ...[
                      const SizedBox(height: 12),
                      _buildStaggeredBlock(
                        index: 1,
                        child: _buildQualityWarningBanner(isDark),
                      ),
                    ],
                    const SizedBox(height: 14),
                    _buildStaggeredBlock(
                      index: _hasQualityWarning ? 2 : 1,
                      child: KeyedSubtree(
                        key: _wkVerdictKey,
                        child: _buildHeroCard(
                          verdict,
                          displayName,
                          plainLabel,
                          isDark,
                        ),
                      ),
                    ),
                    if (_hasHeatmap) ...[
                      const SizedBox(height: 14),
                      _buildStaggeredBlock(
                        index: _hasQualityWarning ? 3 : 2,
                        child: KeyedSubtree(
                          key: _wkGradCamKey,
                          child: _buildGradCamCard(isDark),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            _buildBottomActionBar(displayName, isDark),
          ],
        ),
      ),
    );
  }
}

class _VerdictStyle {
  final String label;
  final Color accent;
  final String recommendation;

  const _VerdictStyle({
    required this.label,
    required this.accent,
    required this.recommendation,
  });
}

class _ConfidenceRingPainter extends CustomPainter {
  final double progress;
  final Color accentColor;
  final Color trackColor;

  const _ConfidenceRingPainter({
    required this.progress,
    required this.accentColor,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide / 2) - 3.5;

    // Track ring
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, trackPaint);

    // Progress arc sweeping clockwise from 12 o'clock
    final clamped = progress.clamp(0.0, 1.0);
    if (clamped > 0) {
      final arcPaint = Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.5
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -1.5707963267948966, // -pi/2
        6.283185307179586 * clamped, // 2*pi * progress
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ConfidenceRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.trackColor != trackColor;
  }
}

class _HorizontalSplitClipper extends CustomClipper<Rect> {
  final double fraction;

  const _HorizontalSplitClipper(this.fraction);

  @override
  Rect getClip(Size size) {
    return Rect.fromLTWH(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);
  }

  @override
  bool shouldReclip(covariant _HorizontalSplitClipper oldClipper) {
    return oldClipper.fraction != fraction;
  }
}
