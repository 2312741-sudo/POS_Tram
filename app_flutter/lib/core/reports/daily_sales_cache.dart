// lib/core/reports/daily_sales_cache.dart
// Tổng hợp doanh số theo ngày kinh doanh (khớp 100% với ReportCalculator.calculateRevenueByPeriod)
// và bộ nhớ đệm cục bộ trên máy cho các ngày đã hoàn tất để xem target / so sánh tháng.

import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/bill_model.dart';
import '../domain/business_day.dart';
import 'report_calculator.dart';
import 'report_date_utils.dart';

class DailySalesSummary {
  final String ymd;
  final int paidBillsCount;
  final int cancelledBillsCount;
  final int grossRevenue;
  final int totalDiscount;
  final int vatAmount;
  final int netRevenue;
  final int cashRevenue;
  final int transferRevenue;
  final int cardRevenue;
  final int takeawayCount;
  final int takeawayRevenue;
  final int businessDayStartMinute;

  const DailySalesSummary({
    required this.ymd,
    required this.paidBillsCount,
    required this.cancelledBillsCount,
    required this.grossRevenue,
    required this.totalDiscount,
    required this.vatAmount,
    required this.netRevenue,
    required this.cashRevenue,
    required this.transferRevenue,
    required this.cardRevenue,
    required this.takeawayCount,
    required this.takeawayRevenue,
    required this.businessDayStartMinute,
  });

  factory DailySalesSummary.empty(String ymd, {required int businessDayStartMinute}) {
    return DailySalesSummary(
      ymd: ymd,
      paidBillsCount: 0,
      cancelledBillsCount: 0,
      grossRevenue: 0,
      totalDiscount: 0,
      vatAmount: 0,
      netRevenue: 0,
      cashRevenue: 0,
      transferRevenue: 0,
      cardRevenue: 0,
      takeawayCount: 0,
      takeawayRevenue: 0,
      businessDayStartMinute: BusinessDay.normalize(businessDayStartMinute),
    );
  }

  Map<String, dynamic> toJson() => {
        'ymd': ymd,
        'paidBillsCount': paidBillsCount,
        'cancelledBillsCount': cancelledBillsCount,
        'grossRevenue': grossRevenue,
        'totalDiscount': totalDiscount,
        'vatAmount': vatAmount,
        'netRevenue': netRevenue,
        'cashRevenue': cashRevenue,
        'transferRevenue': transferRevenue,
        'cardRevenue': cardRevenue,
        'takeawayCount': takeawayCount,
        'takeawayRevenue': takeawayRevenue,
        'businessDayStartMinute': businessDayStartMinute,
      };

  factory DailySalesSummary.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic v) => (v is num) ? v.round() : (int.tryParse(v?.toString() ?? '') ?? 0);
    return DailySalesSummary(
      ymd: json['ymd']?.toString() ?? '',
      paidBillsCount: asInt(json['paidBillsCount']),
      cancelledBillsCount: asInt(json['cancelledBillsCount']),
      grossRevenue: asInt(json['grossRevenue']),
      totalDiscount: asInt(json['totalDiscount']),
      vatAmount: asInt(json['vatAmount']),
      netRevenue: asInt(json['netRevenue']),
      cashRevenue: asInt(json['cashRevenue']),
      transferRevenue: asInt(json['transferRevenue']),
      cardRevenue: asInt(json['cardRevenue']),
      takeawayCount: asInt(json['takeawayCount']),
      takeawayRevenue: asInt(json['takeawayRevenue']),
      businessDayStartMinute: BusinessDay.normalize(json['businessDayStartMinute']),
    );
  }
}

class DailySalesTotals {
  final int paidBillsCount;
  final int cancelledBillsCount;
  final int grossRevenue;
  final int totalDiscount;
  final int vatAmount;
  final int netRevenue;
  final int cashRevenue;
  final int transferRevenue;
  final int cardRevenue;
  final int takeawayCount;
  final int takeawayRevenue;
  final int dayCount;
  final int activeDayCount;

  const DailySalesTotals({
    required this.paidBillsCount,
    required this.cancelledBillsCount,
    required this.grossRevenue,
    required this.totalDiscount,
    required this.vatAmount,
    required this.netRevenue,
    required this.cashRevenue,
    required this.transferRevenue,
    required this.cardRevenue,
    required this.takeawayCount,
    required this.takeawayRevenue,
    required this.dayCount,
    required this.activeDayCount,
  });

  int get avgPerOrder => paidBillsCount > 0 ? (netRevenue / paidBillsCount).round() : 0;
  int get avgPerDay => dayCount > 0 ? (netRevenue / dayCount).round() : 0;
}

class DailySalesAggregator {
  DailySalesAggregator._();

  static bool _isTakeaway(BillModel b) {
    final t = b.tableName.toLowerCase();
    final z = b.zone.toLowerCase();
    return t.contains('mang về') || t.contains('mang ve') || z.contains('mang về') || z.contains('mang ve');
  }

