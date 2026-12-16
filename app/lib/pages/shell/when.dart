const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

/// A day in the words of the web app: Today, Yesterday, Tomorrow, then "Fri 27 Nov". The year comes only when it is another year.
String dayWord(DateTime date, DateTime now) {
  final d = _day(date), today = _day(now);
  final diff = d.difference(today).inDays;
  if (diff == 0) return 'Today';
  if (diff == -1) return 'Yesterday';
  if (diff == 1) return 'Tomorrow';
  final base = '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
  return d.year == today.year ? base : '$base ${d.year}';
}

/// The day a server sends as `yyyy-mm-dd`, or null when it is not one.
DateTime? parseDay(String s) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(s);
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// The due day of a task. "Overdue Fri 20 Nov" for a task that is not done and late, else "Due Fri 27 Nov" ("Due Today", "Due Tomorrow").
String dueWord(String due, DateTime now, {bool done = false}) {
  final d = parseDay(due);
  if (d == null) return due.isEmpty ? '' : 'Due $due';
  if (!done && _day(d).isBefore(_day(now))) return 'Overdue ${_plain(d, now)}';
  return 'Due ${dayWord(d, now)}';
}

String _plain(DateTime d, DateTime now) {
  final base = '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
  return d.year == now.year ? base : '$base ${d.year}';
}

/// True when [due] is a day before today.
bool isOverdue(String due, DateTime now) {
  final d = parseDay(due);
  return d != null && _day(d).isBefore(_day(now));
}
