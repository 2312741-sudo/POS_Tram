import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/shift_scope.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/models/shift_model.dart';

BillModel _bill(String id, int amount, String method, String status) => BillModel.fromMap({
      'id': id,
      'billCode': id,
      'tableName': 'Bàn 1',
      'zone': 'A',
      'createdAt': 1000,
      'closedAt': 1000,
      'status': status,
      'staffUsername': 'thang',
      'finalAmount': amount,
      'paymentMethod': method,
      'shiftId': 'S1',
      'items': [],
    }, id);

void main() {
  final shift = CashShiftModel.fromMap({
    'shiftCode': 'CA-1',
    'staffUsername': 'thang',
    'openedAt': 500,
    'initialCash': 250000,
    'totalCashSales': 1300000, // số cộng dồn CHƯA trừ đơn hủy 90k
    'totalQrSales': 2135000,
    'status': 'OPEN',
  }, 'S1');

  test('đơn hủy không còn trong doanh số ca (tính lại từ hóa đơn như web)', () {
    final bills = [
      _bill('A', 1210000, 'CASH', 'PAID'),
      _bill('B', 90000, 'CASH', 'CANCELLED'),
      _bill('C', 2135000, 'TRANSFER_QR', 'PAID'),
    ];
    final s = shiftWithBillTotals(shift, bills);
    expect(s.totalCashSales, 1210000);
    expect(s.totalQrSales, 2135000);
    expect(s.expectedCash, 1460000);
    expect(s.totalRevenue, 3345000);
    expect(shift.totalCashSales, 1300000, reason: 'không sửa ca gốc');
  });

  test('chưa có hóa đơn nào của ca → giữ số đã lưu', () {
    expect(identical(shiftWithBillTotals(shift, const []), shift), isTrue);
  });

  test('hóa đơn của ca khác không tính', () {
    final other = BillModel.fromMap({
      'id': 'X', 'billCode': 'X', 'tableName': 'B', 'zone': 'A', 'createdAt': 1000, 'closedAt': 1000,
      'status': 'PAID', 'staffUsername': 'an', 'finalAmount': 50000, 'paymentMethod': 'CASH', 'shiftId': 'S2', 'items': [],
    }, 'X');
    expect(identical(shiftWithBillTotals(shift, [other]), shift), isTrue);
  });
}
