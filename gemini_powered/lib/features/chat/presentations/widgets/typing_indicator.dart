import 'package:flutter/material.dart';
import 'package:testing/core/theme/app_theme.dart';

/// Three animated dots shown while Aether AI is generating a response.
///
/// Uses a single repeating controller with staggered intervals so there are no
/// uncancelled `Future.delayed` timers when the indicator is dismissed.
class TypingIndicator extends StatefulWidget {
  const TypingIndicator({super.key});

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final List<Animation<double>> _scales;

  static const int _dotCount = 3;
  static const Duration _period = Duration(milliseconds: 1200);

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(vsync: this, duration: _period)..repeat();

    final pulseTween = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.5,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeInOut)),
        weight: 1,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.5,
        ).chain(CurveTween(curve: Curves.easeInOut)),
        weight: 1,
      ),
    ]);

    _scales = List.generate(_dotCount, (i) {
      final start = i * 0.2;
      final end = start + 0.6;
      return pulseTween.animate(
        CurvedAnimation(parent: _controller, curve: Interval(start, end)),
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(
            20,
          ).copyWith(bottomLeft: const Radius.circular(5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(_dotCount, (i) {
            return Padding(
              padding: EdgeInsets.only(right: i < _dotCount - 1 ? 6 : 0),
              child: ScaleTransition(
                scale: _scales[i],
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.85),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
