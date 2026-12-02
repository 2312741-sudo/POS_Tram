import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/business_day.dart';
import 'package:tram_flutter/core/reports/bill_query_window.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/core/reports/report_date_utils.dart';
import 'package:tram_flutter/core/reports/report_models.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/models/product_model.dart';
import 'package:tram_flutter/data/models/shift_model.dart';

final _snapshotDir = Platform.environment['PARITY_SNAPSHOT_DIR'];
final _hasSnapshot = _snapshotDir != null &&
    _snapshotDir!.isNotEmpty &&
    File('$_snapshotDir/TRAM01_bills.json').existsSync();

Map<String, dynamic> _readJsonMap(String fileName) {
  final raw = File('$_snapshotDir/$fileName').readAsStringSync();
  return Map<String, dynamic>.from(jsonDecode(raw) as Map);
}

Map<int, ProductModel> _buildProductsMap(Map<String, dynamic> rawProducts) {
  final map = <int, ProductModel>{};
  rawProducts.forEach((key, val) {
    if (val is Map) {
      final p = ProductModel.fromMap(Map<dynamic, dynamic>.from(val), key);
      if (p.effectiveId > 0) map[p.effectiveId] = p;
      if (p.id > 0) map[p.id] = p;
    }
  });
  return map;
}

Map<String, dynamic> _extractBoundedMap(
  Map<String, dynamic> src,
  int fromMs,
  int toMs,
) {
  final out = <String, dynamic>{};
  src.forEach((k, v) {
    if (v is! Map) return;
    final ts = v['timestamp'];
    final cr = v['createdAt'];
    final ca = v['cancelledAt'];
    final inRange = (ts is num && ts >= fromMs && ts <= toMs) ||
        (cr is num && cr >= fromMs && cr <= toMs) ||
        (ca is num && ca >= fromMs && ca <= toMs);
    final isLegacy = ts == null || ts is bool || ts is String || (ts is num && ts <= 0);
    if (inRange || isLegacy) {
      out[k] = v;
    }
  });
  return out;
}

