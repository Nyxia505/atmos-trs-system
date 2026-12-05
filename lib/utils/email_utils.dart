/// Normalizes email for Firebase Auth and Firestore (trim + lowercase).
String normalizeEmail(String email) => email.trim().toLowerCase();

/// Validates common email shapes without rejecting longer TLDs (e.g. .travel, .museum).
bool isValidEmailFormat(String email) {
  final s = email.trim();
  if (s.isEmpty) return false;
  return RegExp(r"^[a-zA-Z0-9._%+'-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$")
      .hasMatch(s);
}

const kGmailOnlyErrorMessage =
    'Please enter a valid Gmail address (@gmail.com).';

/// Tourist signup: local-part + exact `@gmail.com` (case-insensitive; trims spaces).
/// Does not accept `@googlemail.com`, `@yahoo.com`, `@example.com`, etc.
bool isValidGmailAddress(String email) {
  final s = normalizeEmail(email);
  if (s.isEmpty || !s.endsWith('@gmail.com')) return false;
  final local = s.substring(0, s.length - '@gmail.com'.length);
  if (local.isEmpty) return false;
  // Gmail local part: letters, digits, dots, underscores, percent, plus, hyphen, apostrophe.
  return RegExp(r"^[a-z0-9._%+'-]+$").hasMatch(local);
}

/// Form / submit helper for Gmail-only tourist contact email.
String? validateGmailAddress(String? value) {
  final raw = value ?? '';
  if (raw.trim().isEmpty) return 'Required';
  if (!isValidGmailAddress(raw)) return kGmailOnlyErrorMessage;
  return null;
}

/// Masks an email for read-only profile display (e.g. `g***@m***.ph`).
String maskEmailForDisplay(String email) {
  final s = email.trim();
  if (s.isEmpty) return 'N/A';
  final at = s.indexOf('@');
  if (at <= 0) return '***';
  final local = s.substring(0, at);
  final domain = s.substring(at + 1);
  if (local.isEmpty) return '***@$domain';
  final firstLocal = local[0];
  final lastDot = domain.lastIndexOf('.');
  if (lastDot <= 0) {
    return '$firstLocal***@***';
  }
  final tld = domain.substring(lastDot);
  final domainPart = domain.substring(0, lastDot);
  final dMasked = domainPart.isEmpty
      ? '***'
      : '${domainPart[0]}***';
  return '$firstLocal***@$dMasked$tld';
}
