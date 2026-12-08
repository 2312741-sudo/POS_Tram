import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/goods_check.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/models/shift_model.dart';

BillModel _bill(String id, List<Map<String, dynamic>> items, {String status = 'PAID', String shiftId = 'S1'}) =>
    BillModel.fromMap({
      'id': id,
      'billCode': id,
      'tableName': 'Bàn 1',
      'zone': 'A',
      'createdAt': 1000,
      'closedAt': 1000,
      'status': status,
      'staffUsername': 'thang',
      'finalAmount': 10000,
      'paymentMethod': 'CASH',
      'shiftId': shiftId,
      'items': [for (final i in items) {'price': 10000, ...i}],
    }, id);

void main() {
  final bills = [
    _bill('b1', [
      {'productId': 5, 'name': 'Trà chanh', 'quantity': 3},
      {'productId': 7, 'name': 'Trà tắc', 'quantity': 1},
    ]),
    _bill('b2', [
      {'productId': 5, 'name': 'Trà chanh', 'quantity': 2},
    ], shiftId: 'S2'),
    _bill('b3', [
      {'productId': 5, 'name': 'Trà chanh', 'quantity': 10},
    ], status: 'CANCELLED'),
    _bill('b4', [
      {'productId': 0, 'name': 'Bánh tráng', 'quantity': 4},
    ]),
  ];

  test('cả ngày: đã dùng = ra − về, chênh lệch = đã dùng − bán, bỏ đơn hủy (khớp web)', () {
    final r = evaluateGoodsCheck([
      GoodsCheckLine(productId: '5', productName: 'Trà chanh', outQty: 20, returnQty: 13),
      GoodsCheckLine(productId: '', productName: 'bánh  tráng', outQty: 4),
      GoodsCheckLine(productId: '7', productName: 'Trà tắc'),
    ], soldQtyLookup(bills));
    expect([r.rows[0].usedQty, r.rows[0].soldQty, r.rows[0].diff], [7, 5, 2]);
    expect([r.rows[1].usedQty, r.rows[1].soldQty, r.rows[1].diff], [4, 4, 0]);
    expect([r.rows[2].usedQty, r.rows[2].soldQty, r.rows[2].diff], [0, 1, -1]);
    expect(r.totalDiff, 1);
  });

  test('theo ca: chỉ đếm hóa đơn của ca đó', () {
    final shifts = [
      CashShiftModel.fromMap({'shiftCode': 'CA-1', 'staffUsername': 'thang', 'openedAt': 500, 'status': 'OPEN'}, 'S1'),
      CashShiftModel.fromMap({'shiftCode': 'CA-2', 'staffUsername': 'thang', 'openedAt': 500, 'status': 'OPEN'}, 'S2'),
    ];
    final r = evaluateGoodsCheck(
      [GoodsCheckLine(productId: '5', productName: 'Trà chanh', outQty: 10, returnQty: 7)],
      soldQtyLookup(bills, shiftId: 'S1', shifts: shifts),
    );
    expect(r.rows.single.soldQty, 3);
    expect(r.rows.single.diff, 0);
  });

  test('tiện ích', () {
    expect(goodsCheckId('2026-12-08', null), '2026-12-08_DAY');
    expect(goodsCheckId('2026-12-08', '-Oab.c'), '2026-12-08_-Oab_c');
    expect(parseGoodsQty('1.200'), 1200);
    expect(parseGoodsQty(''), 0);
    expect(goodsDiffLabel(0), 'Khớp');
    expect(goodsDiffLabel(3), 'Thiếu 3');
    expect(goodsDiffLabel(-2), 'Dư 2');
    final l = goodsLinesFromRaw({
      'a': {'productId': 5, 'productName': 'X', 'outQty': '3', 'returnQty': 1},
      'b': {'productName': ''},
    });
    expect(l.length, 1);
    expect([l.single.productId, l.single.outQty, l.single.returnQty], ['5', 3, 1]);
  });
}
