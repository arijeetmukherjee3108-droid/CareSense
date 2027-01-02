import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Semantic tone for [showCareSenseToast] / [CareSenseToast.show].
enum ToastTone { success, info, warning, error }

OverlayEntry? _activeToastEntry;
OverlayEntry? _activeBannerEntry;
int _notificationSeq = 0;

/// Removes any currently visible transient toast immediately.
void dismissCareSenseToast() {
  final entry = _activeToastEntry;
  _activeToastEntry = null;
  if (entry != null && entry.mounted) {
    entry.remove();
  }
}

/// Removes any currently visible persistent top banner immediately.
void dismissCareSenseBanner() {
  final entry = _activeBannerEntry;
  _activeBannerEntry = null;
  if (entry != null && entry.mounted) {
    entry.remove();
  }
}

/// Converts raw network exception strings into calm user-facing copy.
String sanitizeToastMessage(String message) {
  final lower = message.toLowerCase();
  if (lower.contains('socketexception') ||
      lower.contains('clientexception') ||
      lower.contains('timeoutexception') ||
      lower.contains('handshakeexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset')) {
    return "Couldn't reach CareSense server. Please check your connection.";
  }
  return message;
}

/// CareSense's 3-pattern notification system:
/// 1. [show] — Two-tone Medicine Capsule toast with self-drawing checkmark.
/// 2. [showUndo] — 5s Undo toast with draining emerald hairline bar.
/// 3. [showBanner] — Persistent top amber warning banner with optional Fix CTA.
class CareSenseToast {
  CareSenseToast._();

  static void show(
    BuildContext context,
    String message, {
    bool isError = false,
    ToastTone? tone,
    bool aboveFab = false,
    bool aboveBottomNav = true, // Retained for caller compatibility.
    double? bottomOffset,
    Duration duration = const Duration(milliseconds: 2500),
  }) {
    showCareSenseToast(
      context,
      message,
      isError: isError,
      tone: tone,
      aboveFab: aboveFab,
      aboveBottomNav: aboveBottomNav,
      bottomOffset: bottomOffset,
      duration: duration,
    );
  }

  static void showUndo(
    BuildContext context, {
    required String message,
    required VoidCallback onUndo,
    bool aboveFab = false,
    Duration duration = const Duration(seconds: 5),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    dismissCareSenseToast();

    final cleanMessage = sanitizeToastMessage(message);
    final double resolvedOffset = aboveFab ? 150.0 : 76.0;

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) {
        return _UndoToast(
          message: cleanMessage,
          bottomOffset: resolvedOffset,
          duration: duration,
          onUndo: onUndo,
          onDismiss: () {
            if (_activeToastEntry == entry) {
              dismissCareSenseToast();
            }
          },
        );
      },
    );

    _activeToastEntry = entry;
    overlay.insert(entry);
  }

  static void showBanner(
    BuildContext context, {
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
    VoidCallback? onDismiss,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    dismissCareSenseBanner();

    final cleanMessage = sanitizeToastMessage(message);

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) {
        return _PersistentTopBanner(
          message: cleanMessage,
          actionLabel: actionLabel,
          onAction: onAction,
          onDismiss: () {
            if (_activeBannerEntry == entry) {
              dismissCareSenseBanner();
            }
            onDismiss?.call();
          },
        );
      },
    );

    _activeBannerEntry = entry;
    overlay.insert(entry);
  }

  static void dismiss() => dismissCareSenseToast();
  static void dismissBanner() => dismissCareSenseBanner();
}

/// Shows the sleek full-width rectangular notification bar anchored above the
/// docked bottom navigation bar (`padding.bottom + 76`, or `+ 150` with [aboveFab]).
void showCareSenseToast(
  BuildContext context,
  String message, {
  bool isError = false,
  ToastTone? tone,
  bool aboveFab = false,
  bool aboveBottomNav = false, // Retained for caller compatibility.
  double? bottomOffset,
  Duration duration = const Duration(milliseconds: 2500),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  dismissCareSenseToast();

  final resolvedTone =
      tone ?? (isError ? ToastTone.error : ToastTone.success);
  final cleanMessage = sanitizeToastMessage(message);
  final double resolvedOffset = aboveFab ? 150.0 : (bottomOffset ?? 76.0);

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) {
      return _MedicineCapsuleToast(
        message: cleanMessage,
        tone: resolvedTone,
        bottomOffset: resolvedOffset,
        duration: duration,
        onDismiss: () {
          if (_activeToastEntry == entry) {
            dismissCareSenseToast();
          }
        },
      );
    },
  );

  _activeToastEntry = entry;
  overlay.insert(entry);
}

