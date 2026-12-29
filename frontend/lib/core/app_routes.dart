import 'package:flutter/material.dart';

/// Fast, cohesive fade-slide route transition used across CareSense.
///
/// Uses a `220ms` forward / `190ms` reverse `Curves.easeOutCubic` curve with a
/// subtle horizontal slide (`0.04 → 0.0`) so pushing screens feels snappy.
class CareSensePageRoute<T> extends PageRouteBuilder<T> {
  final WidgetBuilder builder;

  CareSensePageRoute({
    required this.builder,
    super.settings,
  }) : super(
          transitionDuration: const Duration(milliseconds: 220),
          reverseTransitionDuration: const Duration(milliseconds: 190),
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
              return child;
            }
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0.04, 0.0),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        );
}
