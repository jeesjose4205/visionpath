/// A sequential banknote session. A counted note remains latched until a
/// sustained absence is observed; denomination is never used as identity.
class MoneySession {
  final List<int> _notes = [];
  bool waitingForRemoval = false;
  DateTime? _absenceSince;
  int _absentFrames = 0;
  bool paused = false;

  List<int> get notes => List.unmodifiable(_notes);
  int get totalRupees => _notes.fold(0, (a, b) => a + b);
  Map<int, int> get breakdown {
    final result = <int, int>{};
    for (final note in _notes) {
      result[note] = (result[note] ?? 0) + 1;
    }
    return result;
  }

  bool addConfirmed(int denomination) {
    if (paused || waitingForRemoval || denomination <= 0) return false;
    _notes.add(denomination);
    waitingForRemoval = true;
    _absenceSince = null;
    _absentFrames = 0;
    return true;
  }

  /// Explicit user correction; does not alter the physical removal latch.
  bool addManual(int denomination) {
    if (denomination <= 0) return false;
    _notes.add(denomination);
    return true;
  }

  /// Only an explicit absence contributes; ambiguous frames reset the timer.
  bool observeAbsence(DateTime now) {
    if (!waitingForRemoval || paused) return false;
    _absenceSince ??= now;
    _absentFrames++;
    if (_absentFrames >= 4 &&
        now.difference(_absenceSince!) >= const Duration(seconds: 2)) {
      waitingForRemoval = false;
      _absenceSince = null;
      _absentFrames = 0;
      return true;
    }
    return false;
  }

  void observePresenceOrUncertainty() {
    _absenceSince = null;
    _absentFrames = 0;
  }

  int? undo() => _notes.isEmpty ? null : _notes.removeLast();
  void reset() {
    _notes.clear();
    // Preserve the removal latch: resetting a total does not remove a note.
    _absenceSince = null;
    _absentFrames = 0;
    paused = false;
  }
}

/// Parse a non-negative decimal rupee amount as integer paise.
int? parseRupees(String input) {
  final text = input.trim();
  final match = RegExp(r'^(\d{1,9})(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  return int.parse(match.group(1)!) * 100 +
      int.parse((match.group(2) ?? '').padRight(2, '0'));
}

/// Values are stored in paise. The received ledger contains banknotes only.
class ChangeTransaction {
  int? purchasePaise;
  int? paymentPaise;
  int? get expectedPaise => purchasePaise == null || paymentPaise == null
      ? null
      : paymentPaise! - purchasePaise!;

  String describeVerification(int receivedPaise) {
    final expected = expectedPaise;
    if (expected == null)
      return 'Enter the purchase and payment amounts first.';
    if (expected < 0)
      return 'Payment is insufficient. Change cannot be verified.';
    final difference = receivedPaise - expected;
    final received = formatPaise(receivedPaise);
    final comparison = difference == 0
        ? 'equal to the expected change'
        : '${formatPaise(difference.abs())} rupees ${difference < 0 ? 'less' : 'more'} than the expected change';
    return 'The counted banknotes total $received rupees, which is $comparison. Coins and unsupported denominations are not included.';
  }
}

String formatPaise(int value) => value % 100 == 0
    ? '${value ~/ 100}'
    : '${value ~/ 100}.${(value % 100).toString().padLeft(2, '0')}';

const _small = [
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'ten',
  'eleven',
  'twelve',
  'thirteen',
  'fourteen',
  'fifteen',
  'sixteen',
  'seventeen',
  'eighteen',
  'nineteen',
];
const _tens = [
  '',
  '',
  'twenty',
  'thirty',
  'forty',
  'fifty',
  'sixty',
  'seventy',
  'eighty',
  'ninety',
];

int? _underHundred(List<String> words) {
  if (words.length == 1) {
    final unit = _small.indexOf(words.first);
    if (unit >= 0) return unit;
  }
  if (words.isEmpty || words.length > 2) return null;
  final tens = _tens.indexOf(words.first);
  if (tens < 2) return null;
  if (words.length == 1) return tens * 10;
  final unit = _small.indexOf(words.last);
  return unit >= 1 && unit <= 9 ? tens * 10 + unit : null;
}

int? _wholeAmount(String raw) {
  final text = raw.trim();
  if (RegExp(r'^\d{1,9}$').hasMatch(text)) return int.parse(text);
  final words = text.split(RegExp(r'[\s-]+'));
  const scales = {
    'crore': 10000000,
    'lakh': 100000,
    'million': 1000000,
    'thousand': 1000,
  };
  var total = 0, previous = 1000000000;
  final group = <String>[];
  int? current() {
    if (group.length >= 2 && group[1] == 'hundred') {
      final digit = _small.indexOf(group.first);
      if (digit < 1 || digit > 9) return null;
      var tail = group.sublist(2);
      if (tail.isEmpty) return digit * 100;
      if (tail.first == 'and') tail = tail.sublist(1);
      final rest = _underHundred(tail);
      return rest == null ? null : digit * 100 + rest;
    }
    return _underHundred(group);
  }

  for (final word in words) {
    final scale = scales[word];
    if (scale == null) {
      group.add(word);
      continue;
    }
    final amount = current();
    if (amount == null || amount <= 0 || scale >= previous) return null;
    total += amount * scale;
    previous = scale;
    group.clear();
  }
  final tail = group.isEmpty ? 0 : current();
  if (tail == null || total + tail > 999999999) return null;
  return total + tail;
}

int? amountFromSpeech(String input) {
  final text = input
      .toLowerCase()
      .trim()
      .replaceFirst(
        RegExp(
          r"^(?:(?:the |set (?:the )?)?purchase amount(?: is| to)?|payment amount(?: is)?|i am paying|i'm paying|add(?: a)?)\s+",
        ),
        '',
      )
      .replaceFirst(RegExp(r'\s+(?:banknote|note)$'), '')
      .replaceAll('₹', '')
      .trim();
  final parts = text.split(RegExp(r'\s*rupees?\b'));
  if (parts.length > 2) return null;
  if (parts.length == 2 && parts.last.trim().isNotEmpty) {
    final fraction = RegExp(r'^(?:and )?(.+) pais[ae]$')
        .firstMatch(parts.last.trim());
    final rupees = _wholeAmount(parts.first);
    final paise = fraction == null ? null : _wholeAmount(fraction.group(1)!);
    return rupees == null || paise == null || paise > 99
        ? null
        : rupees * 100 + paise;
  }
  var main = parts.first.trim();
  if (RegExp(
    r'^\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?$|^\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d{1,2})?$',
  ).hasMatch(main))
    main = main.replaceAll(',', '');
  final numeric = parseRupees(main);
  if (numeric != null) return numeric;
  final decimal = main.split(' point ');
  final whole = _wholeAmount(decimal.first);
  if (whole == null || decimal.length > 2) return null;
  if (decimal.length == 1) return whole * 100;
  final digits = decimal.last.split(' ').map(_small.indexOf).toList();
  if (digits.length > 2 || digits.any((v) => v < 0 || v > 9)) return null;
  return whole * 100 +
      digits.first * 10 +
      (digits.length == 2 ? digits.last : 0);
}
