import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/reports/bill_report_rows.dart';
import 'package:tram_flutter/core/reports/report_hub_tables.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/core/reports/topping_split.dart';
import 'package:tram_flutter/data/models/bill_model.dart';

Map<String, dynamic> _line(int id, String name, int price, int qty, [Map<String, dynamic> extra = const {}]) =>
    {'productId': id, 'name': name, 'price': price, 'quantity': qty, ...extra};

// Cùng dữ liệu với web/test/product-report-order-discount.test.ts
final _bills = <BillModel>[
  BillModel.fromMap({
    'status': 'PAID', 'subTotal': 50000, 'totalDiscount': 5000, 'finalAmount': 45000,
    'discounts': [{'promoCode': 'G10', 'amount': 5000}],
    'items': [_line(1, 'Trà Olong Chanh', 20000, 1), _line(2, 'Trà Olong Xoài', 30000, 1)],
  }, 'b1'),
  BillModel.fromMap({
    'status': 'PAID', 'subTotal': 60000, 'totalDiscount': 15000, 'finalAmount': 45000,
    'items': [_line(2, 'Trà Olong Xoài', 30000, 2, {'lineDiscountTotal': 15000})],
  }, 'b2'),
  BillModel.fromMap({
    'status': 'PAID', 'subTotal': 30000, 'totalDiscount': 10000, 'pointsDiscount': 10000, 'finalAmount': 20000,
    'items': [_line(1, 'Trà Olong Chanh', 20000, 1), _line(3, 'Thạch dừa', 5000, 2)],
  }, 'b3'),
  BillModel.fromMap({
    'status': 'CANCELLED', 'subTotal': 99000, 'totalDiscount': 9000, 'items': [_line(1, 'Trà Olong Chanh', 99000, 1)],
  }, 'b4'),
];

void main() {
  test('Hiệu suất món: giảm giá = giảm giá món + giảm giá đơn; thuần cộng lại = sau giảm giá', () {
    final products = ReportCalculator.calculateProductReport(_bills);
    final o = ReportCalculator.calculateOverviewReport(_bills);
    expect(products.fold<int>(0, (s, p) => s + p.grossRevenue), 140000);
    expect(products.fold<int>(0, (s, p) => s + p.totalDiscount), o.totalDiscount);
    expect(products.fold<int>(0, (s, p) => s + p.netRevenue), 140000 - 30000);
    for (final p in products) {
      expect(p.totalDiscount, p.itemDiscount + p.orderDiscount);
      expect(p.netRevenue, p.grossRevenue - p.totalDiscount);
    }
    final chanh = products.firstWhere((p) => p.productName == 'Trà Olong Chanh');
    final xoai = products.firstWhere((p) => p.productName == 'Trà Olong Xoài');
    final thach = products.firstWhere((p) => p.productName == 'Thạch dừa');
    expect(chanh.orderDiscount, 2000 + 6667);
    expect(xoai.itemDiscount, 15000);
    expect(xoai.orderDiscount, 3000);
    expect(thach.orderDiscount, 3333);

    final cats = ReportCalculator.calculateCategoryReport(_bills);
    expect(cats.fold<int>(0, (s, c) => s + c.netRevenue), 110000);
    final staff = ReportCalculator.calculateStaffPerformance(_bills);
    expect(staff.orderStaff.fold<int>(0, (s, x) => s + x.netRevenue), 110000);
  });

  test('Chi tiết món theo HĐ: giảm giá (món + đơn) gồm giảm giá đơn chia về món', () {
    final rows = BillReportRows.itemRows(_bills.first);
    expect(BillReportRows.itemHeaders.length, rows.first.length);
    final iDisc = BillReportRows.itemHeaders.indexOf('Giảm giá (món + đơn)');
    final iNet = BillReportRows.itemHeaders.indexOf('Thành tiền');
    expect(rows.map((r) => HubTable.valueOf(r[iDisc])).toList(), [2000, 3000]);
    expect(rows.map((r) => HubTable.valueOf(r[iNet])).toList(), [18000, 27000]);
  });

  test('allocateOrderDiscount: không có giảm đơn thì 0, không vượt tiền món', () {
    LinePart part(int g, int d) => LinePart(isTopping: false, key: 'k', name: 'n', quantity: 1, grossRevenue: g, itemDiscount: d, costPrice: 0);
    expect(allocateOrderDiscount([part(10000, 2000)], 2000), [0]);
    expect(allocateOrderDiscount([part(10000, 0), part(5000, 0)], 999999), [10000, 5000]);
    expect(allocateOrderDiscount(const [], 5000), isEmpty);
    // Hóa đơn cũ không có totalDiscount: cộng giảm món + discounts + đổi điểm
    final legacy = BillModel.fromMap({'status': 'PAID', 'subTotal': 40000, 'discounts': [{'amount': 4000}], 'pointsDiscount': 2000,
      'items': [_line(1, 'A', 40000, 1)]}, 'x');
    expect(legacy.reportTotalDiscount, 6000);
  });
}
