class AuthValidators {
  AuthValidators._();

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _uppercaseRegex = RegExp(r'[A-Z]');
  static final RegExp _lowercaseRegex = RegExp(r'[a-z]');
  static final RegExp _numberRegex = RegExp(r'[0-9]');
  static final RegExp _specialCharRegex = RegExp(r'[^A-Za-z0-9]');

  static bool isValidEmail(String email) {
    return _emailRegex.hasMatch(email.trim());
  }

  static String? validateEmail(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Please enter your email address.';
    }

    if (!isValidEmail(value)) {
      return 'Enter a valid email address.';
    }

    return null;
  }

  static String? validateFullName(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Please enter your full name.';
    }

    if (value.trim().length < 2) {
      return 'Please enter a valid name.';
    }

    return null;
  }

  static bool hasMinLength(String password) => password.length >= 8;
  static bool hasUppercase(String password) =>
      _uppercaseRegex.hasMatch(password);
  static bool hasLowercase(String password) =>
      _lowercaseRegex.hasMatch(password);
  static bool hasNumber(String password) => _numberRegex.hasMatch(password);
  static bool hasSpecialCharacter(String password) =>
      _specialCharRegex.hasMatch(password);

  static int passwordStrengthCount(String password) {
    return [
      hasMinLength(password),
      hasUppercase(password),
      hasLowercase(password),
      hasNumber(password),
      hasSpecialCharacter(password),
    ].where((requirement) => requirement).length;
  }

  static bool isPasswordStrong(String password) =>
      passwordStrengthCount(password) == 5;

  static String? validateNewPassword(String? value) {
    if (value == null || value.isEmpty) {
      return 'Please enter a password';
    }

    if (!isPasswordStrong(value)) {
      return 'Your password does not meet all the requirements';
    }

    return null;
  }

  static String? validateConfirmPassword(String? value, String password) {
    if (value == null || value.isEmpty) {
      return 'Please confirm your password.';
    }

    if (value != password) {
      return 'Passwords do not match.';
    }

    return null;
  }
}
