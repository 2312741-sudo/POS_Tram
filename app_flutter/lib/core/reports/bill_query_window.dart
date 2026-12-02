// lib/core/reports/bill_query_window.dart
//
// Cửa sổ truy vấn hóa đơn theo NGÀY KINH DOANH (UTC+7 + lùi [businessDayStartMinutes]).
// Thuần Dart (không import Flutter) để dùng chung giữa repository và unit test.

import '../domain/business_day.dart';

class BillQueryWindow {
  final int fromMs;
  final int toMs;
  final int businessDayStartMinutes;

  const BillQueryWindow({
    required this.fromMs,
    required this.toMs,
    required this.businessDayStartMinutes,
  });

  static const int _utc7Ms = 7 * 3600 * 1000;
  static const int _maxOpenShiftLookbackMs = 48 * 3600 * 1000;

  /// Mốc bắt đầu (epoch ms) của ngày kinh doanh [businessDate] (chỉ lấy year/month/day).
  static int startOfBusinessDateMs(DateTime businessDate, {int? businessDayStartMinutes}) {
    final offsetMin = BusinessDay.normalize(businessDayStartMinutes ?? BusinessDay.startMinutes);
    final midnightUtc7AsEpoch = DateTime.utc(
          businessDate.year,
          businessDate.month,
          businessDate.day,
        ).millisecondsSinceEpoch -
        _utc7Ms;
    return midnightUtc7AsEpoch + offsetMin * 60000;
  }

  /// Mốc kết thúc (epoch ms, inclusive) của ngày kinh doanh [businessDate].
  static int endOfBusinessDateMs(DateTime businessDate, {int? businessDayStartMinutes}) {
    return startOfBusinessDateMs(
          businessDate,
          businessDayStartMinutes: businessDayStartMinutes,
        ) +
        const Duration(days: 1).inMilliseconds -
        1;
  }

  /// Tạo khoảng [fromMs, toMs] bao trọn từ [startDate] đến hết [endDate] theo ngày kinh doanh.
  static BillQueryWindow forBusinessDates(
    DateTime startDate,
    DateTime endDate, {
    int? businessDayStartMinutes,
  }) {
    final offsetMin = BusinessDay.normalize(businessDayStartMinutes ?? BusinessDay.startMinutes);
    final sDay = DateTime.utc(startDate.year, startDate.month, startDate.day);
    final eDay = DateTime.utc(endDate.year, endDate.month, endDate.day);
    final first = sDay.isAfter(eDay) ? eDay : sDay;
    final last = sDay.isAfter(eDay) ? sDay : eDay;
    return BillQueryWindow(
      fromMs: startOfBusinessDateMs(first, businessDayStartMinutes: offsetMin),
      toMs: endOfBusinessDateMs(last, businessDayStartMinutes: offsetMin),
      businessDayStartMinutes: offsetMin,
    );
  }

  /// Ngày kinh doanh hiện tại (UTC+7 sau khi lùi [businessDayStartMinutes]).
  static DateTime currentBusinessDate({int? nowMs, int? businessDayStartMinutes}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final offsetMin = BusinessDay.normalize(businessDayStartMinutes ?? BusinessDay.startMinutes);
    final ymd = BusinessDay.dateOf(now, offsetMin);
    final parts = ymd.split('-');
    return DateTime(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }

  /// Kiểm tra xem khoảng [startDate..endDate] có chỉ là ĐÚNG ngày kinh doanh hiện tại không.
  static bool isCurrentBusinessDayOnly(
    DateTime startDate,
    DateTime endDate, {
    int? nowMs,
    int? businessDayStartMinutes,
  }) {
    final today = currentBusinessDate(
      nowMs: nowMs,
      businessDayStartMinutes: businessDayStartMinutes,
    );
    return startDate.year == today.year &&
        startDate.month == today.month &&
        startDate.day == today.day &&
        endDate.year == today.year &&
        endDate.month == today.month &&
        endDate.day == today.day;
  }

  /// Mốc bắt đầu dùng cho stream realtime "hôm nay":
  /// từ đầu ngày kinh doanh hiện tại, hoặc sớm hơn tới lúc mở ca hiện tại (giới hạn tối đa -48h).
  static int liveSinceMs({
    int? nowMs,
    int? businessDayStartMinutes,
    int? earliestOpenShiftMs,
  }) {
    final today = currentBusinessDate(
      nowMs: nowMs,
      businessDayStartMinutes: businessDayStartMinutes,
    );
    final dayStart = startOfBusinessDateMs(
      today,
      businessDayStartMinutes: businessDayStartMinutes,
    );
    if (earliestOpenShiftMs != null && earliestOpenShiftMs > 0 && earliestOpenShiftMs < dayStart) {
      final floor = dayStart - _maxOpenShiftLookbackMs;
      return earliestOpenShiftMs < floor ? floor : earliestOpenShiftMs;
    }
    return dayStart;
  }

  /// Gộp nhiều snapshot thô (`bills` hoặc `history`) trả về từ nhiều truy vấn `startAt` khác nhau.
  static Map<String, Object?> mergeRawNodeSnapshots(Iterable<Object?> snapshots) {
    final merged = <String, Object?>{};
    for (final raw in snapshots) {
      if (raw is Map) {
        raw.forEach((k, v) {
          if (v is Map) {
            final key = k.toString().trim();
            if (key.isNotEmpty) merged[key] = v;
          }
        });
      } else if (raw is List) {
        for (int i = 0; i < raw.length; i++) {
          final v = raw[i];
          if (v is Map) {
            merged[i.toString()] = v;
          }
        }
      }
    }
    return merged;
  }
}
