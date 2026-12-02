import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/data/models/order_item_model.dart';
import 'package:tram_flutter/data/models/table_model.dart';
import 'package:tram_flutter/data/repositories/order_repository.dart';

void main() {
  group('OrderRepository.shouldRemoveInactiveSplitTable', () {
    final now = DateTime(2026, 12, 3, 14, 30).millisecondsSinceEpoch;
    const graceMs = OrderRepository.splitTableClosedGraceMs;

    test('never removes regular non-split table', () {
      final t = TableModel(name: 'Bàn 01', zone: 'Khu A');
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
    });

    test('never removes active split table (inUse = true)', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        inUse: true,
        isSplitTable: true,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
    });

    test('never removes reserved split table (isReserved = true)', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isReserved: true,
        isSplitTable: true,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
    });

    test('never removes split table that still has items in currentOrderJson', () {
      final item = OrderItemModel(productId: 1, name: 'Trà chanh', price: 20000, quantity: 1);
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        currentOrderJson: jsonEncode([item.toMap()]),
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
    });

    test('never removes split table with active ordering lock', () {
      final t = TableModel(
        name: 'Mang về (2)',
        zone: 'Mang về',
        isSplitTable: true,
        orderingBy: 'cashier1',
        orderingAt: now - 30000,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
    });

    test('removes empty split table with expired ordering lock and no closedBillId immediately', () {
      final t = TableModel(
        name: 'Mang về (2)',
        zone: 'Mang về',
        isSplitTable: true,
        orderingBy: 'cashier1',
        orderingAt: now - TableModel.orderingLockTtlMs - 1000,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isTrue);
    });

    // Ngày kinh doanh bắt đầu 04:00 (giờ VN). now = 03/12 14:30 → ngày kinh doanh 03/12 bắt đầu 03/12 04:00.
    final bizStart = DateTime(2026, 12, 3, 4, 0).millisecondsSinceEpoch;

    test('bàn tách đã thanh toán HÔM NAY: không xóa (giữ dấu đã đóng đơn chặn ghi muộn), kể cả sau 10 phút / vài giờ', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        closedBillId: 'HD-261203-090000',
        closedAt: bizStart + 60 * 1000,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now, businessDayStartMinutes: 240), isFalse);
      expect(
        OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now, businessDayStartMinutes: 240, firstSeenEmptyAtMs: now - 6 * graceMs),
        isFalse,
      );
    });

    test('bàn tách đã thanh toán trước giờ bắt đầu ngày kinh doanh hôm nay: xóa', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        closedBillId: 'HD-261203-023000',
        closedAt: bizStart - 60 * 1000, // 03:59 — vẫn thuộc ngày kinh doanh 02/12
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now, businessDayStartMinutes: 240), isTrue);
    });

    test('dữ liệu cũ không có closedAt: mã đơn ngày trước → xóa; cùng ngày → không xóa', () {
      final old = TableModel(name: 'Bàn 01 (2)', zone: 'Khu A', isSplitTable: true, closedBillId: 'HD-261202-213000');
      expect(OrderRepository.shouldRemoveInactiveSplitTable(old, nowMs: now, businessDayStartMinutes: 240), isTrue);
      final today = TableModel(name: 'Bàn 01 (2)', zone: 'Khu A', isSplitTable: true, closedBillId: 'HD-261203-140000');
      expect(
        OrderRepository.shouldRemoveInactiveSplitTable(today, nowMs: now, businessDayStartMinutes: 240, firstSeenEmptyAtMs: now - 6 * graceMs),
        isFalse,
      );
    });
  });

  group('TableModel.closedAt persistence', () {
    test('clearTable sets closedAt when currentBillId is present and round-trips via toMap/fromMap', () {
      final before = DateTime.now().millisecondsSinceEpoch;
      final t = TableModel(
        name: 'Bàn 02 (2)',
        zone: 'Khu A',
        inUse: true,
        isSplitTable: true,
        currentBillId: 'HD-261203-100001',
        currentOrderJson: '[]',
      );
      t.clearTable();
      final after = DateTime.now().millisecondsSinceEpoch;

      expect(t.closedBillId, 'HD-261203-100001');
      expect(t.closedAt, isNotNull);
      expect(t.closedAt!, inInclusiveRange(before, after));

      final map = t.toMap();
      expect(map['closedAt'], t.closedAt);

      final decoded = TableModel.fromMap(map, 'Khu A_Bàn 02 (2)');
      expect(decoded.closedBillId, 'HD-261203-100001');
      expect(decoded.closedAt, t.closedAt);
      expect(decoded.isSplitTable, isTrue);
    });
  });
}
