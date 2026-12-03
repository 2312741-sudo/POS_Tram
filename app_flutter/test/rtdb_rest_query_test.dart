import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/data/repositories/rtdb_rest_query.dart';

void main() {
  test('URL truy vấn theo khoảng số', () {
    final u = buildRtdbRestQueryUri('stores/TRAM01/bills',
        orderBy: 'createdAt', startAt: 1793480400000, endAt: 1796072399999.0, authToken: 'tok');
    expect(u.host, 'tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app');
    expect(u.path, '/stores/TRAM01/bills.json');
    expect(u.queryParameters['orderBy'], '"createdAt"');
    expect(u.queryParameters['startAt'], '1793480400000');
    expect(u.queryParameters['endAt'], '1796072399999');
    expect(u.queryParameters['auth'], 'tok');
  });

  test('URL bản ghi cũ: startAt chuỗi rỗng, endAt 0, bỏ / đầu', () {
    final a = buildRtdbRestQueryUri('/stores/TRAM01/history', orderBy: 'timestamp', startAt: '');
    expect(a.path, '/stores/TRAM01/history.json');
    expect(a.queryParameters['startAt'], '""');
    expect(a.queryParameters.containsKey('endAt'), isFalse);
    expect(a.queryParameters.containsKey('auth'), isFalse);
    final b = buildRtdbRestQueryUri('stores/TRAM01/history', orderBy: 'timestamp', endAt: 0);
    expect(b.queryParameters['endAt'], '0');
    expect(b.toString(), contains('orderBy=%22timestamp%22'));
  });
}
