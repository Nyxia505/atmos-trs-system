import 'package:atmos_trs_system/utils/email_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts valid Gmail addresses', () {
    expect(isValidGmailAddress('User.Name+tag@Gmail.COM'), isTrue);
    expect(isValidGmailAddress('  you@gmail.com  '), isTrue);
    expect(validateGmailAddress('you@gmail.com'), isNull);
  });

  test('rejects non-Gmail and bad shapes', () {
    expect(isValidGmailAddress('sap@example.com'), isFalse);
    expect(isValidGmailAddress('a@yahoo.com'), isFalse);
    expect(isValidGmailAddress('a@outlook.com'), isFalse);
    expect(isValidGmailAddress('a@hotmail.com'), isFalse);
    expect(isValidGmailAddress('a@googlemail.com'), isFalse);
    expect(isValidGmailAddress('@gmail.com'), isFalse);
    expect(isValidGmailAddress('not-an-email'), isFalse);
    expect(validateGmailAddress('sap@example.com'), kGmailOnlyErrorMessage);
  });
}
