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

    test('respects 10-minute grace window when closedBillId and closedAt are present', () {
      final closedAt = now - graceMs + 1000;
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        closedBillId: 'HD-261203-142000',
        closedAt: closedAt,
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
      expect(
        OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: closedAt + graceMs),
        isTrue,
      );
    });

    test('removes legacy split table without closedAt when closedBillId date is before today', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        closedBillId: 'HD-261202-213000',
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isTrue);
    });

    test('same-day legacy split table without closedAt waits for firstSeenEmptyAtMs >= graceMs', () {
      final t = TableModel(
        name: 'Bàn 01 (2)',
        zone: 'Khu A',
        isSplitTable: true,
        closedBillId: 'HD-261203-140000',
      );
      expect(OrderRepository.shouldRemoveInactiveSplitTable(t, nowMs: now), isFalse);
      expect(
        OrderRepository.shouldRemoveInactiveSplitTable(
          t,
          nowMs: now,
          firstSeenEmptyAtMs: now - graceMs + 1000,
        ),
        isFalse,
      );
      expect(
        OrderRepository.shouldRemoveInactiveSplitTable(
          t,
          nowMs: now,
          firstSeenEmptyAtMs: now - graceMs,
        ),
        isTrue,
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
