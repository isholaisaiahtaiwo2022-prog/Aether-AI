import 'package:flutter/material.dart';
import 'package:testing/core/theme/app_theme.dart';

/// Three animated dots shown while Aether AI is generating a response.
///
/// Each dot fades and scales in sequence, giving a "breathing" pulse effect
/// that matches the app's dark, minimal aesthetic.
class TypingIndicator extends StatefulWidget {
  const TypingIndicator({super.key});

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with TickerProviderStateMixin {
  /// One controller per dot, staggered in phase.
  late final List<AnimationController> _controllers;
  late final List<Animation<double>> _scales;

  static const int _dotCount = 3;
  static const Duration _period = Duration(milliseconds: 600);
  static const Duration _stagger = Duration(milliseconds: 160);

  @override
  void initState() {
    super.initState();

    _controllers = List.generate(_dotCount, (i) {
      return AnimationController(vsync: this, duration: _period)
        ..addListener(() => setState(() {}));
    });

    _scales = _controllers.map((controller) {
      return Tween<double>(
        begin: 0.5,
        end: 1.0,
      ).animate(CurvedAnimation(parent: controller, curve: Curves.easeInOut));
    }).toList();

    // Start each dot with a staggered delay.
    for (int i = 0; i < _dotCount; i++) {
      Future.delayed(_stagger * i, () {
        if (mounted) _controllers[i].repeat(reverse: true);
      });
    }
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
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
