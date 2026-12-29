import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Internal scope allowing [SquishExclusion] children to suppress the nearest
/// ancestor [SquishyCard] press squish for a specific active pointer ID.
class _SquishScope extends InheritedWidget {
  final void Function(int pointer) markPointerIgnored;
  final void Function(int pointer) clearIgnoredPointer;

  const _SquishScope({
    required this.markPointerIgnored,
    required this.clearIgnoredPointer,
    required super.child,
  });

  static _SquishScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<_SquishScope>();
  }

  @override
  bool updateShouldNotify(covariant _SquishScope oldWidget) => false;
}

/// Prevents taps inside [child] from triggering an ancestor [SquishyCard]'s
/// press-down squish while leaving any nested controls' own interactions intact.
class SquishExclusion extends StatelessWidget {
  final Widget child;

  const SquishExclusion({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final scope = _SquishScope.maybeOf(context);
    if (scope == null) return child;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => scope.markPointerIgnored(event.pointer),
      onPointerUp: (event) => scope.clearIgnoredPointer(event.pointer),
      onPointerCancel: (event) => scope.clearIgnoredPointer(event.pointer),
      child: child,
    );
  }
}

/// Shared GPU-only squishy spring press wrapper for CareSense cards & buttons.
///
/// - Uses a `Listener` with `HitTestBehavior.translucent` so child controls
///   (steppers, pills, inputs, pickers) always receive taps normally when
///   [onTap] is `null`.
/// - Immediately cancels the squish when vertical drag movement exceeds 6px so
///   scrolling inside parent scroll views has zero resistance.
/// - Drives `ScaleTransition` via an [AnimationController] wrapped in a
///   [RepaintBoundary] so zero `setState()` rebuilds or relayouts happen per frame.
class SquishyCard extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;
  final bool enableSquish;
  final bool lightHaptic;
  final bool selectionHaptic;
  final Duration compressDuration;
  final Duration releaseDuration;

  const SquishyCard({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.975,
    this.enableSquish = true,
    this.lightHaptic = false,
    this.selectionHaptic = false,
    this.compressDuration = const Duration(milliseconds: 90),
    this.releaseDuration = const Duration(milliseconds: 260),
  });

  @override
  State<SquishyCard> createState() => _SquishyCardState();
}

class _SquishyCardState extends State<SquishyCard>
    with SingleTickerProviderStateMixin {
  static const double _scrollCancelSlop = 6.0;

  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  late final Animation<double> _scale;

  final Set<int> _ignoredPointers = <int>{};
  Offset? _downPosition;
  bool _isSquished = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.compressDuration,
      reverseDuration: widget.releaseDuration,
    );
    _curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeOutBack,
    );
    _scale = Tween<double>(
      begin: 1.0,
      end: widget.pressedScale,
    ).animate(_curved);
  }

  @override
  void didUpdateWidget(covariant SquishyCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.compressDuration != widget.compressDuration) {
      _controller.duration = widget.compressDuration;
    }
    if (oldWidget.releaseDuration != widget.releaseDuration) {
      _controller.reverseDuration = widget.releaseDuration;
    }
    if (oldWidget.pressedScale != widget.pressedScale) {
      _scale = Tween<double>(
        begin: 1.0,
        end: widget.pressedScale,
      ).animate(_curved);
    }
  }

  @override
  void dispose() {
    _ignoredPointers.clear();
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _disableAnimations =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _markPointerIgnored(int pointer) {
    _ignoredPointers.add(pointer);
  }

  void _clearIgnoredPointer(int pointer) {
    _ignoredPointers.remove(pointer);
  }

  void _press(PointerDownEvent event) {
    if (!widget.enableSquish || _disableAnimations) return;
    if (_ignoredPointers.contains(event.pointer)) return;
    _downPosition = event.position;
    if (_isSquished) return;
    _isSquished = true;
    _controller.forward();
  }

  void _release([int? pointer]) {
    if (pointer != null) {
      _ignoredPointers.remove(pointer);
    }
    _downPosition = null;
    if (!_isSquished) return;
    _isSquished = false;
    _controller.reverse();
  }

  void _handleMove(PointerMoveEvent event) {
    if (!_isSquished || _downPosition == null) return;
    if ((event.position.dy - _downPosition!.dy).abs() > _scrollCancelSlop) {
      _release();
    }
  }

  void _handleTap() {
    final onTap = widget.onTap;
    if (onTap == null) return;
    if (widget.lightHaptic) {
      HapticFeedback.lightImpact();
    } else if (widget.selectionHaptic) {
      HapticFeedback.selectionClick();
    }
    onTap();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = _SquishScope(
      markPointerIgnored: _markPointerIgnored,
      clearIgnoredPointer: _clearIgnoredPointer,
      child: RepaintBoundary(
        child: ScaleTransition(
          scale: _scale,
          child: widget.child,
        ),
      ),
    );

    if (widget.onTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _handleTap,
        child: content,
      );
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.enableSquish ? _press : null,
      onPointerMove: widget.enableSquish ? _handleMove : null,
      onPointerUp:
          widget.enableSquish ? (e) => _release(e.pointer) : null,
      onPointerCancel:
          widget.enableSquish ? (e) => _release(e.pointer) : null,
      child: content,
    );
  }
}
