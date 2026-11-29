import 'package:flutter/material.dart';

import 'package:testing/core/validation/auth_validators.dart';

class PasswordStrengthSection extends StatelessWidget {
  final String password;

  const PasswordStrengthSection({super.key, required this.password});

  @override
  Widget build(BuildContext context) {
    if (password.isEmpty) {
      return const SizedBox.shrink();
    }

    final strength = AuthValidators.passwordStrengthCount(password);
    final isStrong = AuthValidators.isPasswordStrong(password);
    final color = isStrong
        ? Colors.green
        : strength >= 3
        ? Colors.amber
        : Colors.red;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(
          value: strength / 5,
          minHeight: 6,
          borderRadius: BorderRadius.circular(10),
          backgroundColor: Colors.white12,
          valueColor: AlwaysStoppedAnimation<Color>(color),
        ),
        const SizedBox(height: 8),
        Text(
          isStrong
              ? 'Strong password'
              : strength >= 3
              ? 'Moderate password'
              : 'Weak password',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
        const SizedBox(height: 8),
        _PasswordRequirementRow(
          text: 'At least 8 characters',
          isMet: AuthValidators.hasMinLength(password),
        ),
        _PasswordRequirementRow(
          text: 'One uppercase letter (A–Z)',
          isMet: AuthValidators.hasUppercase(password),
        ),
        _PasswordRequirementRow(
          text: 'One lowercase letter (a–z)',
          isMet: AuthValidators.hasLowercase(password),
        ),
        _PasswordRequirementRow(
          text: 'One number (0–9)',
          isMet: AuthValidators.hasNumber(password),
        ),
        _PasswordRequirementRow(
          text: 'One special character (!@#\$)',
          isMet: AuthValidators.hasSpecialCharacter(password),
        ),
      ],
    );
  }
}

class _PasswordRequirementRow extends StatelessWidget {
  final String text;
  final bool isMet;

  const _PasswordRequirementRow({required this.text, required this.isMet});

  @override
  Widget build(BuildContext context) {
    final color = isMet ? Colors.green : Colors.grey;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(
            isMet ? Icons.check_circle : Icons.circle_outlined,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 8),
          Text(text, style: TextStyle(fontSize: 12, color: color)),
        ],
      ),
    );
  }
}