// ---------------------------------------------------------------------------
// 1. Two-Tone Medicine Capsule Toast
// ---------------------------------------------------------------------------

class _MedicineCapsuleToast extends StatefulWidget {
  final String message;
  final ToastTone tone;
  final double bottomOffset;
  final Duration duration;
  final VoidCallback onDismiss;

  const _MedicineCapsuleToast({
    required this.message,
    required this.tone,
    required this.bottomOffset,
    required this.duration,
    required this.onDismiss,
  });

  @override
  State<_MedicineCapsuleToast> createState() => _MedicineCapsuleToastState();
}

class _MedicineCapsuleToastState extends State<_MedicineCapsuleToast>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideController;
  late final Animation<double> _slideCurved;
  final String _dismissKey = 'cs-bar-${++_notificationSeq}';
  Timer? _autoDismissTimer;
  bool _isDismissing = false;
  bool _didStart = false;

  @override
  void initState() {
    super.initState();
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      reverseDuration: const Duration(milliseconds: 130),
    );
    _slideCurved = CurvedAnimation(
      parent: _slideController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeIn,
    );
    _autoDismissTimer = Timer(widget.duration, _dismissAnimated);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didStart) return;
    _didStart = true;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      _slideController.value = 1.0;
    } else {
      _slideController.forward();
    }
  }

  void _dismissAnimated() {
    if (!mounted || _isDismissing) return;
    _isDismissing = true;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      widget.onDismiss();
      return;
    }
    _slideController.reverse().whenComplete(() {
      if (mounted) {
        widget.onDismiss();
      }
    });
  }

  void _handleSwipedAway() {
    if (_isDismissing) return;
    _isDismissing = true;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _slideController.stop();
    widget.onDismiss();
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _slideController.dispose();
    super.dispose();
  }

  IconData _statusIcon() {
    switch (widget.tone) {
      case ToastTone.success:
        return Icons.check_circle_rounded;
      case ToastTone.info:
        return Icons.info_rounded;
      case ToastTone.warning:
        return Icons.warning_amber_rounded;
      case ToastTone.error:
        return Icons.error_rounded;
    }
  }

  Color _statusIconColor({required bool isDark}) {
    switch (widget.tone) {
      case ToastTone.success:
        return isDark ? const Color(0xFF34C77B) : const Color(0xFF1F7A48);
      case ToastTone.info:
        return isDark ? const Color(0xFF9A9CA8) : const Color(0xFF58606E);
      case ToastTone.warning:
        return isDark ? const Color(0xFFF5B041) : const Color(0xFFB4690E);
      case ToastTone.error:
        return isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = media.disableAnimations;
    final keyboardInset = media.viewInsets.bottom;
    final effectiveBottom = keyboardInset > 0
        ? keyboardInset + 14.0
        : media.padding.bottom + widget.bottomOffset;

    final surfaceColor =
        isDark ? const Color(0xFF1E2028) : const Color(0xFFFFFFFF);
    final borderColor =
        isDark ? const Color(0xFF2E313E) : const Color(0xFFE2E0D6);
    final textColor =
        isDark ? const Color(0xFFF4F5F8) : const Color(0xFF18221C);
    final shadow = isDark
        ? const BoxShadow(
            color: Color(0x40000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          )
        : const BoxShadow(
            color: Color(0x1418241D),
            blurRadius: 14,
            offset: Offset(0, 4),
          );

    return Positioned(
      left: 16,
      right: 16,
      bottom: effectiveBottom,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Material(
            color: Colors.transparent,
            elevation: 0,
            child: AnimatedBuilder(
              animation: _slideCurved,
              builder: (_, child) {
                final t = _slideCurved.value.clamp(0.0, 1.0);
                final dy = reduced ? 0.0 : 12.0 * (1.0 - t);
                return Opacity(
                  opacity: t,
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: child,
                  ),
                );
              },
              child: Dismissible(
                key: ValueKey(_dismissKey),
                direction: DismissDirection.horizontal,
                dismissThresholds: const {
                  DismissDirection.horizontal: 0.22,
                },
                movementDuration: const Duration(milliseconds: 180),
                onDismissed: (_) => _handleSwipedAway(),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: borderColor, width: 1.0),
                    boxShadow: [shadow],
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _statusIcon(),
                        size: 20,
                        color: _statusIconColor(isDark: isDark),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          widget.message,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: textColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Undo Toast (5s draining emerald hairline)
// ---------------------------------------------------------------------------

class _UndoToast extends StatefulWidget {
  final String message;
  final double bottomOffset;
  final Duration duration;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  const _UndoToast({
    required this.message,
    required this.bottomOffset,
    required this.duration,
    required this.onUndo,
    required this.onDismiss,
  });

  @override
  State<_UndoToast> createState() => _UndoToastState();
}

class _UndoToastState extends State<_UndoToast>
    with TickerProviderStateMixin {
  late final AnimationController _slideController;
  late final Animation<double> _slideCurved;
  late final AnimationController _progressController;
  final String _dismissKey = 'cs-undo-${++_notificationSeq}';
  Timer? _autoDismissTimer;
  bool _isDismissing = false;
  bool _didStart = false;

  @override
  void initState() {
    super.initState();
    _slideController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      reverseDuration: const Duration(milliseconds: 130),
    );
    _slideCurved = CurvedAnimation(
      parent: _slideController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeIn,
    );
    _progressController = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1.0,
    );
    _autoDismissTimer = Timer(widget.duration, _dismissAnimated);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didStart) return;
    _didStart = true;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      _slideController.value = 1.0;
    } else {
      _slideController.forward();
      _progressController.reverse();
    }
  }

  void _cancelTimers() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _progressController.stop();
  }

  void _dismissAnimated() {
    if (!mounted || _isDismissing) return;
    _isDismissing = true;
    _cancelTimers();
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      widget.onDismiss();
      return;
    }
    _slideController.reverse().whenComplete(() {
      if (mounted) {
        widget.onDismiss();
      }
    });
  }

  void _handleUndo() {
    if (_isDismissing) return;
    _isDismissing = true;
    _cancelTimers();
    HapticFeedback.selectionClick();
    widget.onUndo();
    widget.onDismiss();
  }

  void _handleSwipedAway() {
    if (_isDismissing) return;
    _isDismissing = true;
    _cancelTimers();
    _slideController.stop();
    widget.onDismiss();
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _progressController.dispose();
    _slideController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = media.disableAnimations;
    final keyboardInset = media.viewInsets.bottom;
    final effectiveBottom = keyboardInset > 0
        ? keyboardInset + 14.0
        : media.padding.bottom + widget.bottomOffset;

    final surfaceColor =
        isDark ? const Color(0xFF20222B) : const Color(0xFFFFFFFF);
    final borderColor =
        isDark ? const Color(0xFF333645) : const Color(0xFFDFDDD2);
    final textColor =
        isDark ? const Color(0xFFF4F5F8) : const Color(0xFF18221C);
    final accentColor =
        isDark ? const Color(0xFF34C77B) : const Color(0xFF1F7A48);
    final trackColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFFECEAE0);
    final shadow = isDark
        ? const BoxShadow(
            color: Color(0x70000000),
            blurRadius: 20,
            offset: Offset(0, 8),
          )
        : const BoxShadow(
            color: Color(0x1418241D),
            blurRadius: 14,
            spreadRadius: 0,
            offset: Offset(0, 4),
          );

    return Positioned(
      left: 16,
      right: 16,
      bottom: effectiveBottom,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Material(
            color: Colors.transparent,
            elevation: 0,
            child: AnimatedBuilder(
              animation: _slideCurved,
              builder: (_, child) {
                final t = _slideCurved.value.clamp(0.0, 1.0);
                final dy = reduced ? 0.0 : 12.0 * (1.0 - t);
                return Opacity(
                  opacity: t,
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: child,
                  ),
                );
              },
              child: Dismissible(
                key: ValueKey(_dismissKey),
                direction: DismissDirection.horizontal,
                dismissThresholds: const {
                  DismissDirection.horizontal: 0.22,
                },
                movementDuration: const Duration(milliseconds: 180),
                onDismissed: (_) => _handleSwipedAway(),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: [shadow],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: surfaceColor,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      foregroundDecoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: borderColor, width: 1.0),
                      ),
                      child: Stack(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 11, 8, 13),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.check_circle_rounded,
                                  size: 18,
                                  color: accentColor,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    widget.message,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: textColor,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                TextButton(
                                  onPressed: _handleUndo,
                                  style: TextButton.styleFrom(
                                    foregroundColor: accentColor,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    minimumSize: const Size(52, 34),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                  ),
                                  child: Text(
                                    'Undo',
                                    style: TextStyle(
                                      color: accentColor,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: SizedBox(
                              height: 2,
                              child: ColoredBox(
                                color: trackColor,
                                child: AnimatedBuilder(
                                  animation: _progressController,
                                  builder: (_, _) => FractionallySizedBox(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: _progressController.value
                                        .clamp(0.0, 1.0),
                                    child: ColoredBox(color: accentColor),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Persistent Top Amber Banner
// ---------------------------------------------------------------------------

class _PersistentTopBanner extends StatefulWidget {
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDismiss;

  const _PersistentTopBanner({
    required this.message,
    this.actionLabel,
    this.onAction,
    required this.onDismiss,
  });

  @override
  State<_PersistentTopBanner> createState() => _PersistentTopBannerState();
}

class _PersistentTopBannerState extends State<_PersistentTopBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _curved;
  final String _dismissKey = 'cs-banner-${++_notificationSeq}';
  bool _isDismissing = false;
  bool _didStart = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeIn,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didStart) return;
    _didStart = true;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      _controller.value = 1.0;
    } else {
      _controller.forward();
    }
  }

  void _dismissAnimated() {
    if (!mounted || _isDismissing) return;
    _isDismissing = true;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduced) {
      widget.onDismiss();
      return;
    }
    _controller.reverse().whenComplete(() {
      if (mounted) widget.onDismiss();
    });
  }

  void _handleSwipedAway() {
    if (_isDismissing) return;
    _isDismissing = true;
    _controller.stop();
    widget.onDismiss();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = media.disableAnimations;

    final bgColor =
        isDark ? const Color(0xFF2B2114) : const Color(0xFFFEF3DC);
    final borderColor = isDark
        ? const Color(0xFFD98218).withValues(alpha: 0.45)
        : const Color(0xFFE2A53A);
    final iconColor =
        isDark ? const Color(0xFFF5B041) : const Color(0xFFB4690E);
    final textColor =
        isDark ? const Color(0xFFFDF3E3) : const Color(0xFF3D2605);
    final closeColor =
        isDark ? const Color(0xFFD3B485) : const Color(0xFF8C5D19);

    return Positioned(
      top: media.padding.top + 8,
      left: 14,
      right: 14,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Material(
            color: Colors.transparent,
            child: AnimatedBuilder(
              animation: _curved,
              builder: (_, child) {
                final t = _curved.value.clamp(0.0, 1.0);
                final dy = reduced ? 0.0 : -12.0 * (1.0 - t);
                return Opacity(
                  opacity: t,
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: child,
                  ),
                );
              },
              child: Dismissible(
                key: ValueKey(_dismissKey),
                direction: DismissDirection.horizontal,
                dismissThresholds: const {
                  DismissDirection.horizontal: 0.22,
                },
                movementDuration: const Duration(milliseconds: 180),
                onDismissed: (_) => _handleSwipedAway(),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(13, 10, 8, 10),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: borderColor, width: 1.0),
                    boxShadow: [
                      BoxShadow(
                        color: isDark
                            ? const Color(0x66000000)
                            : const Color(0x22000000),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 20,
                        color: iconColor,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: textColor,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (widget.actionLabel != null &&
                          widget.actionLabel!.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            widget.onAction?.call();
                            _dismissAnimated();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF5B041),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              widget.actionLabel!,
                              style: const TextStyle(
                                color: Color(0xFF181208),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 2),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _dismissAnimated,
                        child: SizedBox(
                          width: 28,
                          height: 28,
                          child: Center(
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: closeColor,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
