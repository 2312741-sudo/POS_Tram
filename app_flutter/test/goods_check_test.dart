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
    expect(r.mismatchCount, 2);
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

  test('bộ quy đổi: Chanh 1L3 = 2 phần Túi chanh tươi, món gộp vẫn tính chính nó (khớp web)', () {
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
      GoodsCheckLine(productId: '20', productName: 'Chanh 1L3', outQty: 4),
    ], sold);
    expect([r.rows[0].soldQty, r.rows[0].usedQty, r.rows[0].diff], [10.5, 11, 0.5]);
    expect([r.rows[1].soldQty, r.rows[1].diff], [4, 0]);
    expect(goodsDiffLabel(r.rows[0].diff), 'Thiếu 0,5');
    expect(soldSourcesFor(r.rows[0].line, sold).map((x) => x.label).toList(), [
      '4 Chanh 1L3 × 2 phần',
      '1 Túi chanh tươi',
      '3 Trà chanh ly × 0,5 phần',
    ]);
    expect(soldSourcesFor(r.rows[1].line, sold), isEmpty);
  });

  test('topping có sẵn chọn theo món: gram riêng, trống = mặc định, bộ quy đổi không tính trùng (khớp web)', () {
    final items = goodsItemsFromRaw({
      'a': {
        'name': 'Thạch chanh',
        'unit': 'g',
        'portionQty': 40,
        'portionUnit': 'g',
        'inDrinkQty': 32,
        'inDrinkProducts': [
          {'productId': '50', 'name': 'Trà chanh'},
          {'productId': '51', 'name': 'Trà chanh dây', 'qty': 25},
          {'productId': '52', 'name': 'Trà tắc'},
        ],
      },
    });
    expect(goodsItemLabel(items.first), '1 phần = 40 g · có sẵn trong trà = 32 g · có sẵn trong 3 món · ra / về theo g');
    expect((items.first.toMap()['inDrinkProducts'] as List).length, 3);
    final conversions = conversionsFromRaw([
      {
        'productId': '52',
        'productName': 'Trà tắc',
        'components': [
          {'name': 'Thạch chanh', 'qty': 10, 'unit': 'g'},
        ],
      },
    ]);
    final b = [
      _bill('d1', [
        {'productId': 50, 'name': 'Trà chanh', 'quantity': 3},
        {
          'productId': 51,
          'name': 'Trà chanh dây',
          'quantity': 2,
          'selectedToppings': ['Thạch chanh'],
        },
        {'productId': 52, 'name': 'Trà tắc', 'quantity': 1},
      ]),
    ];
    final sold = soldQtyLookup(b, conversions: conversions, items: items);
    final r = evaluateGoodsCheck([GoodsCheckLine(productId: '', productName: 'Thạch chanh', outQty: 300)], sold);
    expect(r.rows.first.soldQty, closeTo(236, 1e-9));
    expect(soldSourcesFor(r.rows.first.line, sold).map((x) => x.label).toList(), [
      '3 Trà chanh × 32 g có sẵn',
      '2 Trà chanh dây × 25 g có sẵn',
      '1 Trà tắc × 10 g',
      '2 phần topping × 40 g',
    ]);
  });

  test('bộ quy đổi ghi mã khóa, hóa đơn ghi mã số: bán lẻ + quy đổi dồn về cùng món (khớp web)', () {
    final conversions = conversionsFromRaw([
      {
        'productId': '-P3oRJ',
        'productName': 'Trà olong - Chanh 1,3L',
        'components': [
          {'name': 'Trà Olong - Chanh tươi', 'productId': 'Trà Olong - Chanh tươi', 'qty': 2},
        ],
      },
    ]);
    final b = [
      _bill('k1', [
        {'productId': 1, 'name': 'Trà Olong - Chanh tươi', 'quantity': 7},
        {'productId': 25, 'name': 'Trà olong - Chanh 1,3L', 'quantity': 5},
      ]),
    ];
    final sold = soldQtyLookup(b, conversions: conversions);
    final r = evaluateGoodsCheck([
      GoodsCheckLine(productId: '1', productName: 'Trà Olong - Chanh tươi'),
      GoodsCheckLine(productId: 'Trà Olong - Chanh tươi', productName: 'Trà Olong - Chanh tươi'),
    ], sold);
    expect(r.rows[0].soldQty, 17);
    expect(r.rows[1].soldQty, 17);
  });

  test('định lượng mặc định topping có sẵn trong trà: 20 g thay vì 35 g (khớp web)', () {
    final items = goodsItemsFromRaw({
      'a': {'name': 'Trân châu', 'unit': 'kg', 'portionQty': 35, 'portionUnit': 'g', 'inDrinkQty': 20},
    });
    expect(goodsItemLabel(items.first), '1 phần = 35 g · có sẵn trong trà = 20 g · ra / về theo kg');
    expect(items.first.toMap()['inDrinkQty'], 20);
    final conversions = conversionsFromRaw([
      {
        'productId': '31',
        'productName': 'Trà đặc biệt',
        'components': [
          {'name': 'Trân châu', 'qty': 1},
        ],
      },
    ]);
    final b = [
      _bill('t1', [
        {
          'productId': 31,
          'name': 'Trà đặc biệt',
          'quantity': 4,
          'selectedToppings': ['Trân châu'],
        },
      ]),
    ];
    final sold = soldQtyLookup(b, conversions: conversions, items: items);
    final r = evaluateGoodsCheck([GoodsCheckLine(productId: '', productName: 'Trân châu', outQty: 0.3, returnQty: 0)], sold);
    expect(r.rows.first.soldQty, closeTo(0.22, 1e-9));
    expect(soldSourcesFor(r.rows.first.line, sold).map((x) => x.label).toList(),
        ['4 Trà đặc biệt × 1 phần × 20 g', '4 phần topping × 35 g']);
  });

  test('định lượng topping: ra / về theo kg, 1 phần = 35 g; topping chọn thêm + có sẵn trong trà (khớp web)', () {
    final items = goodsItemsFromRaw({
      'a': {'name': 'Trân châu', 'unit': 'kg', 'portionQty': 35, 'portionUnit': 'g'},
      'b': {'name': 'Túi chanh tươi', 'unit': 'túi'},
    });
    final conversions = conversionsFromRaw([
      {
        'productId': '30',
        'productName': 'Trà sữa',
        'components': [
          {'name': 'Trân châu', 'qty': 20, 'unit': 'g'},
        ],
      },
      {
        'productId': '31',
        'productName': 'Trà đặc biệt',
        'components': [
          {'name': 'Trân châu', 'qty': 1},
        ],
      },
    ]);
    final b = [
      _bill('t1', [
        {
          'productId': 30,
          'name': 'Trà sữa',
          'quantity': 10,
          'selectedToppings': ['Trân châu'],
        },
        {
          'productId': 31,
          'name': 'Trà đặc biệt',
          'quantity': 2,
          'selectedToppings': [
            {'name': 'Trân châu'},
            {'name': 'Trân châu'},
          ],
        },
        {'productId': 32, 'name': 'Trà chanh', 'quantity': 3},
      ]),
      _bill(
          't2',
          [
            {'productId': 30, 'name': 'Trà sữa', 'quantity': 5},
          ],
          status: 'CANCELLED'),
    ];
    final sold = soldQtyLookup(b, conversions: conversions, items: items);
    final line = GoodsCheckLine(productId: '', productName: 'Trân châu', outQty: 1, returnQty: 0.2);
    final r = evaluateGoodsCheck([line], sold);
    final row = r.rows.single;
    expect([row.unit, row.usedQty, row.soldQty, row.diff], ['kg', 0.8, 0.76, 0.04]);
    expect(goodsDiffLabel(row.diff, row.unit), 'Thiếu 0,04 kg');
    expect(soldSourcesFor(line, sold).map((x) => x.label).toList(), [
      '10 Trà sữa × 20 g',
      '2 Trà đặc biệt × 1 phần × 35 g',
      '14 phần topping × 35 g',
    ]);
    final g = evaluateGoodsCheck(
      [GoodsCheckLine(productId: '', productName: 'Trân châu', unit: 'g', outQty: 800)],
      SoldLookup(sold.byId, sold.byName, sold.sourcesById, sold.sourcesByName, const {}),
    );
    expect(g.rows.single.soldQty, 760);
  });

  test('topping trùng món bán có mã: dòng có mã vẫn cộng phần topping', () {
    final items = goodsItemsFromRaw([
      {'name': 'Trân châu', 'unit': 'phần'},
    ]);
    final b = [
      _bill('x1', [
        {'productId': 40, 'name': 'Trân châu', 'quantity': 2},
        {
          'productId': 30,
          'name': 'Trà sữa',
          'quantity': 3,
          'selectedToppings': ['Trân châu'],
        },
      ]),
    ];
    final r = evaluateGoodsCheck(
      [GoodsCheckLine(productId: '40', productName: 'Trân châu', outQty: 5)],
      soldQtyLookup(b, items: items),
    );
    expect([r.rows.single.soldQty, r.rows.single.diff, r.mismatchCount], [5, 0, 0]);
  });

  test('ô nhập có phép tính (khớp web)', () {
    expect(evalGoodsQtyExpr('2,5+1,2'), 3.7);
    expect(evalGoodsQtyExpr('3x0,5'), 1.5);
    expect(evalGoodsQtyExpr('3 × 2'), 6);
    expect(evalGoodsQtyExpr('10-2*3'), 4);
    expect(evalGoodsQtyExpr('(1+2):3'), 1);
    expect(evalGoodsQtyExpr('1.200+300'), 1500);
    expect(evalGoodsQtyExpr('1/3'), 0.333);
    expect(evalGoodsQtyExpr('-2+5'), 3);
    expect(evalGoodsQtyExpr('12'), 12);
    expect(evalGoodsQtyExpr(''), 0);
    expect(evalGoodsQtyExpr('2+'), isNull);
    expect(evalGoodsQtyExpr('5/0'), isNull);
    expect(evalGoodsQtyExpr('(1+2'), isNull);
    expect(evalGoodsQtyExpr('2a'), isNull);
    expect(evalGoodsQtyExpr('1 200 + 3'), 1203);
    expect(isGoodsQtyExpr('2+1'), isTrue);
    expect(isGoodsQtyExpr('2,5'), isFalse);
    expect(parseGoodsQtyInput('1-3'), 0);
    expect(parseGoodsQtyInput('2+'), 0);
    expect(parseGoodsQtyInput('4x2,5'), 10);
    expect(parseGoodsFactor('35/2'), 17.5);
  });

  test('tiện ích', () {
    expect(goodsCheckId('2026-12-08', null), '2026-12-08_DAY');
    expect(goodsCheckId('2026-12-08', '-Oab.c'), '2026-12-08_-Oab_c');
    expect(parseGoodsQty('1.200'), 1200);
    expect(parseGoodsQty('2,5'), 2.5);
    expect(parseGoodsQty('0.035'), 0.035);
    expect(parseGoodsQty('1.5'), 1.5);
    expect(parseGoodsQty(''), 0);
    expect(parseGoodsQty('abc'), 0);
    expect(goodsDiffLabel(0), 'Khớp');
    expect(goodsDiffLabel(3), 'Thiếu 3');
    expect(goodsDiffLabel(-2, 'túi'), 'Dư 2 túi');
    expect(goodsCheckSummaryLabel(0), 'Khớp');
    expect(goodsCheckSummaryLabel(2), '2 món lệch');
    expect(goodsCheckSummaryLabel(null, -1), 'Dư 1');
    expect(fmtGoodsQty(10.5), '10,5');
    expect(fmtGoodsQty(3), '3');
    expect(fmtGoodsQty(1 / 3), '0,333');
    expect(goodsUnitInfo('kg'), (cat: GoodsUnitCat.mass, factor: 1000.0));
    expect(goodsUnitInfo('Túi').cat, GoodsUnitCat.count);
    expect(conversionKey('20', 'Chanh 1L3'), 'p_20');
    expect(conversionKey('', 'Chanh 1L3'), 'n_chanh 1l3');
    expect(goodsItemKey('Trân Châu'), 'n_trân châu');
    expect(goodsItemLabel(const GoodsItem(name: 'Trân châu', unit: 'kg', portionQty: 35, portionUnit: 'g')),
        '1 phần = 35 g · ra / về theo kg');
    expect(parseGoodsFactor('0,5'), 0.5);
    final l = goodsLinesFromRaw({
      'a': {'productId': 5, 'productName': 'X', 'outQty': '3', 'returnQty': 1.5, 'unit': 'kg'},
      'b': {'productName': ''},
    });
    expect(l.length, 1);
    expect([l.single.productId, l.single.outQty, l.single.returnQty, l.single.unit], ['5', 3, 1.5, 'kg']);
    expect(l.single.toMap(), {'productId': '5', 'productName': 'X', 'unit': 'kg', 'outQty': 3, 'returnQty': 1.5});
  });
}
