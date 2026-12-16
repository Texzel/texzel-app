import 'package:omi/integrations/texzel/review_client.dart';

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// The chats in the order the list shows them: Pinned, Today, Yesterday, Previous 7 days, Previous 30 days, then one group for each month.
/// Inside a group the newest chat is first. A group with no chat is left out.
List<({String label, List<ChatSummary> chats})> groupChats(List<ChatSummary> all, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final groups = <String, List<ChatSummary>>{};
  final order = <String>[];
  void add(String label, ChatSummary c) {
    if (!groups.containsKey(label)) order.add(label);
    (groups[label] ??= []).add(c);
  }

  final sorted = [...all]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  for (final c in sorted.where((c) => c.pinned)) {
    add('Pinned', c);
  }
  // The fixed groups come before the months, whatever order the chats arrive in.
  const fixed = ['Today', 'Yesterday', 'Previous 7 days', 'Previous 30 days'];
  final monthly = <String, List<ChatSummary>>{};
  final monthOrder = <String>[];
  for (final c in sorted.where((c) => !c.pinned)) {
    final day = DateTime(c.updatedAt.year, c.updatedAt.month, c.updatedAt.day);
    final age = today.difference(day).inDays;
    if (age <= 0) {
      add('Today', c);
    } else if (age == 1) {
      add('Yesterday', c);
    } else if (age <= 7) {
      add('Previous 7 days', c);
    } else if (age <= 30) {
      add('Previous 30 days', c);
    } else {
      final label = '${_months[c.updatedAt.month - 1]} ${c.updatedAt.year}';
      if (!monthly.containsKey(label)) monthOrder.add(label);
      (monthly[label] ??= []).add(c);
    }
  }
  return [
    for (final label in ['Pinned', ...fixed])
      if (groups.containsKey(label)) (label: label, chats: groups[label]!),
    for (final label in monthOrder) (label: label, chats: monthly[label]!),
  ];
}
