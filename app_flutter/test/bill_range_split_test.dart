import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/data/repositories/report_repository.dart';

void main() {
  test('chia khoảng đọc hóa đơn tại mốc 03/12/2026 (khớp web splitRangeAtSingleNode)', () {
    final c = ReportRepository.singleNodeFromMs;
    expect(c, DateTime.utc(2026, 12, 2, 17).millisecondsSinceEpoch);
    var p = ReportRepository.splitRangeAtSingleNode(c - 10, c - 1);
    expect([p.full, p.single], [
      [c - 10, c - 1],
      null
    ]);
    p = ReportRepository.splitRangeAtSingleNode(c, c + 10);
    expect([p.full, p.single], [
      null,
      [c, c + 10]
    ]);
    p = ReportRepository.splitRangeAtSingleNode(c - 10, c + 10);
    expect([p.full, p.single], [
      [c - 10, c - 1],
      [c, c + 10]
    ]);
  });
}
