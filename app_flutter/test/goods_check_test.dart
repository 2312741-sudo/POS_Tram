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
      'items': [
        for (final i in items) {'price': 10000, ...i}
      ],
    }, id);

void main() {
  final bills = [
    _bill('b1', [
      {'productId': 5, 'name': 'Trà chanh', 'quantity': 3},
      {'productId': 7, 'name': 'Trà tắc', 'quantity': 1},
    ]),
    _bill(
        'b2',
        [
          {'productId': 5, 'name': 'Trà chanh', 'quantity': 2},
        ],
        shiftId: 'S2'),
    _bill(
        'b3',
        [
          {'productId': 5, 'name': 'Trà chanh', 'quantity': 10},
        ],
        status: 'CANCELLED'),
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

  test('bộ quy đổi: Chanh 1L3 = 2 Túi chanh tươi (khớp web)', () {
    final b = [
      _bill('c1', [
        {'productId': 20, 'name': 'Chanh 1L3', 'quantity': 4},
        {'productId': 21, 'name': 'Túi chanh tươi', 'quantity': 1},
      ]),
      _bill('c2', [
        {'productId': 22, 'name': 'Trà chanh ly', 'quantity': 3},
      ]),
    ];
    final conversions = conversionsFromRaw({
      'p_20': {
        'productId': '20',
        'productName': 'Chanh 1L3',
        'components': [
          {'name': 'Túi chanh tươi', 'productId': '21', 'qty': 2},
        ],
      },
      'p_22': {
        'productId': '22',
        'productName': 'Trà chanh ly',
        'components': [
          {'name': 'Túi chanh tươi', 'productId': '21', 'qty': 0.5},
        ],
      },
      'bad': {
        'productId': '9',
        'productName': 'X',
        'components': [
          {'name': 'Y', 'qty': 0},
        ],
      },
    });
    expect(conversions.length, 2);
    final sold = soldQtyLookup(b, conversions: conversions);
    final r = evaluateGoodsCheck([
      GoodsCheckLine(productId: '21', productName: 'Túi chanh tươi', outQty: 12, returnQty: 1),
      GoodsCheckLine(productId: '20', productName: 'Chanh 1L3'),
    ], sold);
    expect([r.rows[0].soldQty, r.rows[0].usedQty, r.rows[0].diff], [10.5, 11, 0.5]);
    expect(r.rows[1].soldQty, 0);
    expect(goodsDiffLabel(r.rows[0].diff), 'Thiếu 0,5');
    expect(
      soldSourcesFor(r.rows[0].line, sold).map((x) => [x.name, x.qty, x.factor]).toList(),
      [
        ['Chanh 1L3', 4, 2],
        ['Túi chanh tươi', 1, 1],
        ['Trà chanh ly', 3, 0.5],
      ],
    );
    final r2 = evaluateGoodsCheck(
      [GoodsCheckLine(productId: '', productName: 'túi chanh tươi', outQty: 11)],
      soldQtyLookup(b.take(1),
          conversions: conversionsFromRaw([
            {
              'productName': 'Chanh 1L3',
              'components': [
                {'name': 'Túi Chanh Tươi', 'qty': 2},
              ],
            },
          ])),
    );
    expect([r2.rows.single.soldQty, r2.rows.single.diff], [9, 2]);
  });

  test('tiện ích quy đổi', () {
    expect(conversionKey('20', 'Chanh 1L3'), 'p_20');
    expect(conversionKey('', 'Chanh 1L3'), 'n_chanh 1l3');
    expect(parseGoodsFactor('0,5'), 0.5);
    expect(parseGoodsFactor('2'), 2);
    expect(parseGoodsFactor('abc'), 0);
    expect(fmtGoodsQty(10.5), '10,5');
    expect(fmtGoodsQty(3), '3');
    expect(fmtGoodsQty(1 / 3), '0,33');
  });
}
