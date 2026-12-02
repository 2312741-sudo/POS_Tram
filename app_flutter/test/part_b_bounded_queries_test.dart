import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/business_day.dart';
import 'package:tram_flutter/core/reports/bill_isolate_parser.dart';
import 'package:tram_flutter/core/reports/bill_query_window.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/core/reports/report_date_utils.dart';
import 'package:tram_flutter/data/models/bill_model.dart';

Map<String, dynamic> _rawBill({
  required String id,
  required int createdAt,
  int? closedAt,
  int? cancelledAt,
  Object? timestamp,
  String status = 'PAID',
  int subTotal = 50000,
  int totalDiscount = 0,
  int? finalAmount,
  String paymentMethod = 'CASH',
  List<Map<String, dynamic>>? items,
}) {
  final amt = finalAmount ?? (subTotal - totalDiscount);
  return <String, dynamic>{
    'id': id,
    'billCode': 'HD-$id',
    'tableName': 'Bàn 01',
    'zone': 'Trong',
    'status': status,
    'staffUsername': 'cashier1',
    'staffFullName': 'Thu Ngân 1',
    'createdAt': createdAt,
    if (closedAt != null) 'closedAt': closedAt,
    if (cancelledAt != null) 'cancelledAt': cancelledAt,
    if (timestamp != null) 'timestamp': timestamp,
    'subTotal': subTotal,
    'totalDiscount': totalDiscount,
    'finalAmount': amt,
    'totalAmount': amt,
    'paymentMethod': paymentMethod,
    'itemsJson': jsonEncode(items ??
        [
          {'productId': 1, 'name': 'Trà chanh', 'price': subTotal, 'quantity': 1},
        ]),
  };
}

/// Giả lập chính xác 6 truy vấn giới hạn RTDB (`timestamp`, `createdAt`, `cancelledAt`
/// trên cả `bills` và `history`) + 1-time legacy probe (`timestamp <= 0` hoặc String).
Future<List<BillModel>> _simulateBoundedQueryAndFilter({
  required Map<String, Map<String, dynamic>> rawBills,
  required Map<String, Map<String, dynamic>> rawHistory,
  required DateTime startDate,
  required DateTime endDate,
  required int offsetMin,
}) async {
  final window = BillQueryWindow.forBusinessDates(
    startDate,
    endDate,
    businessDayStartMinutes: offsetMin,
  );

  Map<String, Map<String, dynamic>> filterByFieldRange(
    Map<String, Map<String, dynamic>> src,
    String field,
  ) {
    final out = <String, Map<String, dynamic>>{};
    src.forEach((k, v) {
      final val = v[field];
      if (val is num && val >= window.fromMs && val <= window.toMs) {
        out[k] = v;
      }
    });
    return out;
  }

  Map<String, Map<String, dynamic>> legacyProbe(Map<String, Map<String, dynamic>> src) {
    final out = <String, Map<String, dynamic>>{};
    src.forEach((k, v) {
      final ts = v['timestamp'];
      if (ts is num && ts <= 0) {
        out[k] = v;
      } else if (ts is String) {
        out[k] = v;
      }
    });
    return out;
  }

  final mergedBills = BillQueryWindow.mergeRawNodeSnapshots([
    filterByFieldRange(rawBills, 'timestamp'),
    filterByFieldRange(rawBills, 'createdAt'),
    filterByFieldRange(rawBills, 'cancelledAt'),
    legacyProbe(rawBills),
  ]);
  final mergedHist = BillQueryWindow.mergeRawNodeSnapshots([
    filterByFieldRange(rawHistory, 'timestamp'),
    filterByFieldRange(rawHistory, 'createdAt'),
    filterByFieldRange(rawHistory, 'cancelledAt'),
    legacyProbe(rawHistory),
  ]);

  final parsed = await parseBillsOffMainThread(mergedBills, mergedHist, offsetMin);
  return parsed.where((b) {
    final dt = ReportDateUtils.toUtc7(BusinessDay.shiftMs(b.reportTimeMs, offsetMin));
    return ReportDateUtils.isInRange(dt, startDate, endDate);
  }).toList();
}

