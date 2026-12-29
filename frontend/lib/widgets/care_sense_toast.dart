import 'dart:async';

import 'package:flutter/material.dart';

OverlayEntry? _activeToastEntry;

/// Removes any currently visible bottom-floating CareSense toast immediately.
void dismissCareSenseToast() {
  final entry = _activeToastEntry;
  _activeToastEntry = null;
  if (entry != null && entry.mounted) {
    entry.remove();
  }
}

/// Shows a sleek bottom-floating pill toast that clears headers, the floating
/// bottom dock (when [aboveBottomNav] is true), and the keyboard.
void showCareSenseToast(
  BuildContext context,
  String message, {
  bool isError = false,
  bool aboveBottomNav = false,
  double? bottomOffset,
  Duration duration = const Duration(milliseconds: 2400),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  dismissCareSenseToast();

  final double resolvedOffset =
      bottomOffset ?? (aboveBottomNav ? 92.0 : 24.0);

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) {
      return _BottomFloatingToast(
        message: message,
        isError: isError,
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

class _BottomFloatingToast extends StatefulWidget {
  final String message;
  final bool isError;
  final double bottomOffset;
  final Duration duration;
  final VoidCallback onDismiss;

  const _BottomFloatingToast({
    required this.message,
    required this.isError,
    required this.bottomOffset,
    required this.duration,
    required this.onDismiss,
  });

  @override
  State<_BottomFloatingToast> createState() => _BottomFloatingToastState();
}

class _BottomFloatingToastState extends State<_BottomFloatingToast>
    with SingleTickerProviderStateMixin {
  static const Color _pillColor = Color(0xFF1E2B22);

  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  Timer? _autoDismissTimer;
  bool _isDismissing = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
    );
    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _opacity = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.35),
      end: Offset.zero,
    ).animate(curved);
    _controller.forward();
    _autoDismissTimer = Timer(widget.duration, _dismissAnimated);
  }

  void _dismissAnimated() {
    if (!mounted || _isDismissing) return;
    _isDismissing = true;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _controller.reverse().whenComplete(() {
      if (mounted) {
        widget.onDismiss();
      }
    });
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboardInset = media.viewInsets.bottom;
    final bottomPadding = media.padding.bottom;
    // When the keyboard is open, keep a crisp 16px cushion above it;
    // otherwise sit at safe-area bottom + requested offset.
    final resolvedBottom = keyboardInset > 0
        ? keyboardInset + 16.0
        : bottomPadding + widget.bottomOffset;

    final badgeColor = widget.isError
        ? const Color(0xFFB84A4A)
        : const Color(0xFF4D6B4B);
    final badgeIcon =
        widget.isError ? Icons.info_outline_rounded : Icons.check_rounded;

    return Positioned(
      bottom: resolvedBottom,
      left: 20,
      right: 20,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: Colors.transparent,
          child: SlideTransition(
            position: _slide,
            child: FadeTransition(
              opacity: _opacity,
              child: Dismissible(
                key: ValueKey('cs-toast-${widget.message}-${widget.isError}'),
                direction: DismissDirection.down,
                onDismissed: (_) {
                  _autoDismissTimer?.cancel();
                  _autoDismissTimer = null;
                  widget.onDismiss();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: _pillColor,
                    borderRadius: BorderRadius.circular(99),
                    boxShadow: [
                      BoxShadow(
                        color: _pillColor.withValues(alpha: 0.24),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: badgeColor,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          badgeIcon,
                          size: 14,
                          color: const Color(0xFFFAFBF7),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Flexible(
                        child: Text(
                          widget.message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFFAFBF7),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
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