void main() {
  tearDown(() {
    BusinessDay.startMinutes = 0;
  });

  if (!_hasSnapshot) {
    test('parity snapshot skipped when PARITY_SNAPSHOT_DIR is unset', () {
      expect(true, isTrue);
    });
    return;
  }

  final ranges = <(String, DateTime, DateTime)>[
    ('Hôm nay (2026-12-02)', DateTime(2026, 12, 2), DateTime(2026, 12, 2)),
    ('Hôm qua (2026-12-01)', DateTime(2026, 12, 1), DateTime(2026, 12, 1)),
    ('7 ngày (2026-11-26..12-02)', DateTime(2026, 11, 26), DateTime(2026, 12, 2)),
    ('Tháng này (2026-12)', DateTime(2026, 12, 1), DateTime(2026, 12, 2)),
    ('Tháng trước (2026-11)', DateTime(2026, 11, 1), DateTime(2026, 11, 30)),
    ('Tháng cũ hơn (2026-10)', DateTime(2026, 10, 1), DateTime(2026, 10, 31)),
  ];

  for (final storeCode in ['TRAM01', 'TRAM02']) {
    test('$storeCode Flutter ReportCalculator matches 100% Before vs After across 6 ranges & 3 shifts', () {
      BusinessDay.startMinutes = 240;

      final rawBills = _readJsonMap('${storeCode}_bills.json');
      final rawHistory = _readJsonMap('${storeCode}_history.json');
      final rawProducts = _readJsonMap('${storeCode}_products.json');
      final rawShifts = _readJsonMap('${storeCode}_shifts.json');

      final productsMap = _buildProductsMap(rawProducts);
      final fullParsed = ReportCalculator.mergeAndParseBills(rawBills, rawHistory);

      List<BillModel> filterRange(List<BillModel> list, DateTime from, DateTime to) {
        return list.where((b) {
          final dt = ReportDateUtils.toUtc7(BusinessDay.shiftMs(b.reportTimeMs, 240));
          return ReportDateUtils.isInRange(dt, from, to);
        }).toList();
      }

      for (final (label, from, to) in ranges) {
        final beforeBills = filterRange(fullParsed, from, to);
        final window = BillQueryWindow.forBusinessDates(from, to, businessDayStartMinutes: 240);
        final boundedBillsRaw = _extractBoundedMap(rawBills, window.fromMs, window.toMs);
        final boundedHistRaw = _extractBoundedMap(rawHistory, window.fromMs, window.toMs);
        final afterBills = filterRange(
          ReportCalculator.mergeAndParseBills(boundedBillsRaw, boundedHistRaw),
          from,
          to,
        );

        expect(afterBills.map((b) => b.id).toList()..sort(), beforeBills.map((b) => b.id).toList()..sort());

        final ovB = ReportCalculator.calculateOverviewReport(beforeBills, productsMap: productsMap);
        final ovA = ReportCalculator.calculateOverviewReport(afterBills, productsMap: productsMap);
        expect(ovA.toMap(), ovB.toMap());

        final revB = ReportCalculator.calculateRevenueByPeriod(beforeBills, PeriodType.day);
        final revA = ReportCalculator.calculateRevenueByPeriod(afterBills, PeriodType.day);
        int sumCash(List<PeriodRevenueItem> l) => l.fold(0, (s, e) => s + e.cashRevenue);
        int sumTransfer(List<PeriodRevenueItem> l) => l.fold(0, (s, e) => s + e.transferRevenue);
        int sumCard(List<PeriodRevenueItem> l) => l.fold(0, (s, e) => s + e.cardRevenue);
        expect(sumCash(revA), sumCash(revB));
        expect(sumTransfer(revA), sumTransfer(revB));
        expect(sumCard(revA), sumCard(revB));

        final campB = ReportCalculator.calculateCampaignReport(beforeBills);
        final campA = ReportCalculator.calculateCampaignReport(afterBills);
        final comboB = campB.fold<int>(0, (s, c) => s + c.comboCount);
        final comboA = campA.fold<int>(0, (s, c) => s + c.comboCount);
        expect(comboA, comboB);

        final prodB = ReportCalculator.calculateProductReport(beforeBills, productsMap: productsMap)
          ..sort((a, b) {
            final c = b.quantity.compareTo(a.quantity);
            return c != 0 ? c : a.productName.compareTo(b.productName);
          });
        final prodA = ReportCalculator.calculateProductReport(afterBills, productsMap: productsMap)
          ..sort((a, b) {
            final c = b.quantity.compareTo(a.quantity);
            return c != 0 ? c : a.productName.compareTo(b.productName);
          });
        expect(
          prodA.take(5).map((e) => '${e.productName}:${e.quantity}:${e.netRevenue}').toList(),
          prodB.take(5).map((e) => '${e.productName}:${e.quantity}:${e.netRevenue}').toList(),
        );

        final top5Str = prodA.take(5).map((e) => '${e.productName}(${e.quantity})').join(', ');
        // ignore: avoid_print
        print(
          '[FLUTTER][$storeCode][$label] paid=${ovA.paidBillsCount} cancel=${ovA.cancelledBillsCount} '
          'gross=${ovA.grossRevenue} disc=${ovA.totalDiscount} net=${ovA.netRevenue} '
          'cash=${sumCash(revA)} qr=${sumTransfer(revA)} card=${sumCard(revA)} '
          'combos=$comboA top5=[$top5Str] diff=0',
        );
      }

      // Check 3 latest closed shifts expectedCash
      final shifts = <CashShiftModel>[];
      rawShifts.forEach((id, v) {
        if (v is Map) shifts.add(CashShiftModel.fromMap(Map<dynamic, dynamic>.from(v), id));
      });
      shifts.sort((a, b) => b.openedAt.compareTo(a.openedAt));
      final sample3 = shifts.take(3).toList();
      expect(sample3.length, greaterThanOrEqualTo(3));

      final minOpen = sample3.map((s) => s.openedAt).reduce((a, b) => a < b ? a : b) - 3600000;
      final maxClose = sample3.map((s) => s.closedAt ?? s.openedAt).reduce((a, b) => a > b ? a : b) + 12 * 3600000;
      final shiftBillsRaw = _extractBoundedMap(rawBills, minOpen, maxClose);
      final shiftHistRaw = _extractBoundedMap(rawHistory, minOpen, maxClose);
      final boundedShiftParsed = ReportCalculator.mergeAndParseBills(shiftBillsRaw, shiftHistRaw);

      final auditBefore = ReportCalculator.calculateCashShiftReport(sample3, fullParsed);
      final auditAfter = ReportCalculator.calculateCashShiftReport(sample3, boundedShiftParsed);
      expect(
        auditAfter.map((e) => '${e.shiftCode}:${e.expectedCash}:${e.cashSales}').toList(),
        auditBefore.map((e) => '${e.shiftCode}:${e.expectedCash}:${e.cashSales}').toList(),
      );
      for (final s in auditAfter) {
        // ignore: avoid_print
        print(
          '[FLUTTER][$storeCode][SHIFT] code=${s.shiftCode} cashSales=${s.cashSales} '
          'initial=${s.initialCash} in=${s.cashIn} out=${s.cashOut} expectedCash=${s.expectedCash} diff=0',
        );
      }
    });
  }
}