void main() {
  tearDown(() {
    BusinessDay.startMinutes = 0;
  });

  group('BusinessDay listener & BillQueryWindow', () {
    test('startMinutes notifies listeners only on actual change', () {
      final events = <int>[];
      void listener(int v) => events.add(v);
      BusinessDay.addStartMinutesListener(listener);
      addTearDown(() => BusinessDay.removeStartMinutesListener(listener));

      BusinessDay.startMinutes = 240;
      BusinessDay.startMinutes = 240; // trùng giá trị → không bắn lại
      BusinessDay.startMinutes = 180;
      expect(events, [240, 180]);
    });

    test('computes UTC+7 business day boundaries for 00:00 and 04:00 startMinutes', () {
      final d = DateTime(2026, 12, 2);

      // 00:00 ngày 02/12 UTC+7 == 17:00 ngày 01/12 UTC
      final wZero = BillQueryWindow.forBusinessDates(d, d, businessDayStartMinutes: 0);
      expect(wZero.fromMs, DateTime.utc(2026, 12, 1, 17, 0, 0).millisecondsSinceEpoch);
      expect(wZero.toMs, DateTime.utc(2026, 12, 2, 16, 59, 59, 999).millisecondsSinceEpoch);

      // 04:00 ngày 02/12 UTC+7 == 21:00 ngày 01/12 UTC
      final w04 = BillQueryWindow.forBusinessDates(d, d, businessDayStartMinutes: 240);
      expect(w04.fromMs, DateTime.utc(2026, 12, 1, 21, 0, 0).millisecondsSinceEpoch);
      expect(w04.toMs, DateTime.utc(2026, 12, 3, 20, 59, 59, 999).millisecondsSinceEpoch - const Duration(days: 1).inMilliseconds);

      // Đơn 01:30 sáng ngày 03/12 UTC+7 (= 18:30 ngày 02/12 UTC) phải thuộc ngày kinh doanh 02/12
      final lateNightMs = DateTime.utc(2026, 12, 2, 18, 30).millisecondsSinceEpoch;
      expect(lateNightMs >= w04.fromMs && lateNightMs <= w04.toMs, isTrue);

      final dec3Window = BillQueryWindow.forBusinessDates(DateTime(2026, 12, 3), DateTime(2026, 12, 3), businessDayStartMinutes: 240);
      expect(lateNightMs < dec3Window.fromMs, isTrue);

      // Đơn đúng 04:00 sáng ngày 03/12 UTC+7 (= 21:00 ngày 02/12 UTC) thuộc ngày 03/12
      final fourAmDec3Ms = DateTime.utc(2026, 12, 2, 21, 0).millisecondsSinceEpoch;
      expect(fourAmDec3Ms >= dec3Window.fromMs && fourAmDec3Ms <= dec3Window.toMs, isTrue);
    });

    test('liveSinceMs handles post-midnight business day and clamps earliest open shift at 48h', () {
      // 00:30 sáng 03/12 UTC+7 = 17:30 02/12 UTC → ngày kinh doanh vẫn là 02/12 (bắt đầu 04:00 02/12 UTC+7 = 21:00 01/12 UTC)
      final nowMs = DateTime.utc(2026, 12, 2, 17, 30).millisecondsSinceEpoch;
      final expectedDayStart = DateTime.utc(2026, 12, 1, 21, 0).millisecondsSinceEpoch;

      expect(
        BillQueryWindow.liveSinceMs(nowMs: nowMs, businessDayStartMinutes: 240),
        expectedDayStart,
      );

      final shiftOpenEarlier = expectedDayStart - 5 * 3600 * 1000;
      expect(
        BillQueryWindow.liveSinceMs(
          nowMs: nowMs,
          businessDayStartMinutes: 240,
          earliestOpenShiftMs: shiftOpenEarlier,
        ),
        shiftOpenEarlier,
      );

      final ancientShift = expectedDayStart - 100 * 3600 * 1000;
      expect(
        BillQueryWindow.liveSinceMs(
          nowMs: nowMs,
          businessDayStartMinutes: 240,
          earliestOpenShiftMs: ancientShift,
        ),
        expectedDayStart - 48 * 3600 * 1000,
      );
    });
  });

  group('parseBillsOffMainThread parity (inline vs background Isolate)', () {
    test('small and large batches match ReportCalculator.mergeAndParseBills 100%', () async {
      final baseMs = DateTime.utc(2026, 12, 1, 10, 0).millisecondsSinceEpoch;
      final smallRaw = <String, dynamic>{
        for (int i = 0; i < 20; i++)
          'B$i': _rawBill(id: 'B$i', createdAt: baseMs + i * 1000, closedAt: baseMs + i * 1000 + 500, timestamp: baseMs + i * 1000 + 500),
      };
      final largeRaw = <String, dynamic>{
        for (int i = 0; i < 250; i++)
          'L$i': _rawBill(id: 'L$i', createdAt: baseMs + i * 1000, closedAt: baseMs + i * 1000 + 500, timestamp: baseMs + i * 1000 + 500),
      };

      final expectedSmall = ReportCalculator.mergeAndParseBills(smallRaw, null);
      final actualSmall = await parseBillsOffMainThread(smallRaw, null, 240);
      expect(actualSmall.map((b) => b.id).toList(), expectedSmall.map((b) => b.id).toList());

      final expectedLarge = ReportCalculator.mergeAndParseBills(largeRaw, null);
      final actualLarge = await parseBillsOffMainThread(largeRaw, null, 240);
      expect(actualLarge, hasLength(250));
      expect(actualLarge.map((b) => b.id).toList(), expectedLarge.map((b) => b.id).toList());
      expect(
        actualLarge.fold<int>(0, (s, b) => s + b.finalAmount),
        expectedLarge.fold<int>(0, (s, b) => s + b.finalAmount),
      );
    });
  });

  group('Bounded 6-query + legacy-probe parity simulator', () {
    test('produces 100% identical bills and overview metrics across edge-case timestamps', () async {
      const offsetMin = 240; // 04:00 AM
      final dec01Noon = DateTime.utc(2026, 12, 1, 5, 0).millisecondsSinceEpoch; // 12:00 UTC+7 Dec 01
      final dec02Day = DateTime.utc(2026, 12, 2, 7, 0).millisecondsSinceEpoch; // 14:00 UTC+7 Dec 02
      final dec03PreCutoff = DateTime.utc(2026, 12, 2, 19, 30).millisecondsSinceEpoch; // 02:30 UTC+7 Dec 03 -> business Dec 02
      final dec03PostCutoff = DateTime.utc(2026, 12, 2, 21, 5).millisecondsSinceEpoch; // 04:05 UTC+7 Dec 03 -> business Dec 03

      final rawBills = <String, Map<String, dynamic>>{
        // 1. Đơn tạo 5 ngày trước (27/11) nhưng chốt thanh toán hôm nay (03/12 10:00 UTC+7)
        'long_open_paid': _rawBill(
          id: 'long_open_paid',
          createdAt: DateTime.utc(2026, 11, 27, 4, 0).millisecondsSinceEpoch,
          closedAt: dec03PostCutoff + 6 * 3600 * 1000,
          timestamp: dec03PostCutoff + 6 * 3600 * 1000,
          subTotal: 80000,
          totalDiscount: 10000,
          paymentMethod: 'TRANSFER_QR',
        ),
        // 2. Đơn thanh toán 01/12 nhưng bị HỦY ngày 02/12 (cancelledAt != closedAt/timestamp!)
        'cancelled_late': _rawBill(
          id: 'cancelled_late',
          status: 'CANCELLED',
          createdAt: dec01Noon - 60000,
          closedAt: dec01Noon,
          timestamp: dec01Noon,
          cancelledAt: dec02Day,
          subTotal: 45000,
        ),
        // 3. Đơn OPEN chỉ có createdAt, không có timestamp/closedAt
        'open_no_ts': _rawBill(
          id: 'open_no_ts',
          status: 'OPEN',
          createdAt: dec03PreCutoff,
          subTotal: 30000,
        ),
        // 4. Đơn 02:30 sáng ngày 03/12 (trước 04:00 → phải tính vào ngày kinh doanh 02/12)
        'after_midnight_biz_dec2': _rawBill(
          id: 'after_midnight_biz_dec2',
          createdAt: dec03PreCutoff - 10000,
          closedAt: dec03PreCutoff,
          timestamp: dec03PreCutoff,
          subTotal: 60000,
        ),
        // 5. Đơn 04:05 sáng ngày 03/12 (sau 04:00 → thuộc ngày kinh doanh 03/12)
        'morning_biz_dec3': _rawBill(
          id: 'morning_biz_dec3',
          createdAt: dec03PostCutoff - 5000,
          closedAt: dec03PostCutoff,
          timestamp: dec03PostCutoff,
          subTotal: 90000,
        ),
        // 6. Dữ liệu legacy có timestamp là chuỗi ISO
        'legacy_iso_ts': _rawBill(
          id: 'legacy_iso_ts',
          createdAt: dec02Day - 30000,
          closedAt: dec02Day,
          timestamp: '2026-12-02T14:00:00.000+07:00',
          subTotal: 40000,
        ),
      };

      // history chỉ chứa phần tóm tắt giống production (thiếu items) cho 2 đơn
      final rawHistory = <String, Map<String, dynamic>>{
        'cancelled_late': {
          'id': 'cancelled_late',
          'billCode': 'HD-cancelled_late',
          'status': 'CANCELLED',
          'timestamp': dec01Noon,
          'cancelledAt': dec02Day,
          'finalAmount': 45000,
        },
        'after_midnight_biz_dec2': {
          'id': 'after_midnight_biz_dec2',
          'billCode': 'HD-after_midnight_biz_dec2',
          'status': 'PAID',
          'timestamp': dec03PreCutoff,
          'finalAmount': 60000,
        },
      };

      BusinessDay.startMinutes = offsetMin;
      final fullMerged = ReportCalculator.mergeAndParseBills(rawBills, rawHistory);

      for (final date in [
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 2),
        DateTime(2026, 12, 3),
      ]) {
        final fullFiltered = fullMerged.where((b) {
          final dt = ReportDateUtils.toUtc7(BusinessDay.shiftMs(b.reportTimeMs, offsetMin));
          return ReportDateUtils.isInRange(dt, date, date);
        }).toList();

        final boundedFiltered = await _simulateBoundedQueryAndFilter(
          rawBills: rawBills,
          rawHistory: rawHistory,
          startDate: date,
          endDate: date,
          offsetMin: offsetMin,
        );

        expect(
          boundedFiltered.map((b) => b.id).toList(),
          fullFiltered.map((b) => b.id).toList(),
          reason: 'Mismatch bill IDs on ${ReportDateUtils.formatYmd(date)}',
        );

        final ovExpected = ReportCalculator.calculateOverviewReport(fullFiltered);
        final ovActual = ReportCalculator.calculateOverviewReport(boundedFiltered);
        expect(ovActual.paidBillsCount, ovExpected.paidBillsCount);
        expect(ovActual.cancelledBillsCount, ovExpected.cancelledBillsCount);
        expect(ovActual.grossRevenue, ovExpected.grossRevenue);
        expect(ovActual.totalDiscount, ovExpected.totalDiscount);
        expect(ovActual.netRevenue, ovExpected.netRevenue);
      }
    });
  });
}
