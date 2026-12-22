const List<String> _weekdayNames = <String>[
  '周一',
  '周二',
  '周三',
  '周四',
  '周五',
  '周六',
  '周日',
];

/// 去掉时分秒，只保留本地日期。
DateTime dateOnly(DateTime value) {
  return DateTime(value.year, value.month, value.day);
}

bool isSameDay(DateTime a, DateTime b) {
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

String weekdayLabel(DateTime value) {
  return _weekdayNames[(value.weekday - 1).clamp(0, 6)];
}

String formatDateCn(DateTime value) {
  return '${value.month}月${value.day}日';
}

String formatDateWithWeekday(DateTime value) {
  return '${value.month}月${value.day}日 ${weekdayLabel(value)}';
}

String formatFullDate(DateTime value) {
  return '${value.year}年${value.month}月${value.day}日 ${weekdayLabel(value)}';
}

String formatTime(DateTime value) {
  final hour = value.hour.toString().padLeft(2, '0');
  final minute = value.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

/// 「今天 / 昨天 / 前天 / 12月20日 周六」
String relativeDayLabel(DateTime day, DateTime today) {
  final diff = dateOnly(today).difference(dateOnly(day)).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (diff == 2) return '前天';
  return formatDateWithWeekday(day);
}

/// 近 [count] 天（含 [endDay]），从最早到最晚排序。
List<DateTime> recentDays(DateTime endDay, {int count = 7}) {
  final end = dateOnly(endDay);
  return List<DateTime>.generate(
    count,
    (index) => DateTime(end.year, end.month, end.day - (count - 1 - index)),
  );
}
