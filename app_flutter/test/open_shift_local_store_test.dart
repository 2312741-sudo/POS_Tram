import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tram_flutter/core/widgets/product_image_view.dart';
import 'package:tram_flutter/data/models/shift_model.dart';
import 'package:tram_flutter/data/repositories/open_shift_local_store.dart';

CashShiftModel _shift({String id = 's1', String store = 'TRAM01', String status = 'OPEN', int? closedAt}) {
  return CashShiftModel.fromMap({
    'storeCode': store,
    'staffUid': 'u1',
    'status': status,
    'openedAt': 1765000000000,
    if (closedAt != null) 'closedAt': closedAt,
  }, id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('nhớ ca đang mở và đọc lại sau khi app mở lại', () async {
    SharedPreferences.setMockInitialValues({});
    final a = OpenShiftLocalStore();
    await a.load();
    a.save(_shift(), 'u1');
    await Future<void>.delayed(Duration.zero);

    final b = OpenShiftLocalStore(); // giống app bị tắt rồi mở lại
    await b.load();
    expect(b.shiftFor(uid: 'u1', storeCode: 'TRAM01')?.id, 's1');
    expect(b.shiftFor(uid: 'u2', storeCode: 'TRAM01'), isNull, reason: 'không trả ca của người khác');
    expect(b.shiftFor(uid: 'u1', storeCode: 'TRAM02'), isNull, reason: 'không trả ca của cửa hàng khác');
  });

  test('chốt ca → xóa bản nhớ', () async {
    SharedPreferences.setMockInitialValues({});
    final a = OpenShiftLocalStore();
    await a.load();
    a.save(_shift(), 'u1');
    a.clear(shiftId: 'other');
    expect(a.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNotNull);
    a.clear(shiftId: 's1');
    expect(a.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNull);
    await Future<void>.delayed(Duration.zero);
    final b = OpenShiftLocalStore();
    await b.load();
    expect(b.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNull);
  });

  test('clear theo cửa hàng chỉ xóa ca của cửa hàng đó', () async {
    SharedPreferences.setMockInitialValues({});
    final a = OpenShiftLocalStore();
    await a.load();
    a.save(_shift(), 'u1');
    a.clear(storeCode: 'TRAM02');
    expect(a.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNotNull);
    a.clear(storeCode: 'TRAM01');
    expect(a.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNull);
  });

  test('bỏ qua bản lưu hỏng hoặc ca đã đóng', () async {
    SharedPreferences.setMockInitialValues({OpenShiftLocalStore.prefsKey: '{hỏng'});
    final a = OpenShiftLocalStore();
    await a.load();
    expect(a.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNull);

    SharedPreferences.setMockInitialValues({
      OpenShiftLocalStore.prefsKey: jsonEncode({'uid': 'u1', 'id': 's1', 'shift': _shift(status: 'CLOSED', closedAt: 1).toMap()}),
    });
    final b = OpenShiftLocalStore();
    await b.load();
    expect(b.shiftFor(uid: 'u1', storeCode: 'TRAM01'), isNull);
  });

  test('ảnh món giải mã theo kích thước hiển thị', () {
    expect(ProductImageView.decodeWidthFor(58, 3), 174);
    expect(ProductImageView.decodeWidthFor(100, 2), 200);
    expect(ProductImageView.decodeWidthFor(60, 5), 180);
    expect(ProductImageView.decodeWidthFor(null, 3), isNull);
    expect(ProductImageView.decodeWidthFor(double.infinity, 3), isNull);
  });
}
