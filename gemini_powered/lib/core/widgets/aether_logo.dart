import 'package:flutter/material.dart';

/// Displays the Aether AI brand emblem from app assets.
class AetherLogo extends StatelessWidget {
  final double size;

  const AetherLogo({super.key, this.size = 28});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'lib/assets/images/aether_logo.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    );
  }
}