  /// Tổng hợp hóa đơn theo từng ngày kinh doanh `YYYY-MM-DD`.
  /// Logic cộng dồn khớp 100% với `ReportCalculator.calculateRevenueByPeriod(..., PeriodType.day)`.
  static Map<String, DailySalesSummary> summarizeByDay(
    List<BillModel> rawBills, {
    required int businessDayStartMinute,
  }) {
    final cleanStart = BusinessDay.normalize(businessDayStartMinute);
    final deduped = ReportCalculator.deduplicateBills(rawBills);
    final accMap = <String, _MutableDayAcc>{};

    for (final b in deduped) {
      if (b.status != 'PAID' && b.status != 'CANCELLED') continue;
      final dt = ReportDateUtils.toUtc7(BusinessDay.shiftMs(b.reportTimeMs, cleanStart));
      final ymd = ReportDateUtils.formatYmd(dt);
      final acc = accMap.putIfAbsent(ymd, () => _MutableDayAcc(ymd, cleanStart));

      if (b.status == 'PAID') {
        acc.paidBillsCount += 1;
        acc.grossRevenue += b.subTotal;
        acc.totalDiscount += b.reportTotalDiscount;
        acc.vatAmount += b.vatAmount;
        acc.netRevenue += b.finalAmount;
        final p = b.paymentPortions;
        acc.cashRevenue += p['CASH']!;
        acc.transferRevenue += p['TRANSFER_QR']!;
        acc.cardRevenue += p['CARD']!;
        if (_isTakeaway(b)) {
          acc.takeawayCount += 1;
          acc.takeawayRevenue += b.finalAmount;
        }
      } else if (b.isPaidCancel) {
        // Đơn hủy CHƯA thanh toán chỉ tính vào món hủy, không phải đơn hủy (khớp Báo cáo tổng quan)
        acc.cancelledBillsCount += 1;
      }
    }

    return {
      for (final e in accMap.entries) e.key: e.value.toSummary(),
    };
  }

  static List<String> enumerateYmdRange(DateTime startDate, DateTime endDate) {
    var s = DateTime.utc(startDate.year, startDate.month, startDate.day);
    var e = DateTime.utc(endDate.year, endDate.month, endDate.day);
    if (e.isBefore(s)) {
      final tmp = s;
      s = e;
      e = tmp;
    }
    final out = <String>[];
    var cur = s;
    while (!cur.isAfter(e)) {
      out.add(ReportDateUtils.formatYmd(cur));
      cur = cur.add(const Duration(days: 1));
    }
    return out;
  }

  static DailySalesTotals sumTotals(Iterable<DailySalesSummary> days, {int? totalDaysInRange}) {
    int paid = 0;
    int cancel = 0;
    int gross = 0;
    int disc = 0;
    int vat = 0;
    int net = 0;
    int cash = 0;
    int transfer = 0;
    int card = 0;
    int takeawayCnt = 0;
    int takeawayRev = 0;
    int count = 0;
    int activeDays = 0;

    for (final d in days) {
      count++;
      paid += d.paidBillsCount;
      cancel += d.cancelledBillsCount;
      gross += d.grossRevenue;
      disc += d.totalDiscount;
      vat += d.vatAmount;
      net += d.netRevenue;
      cash += d.cashRevenue;
      transfer += d.transferRevenue;
      card += d.cardRevenue;
      takeawayCnt += d.takeawayCount;
      takeawayRev += d.takeawayRevenue;
      if (d.paidBillsCount > 0 || d.netRevenue > 0) activeDays++;
    }

    return DailySalesTotals(
      paidBillsCount: paid,
      cancelledBillsCount: cancel,
      grossRevenue: gross,
      totalDiscount: disc,
      vatAmount: vat,
      netRevenue: net,
      cashRevenue: cash,
      transferRevenue: transfer,
      cardRevenue: card,
      takeawayCount: takeawayCnt,
      takeawayRevenue: takeawayRev,
      dayCount: totalDaysInRange ?? count,
      activeDayCount: activeDays,
    );
  }

  static double? comparePercent(int current, int previous) {
    if (previous == 0) return null;
    return (((current - previous) / previous) * 1000).round() / 10.0;
  }
}

class _MutableDayAcc {
  final String ymd;
  final int businessDayStartMinute;
  int paidBillsCount = 0;
  int cancelledBillsCount = 0;
  int grossRevenue = 0;
  int totalDiscount = 0;
  int vatAmount = 0;
  int netRevenue = 0;
  int cashRevenue = 0;
  int transferRevenue = 0;
  int cardRevenue = 0;
  int takeawayCount = 0;
  int takeawayRevenue = 0;

  _MutableDayAcc(this.ymd, this.businessDayStartMinute);

  DailySalesSummary toSummary() => DailySalesSummary(
        ymd: ymd,
        paidBillsCount: paidBillsCount,
        cancelledBillsCount: cancelledBillsCount,
        grossRevenue: grossRevenue,
        totalDiscount: totalDiscount,
        vatAmount: vatAmount,
        netRevenue: netRevenue,
        cashRevenue: cashRevenue,
        transferRevenue: transferRevenue,
        cardRevenue: cardRevenue,
        takeawayCount: takeawayCount,
        takeawayRevenue: takeawayRevenue,
        businessDayStartMinute: businessDayStartMinute,
      );
}

