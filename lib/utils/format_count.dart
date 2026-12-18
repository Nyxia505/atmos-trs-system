/// `1811` → `1,811`. Counts of three digits or fewer stay unchanged.
String formatCount(num value) {
  final rounded = value.round();
  final negative = rounded < 0;
  final digits = rounded.abs().toString();
  if (digits.length <= 3) {
    return negative ? '-$digits' : digits;
  }
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    final remaining = digits.length - i;
    if (i > 0 && remaining % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  final text = out.toString();
  return negative ? '-$text' : text;
}
