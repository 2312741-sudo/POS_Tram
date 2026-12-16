// Đối chiếu chéo: MỌI báo cáo + file Excel của app ra cùng con số, và khớp web từng đồng.
//   Tổng doanh thu − Tổng giảm giá (món + đơn + điểm) = Doanh thu thuần; Doanh thu thuần + VAT = Thực thu.
// Bộ dữ liệu = docs/report_golden.json + docs/report_consistency_cases.json (dùng chung với
// web/test/report-consistency.test.ts): giảm % đơn, voucher, đổi điểm, KM mua X tặng Y, topping, trả hỗn hợp,
// hóa đơn cũ thiếu totalDiscount/subTotal, hóa đơn tách cũ lưu OPEN, đơn hủy chưa thanh toán, bill trùng id.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/reports/bill_report_rows.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/core/reports/report_hub_tables.dart';
import 'package:tram_flutter/core/reports/report_models.dart';
import 'package:tram_flutter/core/reports/topping_split.dart';
import 'package:tram_flutter/core/reports/vnd_cell.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/models/product_model.dart';

Map<String, dynamic> _json(String name) {
  var f = File('../docs/$name');
  if (!f.existsSync()) f = File('docs/$name');
  return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final golden = _json('report_golden.json');
  final cases = _json('report_consistency_cases.json');
  final productsMap = <int, ProductModel>{
    for (final p in golden['catalogue']['products'] as List)
      (p['productId'] as num).toInt(): ProductModel(
        id: (p['productId'] as num).toInt(),
        code: p['code']?.toString() ?? '',
        name: p['name']?.toString() ?? '',
        price: (p['price'] as num).toInt(),
        costPrice: (p['costPrice'] as num?)?.toInt(),
        category: p['category']?.toString() ?? 'Khác',
        unit: p['unit']?.toString() ?? 'Ly',
      ),
  };
  BillModel parse(dynamic m) => BillModel.fromMap(m as Map<String, dynamic>, m['id'].toString());
  final goldenBills = (golden['bills'] as List);
  final bills = <BillModel>[
    ...goldenBills.map(parse),
    ...(cases['extraBills'] as List).map(parse),
    parse(goldenBills[1]), // trùng id
  ];

  final o = ReportCalculator.calculateOverviewReport(bills, productsMap: productsMap);
  final net = o.afterDiscount;
  final paid = ReportCalculator.deduplicateBills(bills).where((b) => b.status == 'PAID').toList();
  int sum<T>(Iterable<T> l, int Function(T) f) => l.fold<int>(0, (s, x) => s + f(x));

  test('Khớp số liệu chuẩn dùng chung với web', () {
    final exp = cases['expected']['overview'] as Map<String, dynamic>;
    final got = {
      'paidBillsCount': o.paidBillsCount,
      'grossRevenue': o.grossRevenue,
      'itemDiscounts': o.itemDiscounts,
      'billDiscounts': o.billDiscounts,
      'pointsDiscounts': o.pointsDiscounts,
      'totalDiscount': o.totalDiscount,
      'afterDiscount': o.afterDiscount,
      'vatTotal': o.vatTotal,
      'netRevenue': o.netRevenue,
    };
    for (final e in exp.entries) {
      expect(got[e.key], e.value, reason: e.key);
    }
    final pay = ReportCalculator.calculatePaymentMethodsReport(bills);
    for (final e in (cases['expected']['paymentMethods'] as Map<String, dynamic>).entries) {
      final p = pay[e.key]!;
      final m = e.value as Map<String, dynamic>;
      expect(p.billCount, m['billCount'], reason: '${e.key}.billCount');
      expect(p.grossRevenue, m['grossRevenue'], reason: '${e.key}.grossRevenue');
      expect(p.totalDiscount, m['totalDiscount'], reason: '${e.key}.totalDiscount');
      expect(p.vatAmount, m['vatAmount'], reason: '${e.key}.vatAmount');
      expect(p.finalAmount, m['finalAmount'], reason: '${e.key}.finalAmount');
    }
  });

  test('Tổng quan: thành phần giảm giá cộng lại = tổng; thuần = tổng doanh thu − tổng giảm', () {
    expect(o.itemDiscounts + o.billDiscounts + o.pointsDiscounts, o.totalDiscount);
    expect(o.afterDiscount, o.grossRevenue - o.totalDiscount);
    expect(o.netRevenue, sum(paid, (b) => b.finalAmount));
    expect(o.grossProfit, o.afterDiscount - o.totalCostPrice);
  });

  test('Hàng hóa / Nhóm hàng / Lợi nhuận / Nhân viên order: doanh thu thuần các món = Doanh thu thuần', () {
    final products = ReportCalculator.calculateProductReport(bills, productsMap: productsMap);
    expect(sum(products, (p) => p.grossRevenue), o.grossRevenue);
    expect(sum(products, (p) => p.totalDiscount), o.totalDiscount);
    expect(sum(products, (p) => p.netRevenue), net);
    final cats = ReportCalculator.calculateCategoryReport(bills, productsMap: productsMap);
    expect(sum(cats, (c) => c.netRevenue), net);
    expect(sum(cats, (c) => c.totalDiscount), o.totalDiscount);
    final gp = ReportCalculator.calculateGrossProfitReport(bills, productsMap: productsMap);
    expect(gp.totalRevenue, net);
    final staff = ReportCalculator.calculateStaffPerformance(bills);
    expect(sum(staff.orderStaff, (s) => s.netRevenue), net);
    expect(sum(staff.cashierStaff, (s) => s.netRevenue), o.netRevenue);
  });

  test('Theo kỳ / khung giờ / thanh toán / cuối ngày cộng lại = tổng quan', () {
    final period = ReportCalculator.calculateRevenueByPeriod(bills, PeriodType.day);
    expect(sum(period, (p) => p.grossRevenue - p.totalDiscount), net);
    expect(sum(period, (p) => p.vatAmount), o.vatTotal);
    expect(sum(period, (p) => p.netRevenue), o.netRevenue);
    expect(sum(period, (p) => p.cashRevenue + p.transferRevenue + p.cardRevenue), o.netRevenue);
    final hourly = ReportCalculator.calculateHourlyReport(bills);
    expect(sum(hourly, (h) => h.grossRevenue - h.totalDiscount), net);
    expect(sum(hourly, (h) => h.netRevenue), o.netRevenue);
    final pay = ReportCalculator.calculatePaymentMethodsReport(bills).values;
    expect(sum(pay, (p) => p.grossRevenue - p.totalDiscount), net);
    expect(sum(pay, (p) => p.finalAmount), o.netRevenue);
    final z = ReportCalculator.generateEndOfDayZReport(bills: bills, shifts: const [], productsMap: productsMap);
    expect(z.tab1TongHop.afterDiscount, net);
    expect(z.tab1TongHop.itemDiscounts + z.tab1TongHop.billDiscounts, z.tab1TongHop.totalDiscount);
    expect(z.tab2ThuChi.totalRevenue, o.netRevenue);
    expect(sum(z.tab3HangHoa.products, (p) => p.netRevenue), net);
    expect(sum(z.tab4PhongBan.zones, (x) => x.netRevenue), o.netRevenue);
  });

  test('Mỗi hóa đơn: giảm giá chia về món = tổng giảm giá hóa đơn', () {
    for (final b in paid) {
      final parts = splitBillLines(b.items, b.reportTotalDiscount,
              (i) => splitLineParts(i, mainKey: i.name, mainUnitCost: 0))
          .expand((l) => l.parts);
      expect(sum(parts, (p) => p.discount), b.reportTotalDiscount, reason: b.id);
      expect(sum(parts, (p) => p.netRevenue), b.reportNetSale, reason: b.id);
    }
  });

  group('Trung tâm báo cáo (màn hình + Excel): dòng TỔNG = tổng các dòng = tổng quan', () {
    HubTable t(String code, {String status = 'ALL'}) => ReportHubTables.build(code, bills, productsMap: productsMap, billStatus: status);
    void check(String code, String header, int want, {bool rowsToo = true, String status = 'ALL'}) {
      final tb = t(code, status: status);
      final i = tb.col(header);
      expect(i, greaterThanOrEqualTo(0), reason: '$code thiếu cột $header');
      expect(HubTable.valueOf(tb.total![i]), want, reason: '$code / $header (dòng tổng)');
      if (rowsToo) expect(sum(tb.rows, (r) => HubTable.valueOf(r[i])), want, reason: '$code / $header (cộng dòng)');
    }

    test('Tổng quan', () {
      final rows = t('BC_TONGHOP').rows;
      int v(String prefix) => HubTable.valueOf(rows.firstWhere((r) => r[0].toString().startsWith(prefix))[1]);
      expect(v('Tổng doanh thu'), o.grossRevenue);
      expect(v('Tổng giảm giá'), o.totalDiscount);
      expect(v('Doanh thu thuần'), net);
      expect(v('Thực thu ('), o.netRevenue);
    });
    test('Doanh thu theo kỳ', () {
      check('BC_DOANHTHU_KY', 'Doanh thu thuần', net);
      check('BC_DOANHTHU_KY', 'Thực thu', o.netRevenue);
      check('BC_DOANHTHU_KY', 'Giảm giá', o.totalDiscount);
    });
    test('Nhóm hàng & Hàng hóa (trước đây dòng tổng chỉ lấy giảm giá món)', () {
      check('BC_NHOMHANG', 'Giảm giá (món + đơn)', o.totalDiscount);
      check('BC_NHOMHANG', 'Doanh thu thuần', net);
      check('BC_HANGHOA', 'Giảm giá (món + đơn)', o.totalDiscount);
      check('BC_HANGHOA', 'Doanh thu thuần', net);
    });
    test('Khung giờ & Thanh toán', () {
      check('BC_KHUNGGIO', 'Doanh thu thuần', net);
      check('BC_KHUNGGIO', 'Thực thu', o.netRevenue);
      check('BC_PTTT', 'Doanh thu thuần', net);
      check('BC_PTTT', 'Thực thu', o.netRevenue);
    });
    test('Lợi nhuận gộp', () => check('BC_LOINHUAN', 'Doanh thu thuần', net));
    test('Danh sách hóa đơn & chi tiết món (hóa đơn hoàn thành)', () {
      check('BC_HOADON', 'Doanh thu thuần', net, status: 'PAID');
      check('BC_HOADON', 'Thực thu', o.netRevenue, status: 'PAID');
      check('BC_CHITIET_MON', 'Thành tiền', net, status: 'PAID');
      check('BC_CHITIET_MON', 'Giảm giá (món + đơn)', o.totalDiscount, status: 'PAID');
      check('BC_CHITIET_MON', 'Thành tiền trước giảm', o.grossRevenue, status: 'PAID');
      // Lọc "Tất cả": dòng tổng vẫn chỉ cộng hóa đơn hoàn thành
      final all = t('BC_HOADON');
      expect(HubTable.valueOf(all.total![all.col('Doanh thu thuần')]), net);
    });
    test('Cuối ngày', () {
      final rows = t('BC_CUOINGAY_Z').rows;
      int v(String prefix) => HubTable.valueOf(rows.firstWhere((r) => r[0].toString().startsWith(prefix))[1]);
      expect(v('Doanh thu thuần'), net);
      expect(v('Thực thu'), o.netRevenue);
      expect(v('Tiền mặt') + v('Chuyển khoản') + v('Thẻ'), o.netRevenue);
    });
  });

  test('File Excel lịch sử hóa đơn & Báo cáo cuối ngày', () {
    final total = BillReportRows.historyTotalRow(bills);
    int col(String h) => HubTable.valueOf(total[BillReportRows.historyHeaders.indexOf(h)]);
    expect(col('Tổng doanh thu'), o.grossRevenue);
    expect(col('Giảm giá món') + col('Giảm giá đơn / voucher') + col('Giảm giá đổi điểm'), o.totalDiscount);
    expect(col('Tổng giảm giá'), o.totalDiscount);
    expect(col('Doanh thu thuần'), net);
    expect(col('Thực thu'), o.netRevenue);

    final z = ReportCalculator.generateEndOfDayZReport(bills: bills, shifts: const [], productsMap: productsMap);
    final rows = ReportHubTables.endOfDayExportRows(z);
    int v(String prefix) => HubTable.valueOf(rows.firstWhere((r) => r[0].toString().startsWith(prefix))[1]);
    expect(v('Doanh thu thuần'), net);
    expect(v('Thực thu ('), o.netRevenue);
    expect(v('Tổng thực thu (TM'), o.netRevenue);
  });

  group('Excel: ô bằng 0 là SỐ 0, không phải dấu gạch', () {
    test('numericSafeRows (khớp web)', () {
      final r = numericSafeRows(4, [
        ['A', 1, '—', 'x'],
        ['B', '-', const Vnd(2), '—'],
      ], ['TỔNG', 1, '—', '—']);
      expect(r.rows, [
        ['A', 1, 0, 'x'],
        ['B', 0, const Vnd(2), '—'],
      ]);
      expect(r.totalRow, ['TỔNG', 1, '', '—']);
    });
    test('Bảng khuyến mãi / chương trình / nhân viên / tỷ suất: cột số không có gạch hay chữ', () {
      for (final code in ['BC_KHUYENMAI', 'BC_CTKM', 'BC_NHANVIEN', 'BC_HANGHOA', 'BC_LOINHUAN', 'BC_CHITIET_MON', 'BC_HOADON', 'BC_DOANHTHU_KY']) {
        final tb = ReportHubTables.build(code, bills, productsMap: productsMap);
        for (final row in [...tb.rows, if (tb.total != null) tb.total!]) {
          for (final c in row) {
            expect(c == '-' || c == '—' || (c is String && (c.endsWith('%') || c.endsWith(' combo'))), isFalse,
                reason: '$code: ô "$c"');
          }
        }
      }
    });
  });
}