/// Bộ nhớ đệm bền vững trên máy (SharedPreferences) cho tổng doanh số các NGÀY ĐÃ QUA.
/// Tuyệt đối không xóa dữ liệu đăng nhập hay cấu hình máy in khi dọn bộ nhớ đệm.
class DailySalesLocalCache {
  DailySalesLocalCache._();

  // v2: tổng giảm giá theo công thức báo cáo chung + không đếm đơn hủy chưa thanh toán → bỏ số cũ (v1)
  static const String keyPrefix = 'daily_sales_v2_';
  static const String _keysIndex = 'daily_sales_v2_keys';
  static const String _legacyPrefix = 'daily_sales_v1_';
  static bool _legacyPurged = false;

  static Future<void> _purgeLegacy(SharedPreferences prefs) async {
    if (_legacyPurged) return;
    _legacyPurged = true;
    for (final k in prefs.getKeys().where((k) => k.startsWith(_legacyPrefix)).toList()) {
      await prefs.remove(k);
    }
  }
  static const int maxCachedDaysPerStore = 400;

  static String _storeKey(String storeCode, int startMin) =>
      '$keyPrefix${storeCode.trim().toUpperCase()}_${BusinessDay.normalize(startMin)}';

  static Future<Map<String, DailySalesSummary>> loadStoreCache(
    String storeCode,
    int businessDayStartMinute,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await _purgeLegacy(prefs);
      final key = _storeKey(storeCode, businessDayStartMinute);
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, DailySalesSummary>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          final summary = DailySalesSummary.fromJson(Map<String, dynamic>.from(v));
          if (summary.ymd.isNotEmpty) {
            result[k.toString()] = summary;
          }
        }
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  /// Chỉ lưu các ngày đã hoàn tất (`ymd < todayYmd`). Không lưu ngày hôm nay.
  static Future<void> savePastDays({
    required String storeCode,
    required int businessDayStartMinute,
    required Map<String, DailySalesSummary> entries,
    required String todayYmd,
  }) async {
    final cleanStart = BusinessDay.normalize(businessDayStartMinute);
    final pastOnly = <String, DailySalesSummary>{};
    entries.forEach((ymd, summary) {
      if (ymd.compareTo(todayYmd) < 0) {
        pastOnly[ymd] = summary;
      }
    });
    if (pastOnly.isEmpty) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _storeKey(storeCode, cleanStart);
      final existing = await loadStoreCache(storeCode, cleanStart);
      final merged = <String, DailySalesSummary>{...existing, ...pastOnly};

      // Cắt bớt nếu vượt quá maxCachedDaysPerStore (giữ ngày mới nhất)
      if (merged.length > maxCachedDaysPerStore) {
        final sortedKeys = merged.keys.toList()..sort();
        final removeCount = sortedKeys.length - maxCachedDaysPerStore;
        for (int i = 0; i < removeCount; i++) {
          merged.remove(sortedKeys[i]);
        }
      }

      final jsonMap = <String, dynamic>{
        for (final e in merged.entries) e.key: e.value.toJson(),
      };
      await prefs.setString(key, jsonEncode(jsonMap));

      final tracked = (prefs.getStringList(_keysIndex) ?? const <String>[]).toSet();
      if (!tracked.contains(key)) {
        tracked.add(key);
        await prefs.setStringList(_keysIndex, tracked.toList());
      }
    } catch (_) {}
  }

  static Future<void> invalidateStore(String storeCode) async {
    final codePrefix = '$keyPrefix${storeCode.trim().toUpperCase()}_';
    try {
      final prefs = await SharedPreferences.getInstance();
      final tracked = (prefs.getStringList(_keysIndex) ?? const <String>[]).toList();
      final allKeys = <String>{...tracked, ...prefs.getKeys()};
      final remaining = <String>[];
      for (final k in allKeys) {
        if (k.startsWith(codePrefix)) {
          await prefs.remove(k);
        } else if (k.startsWith(keyPrefix) && k != _keysIndex) {
          remaining.add(k);
        }
      }
      await prefs.setStringList(_keysIndex, remaining);
    } catch (_) {}
  }

  /// Dọn MỘT LẦN trên mỗi máy số đã lưu theo cách cũ (bản trước dùng số lưu làm kết quả cuối → có thể đã sai).
  static Future<void> purgeLegacyOnce() async {
    const flag = 'daily_sales_legacy_purged_v2';
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(flag) == true) return;
      await clearAll();
      await prefs.setBool(flag, true);
    } catch (_) {}
  }

  static Future<void> clearAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final tracked = prefs.getStringList(_keysIndex) ?? const <String>[];
      final toRemove = <String>{
        ...tracked,
        for (final k in prefs.getKeys())
          if (k.startsWith(keyPrefix)) k,
      };
      for (final k in toRemove) {
        await prefs.remove(k);
      }
      await prefs.remove(_keysIndex);
    } catch (_) {}
  }
}
