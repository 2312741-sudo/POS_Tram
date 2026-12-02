import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/kitchen_sla.dart';
import 'package:tram_flutter/core/utils/base64_image_cache.dart';
import 'package:tram_flutter/data/models/kitchen_order_model.dart';
import 'package:tram_flutter/data/models/order_item_model.dart';
import 'package:tram_flutter/data/models/product_model.dart';
import 'package:tram_flutter/data/repositories/order_repository.dart';

void main() {
  group('OrderRepository.buildKitchenItemsPayload', () {
    test('maps kitchenGroup by product id and falls back to name when id == 0', () {
      final products = [
        ProductModel(id: 10, name: 'Trà Sữa Truyền Thống', price: 30000, unit: 'Ly', category: 'Trà sữa'),
        ProductModel(id: 0, name: 'Bánh Croissant Bơ', price: 25000, unit: 'Cái', category: 'Bánh ngọt'),
      ];
      final unsent = [
        OrderItemModel(productId: 10, name: 'Trà Sữa Truyền Thống', price: 30000, quantity: 2),
        OrderItemModel(productId: 0, name: '  bánh croissant bơ ', price: 25000, quantity: 1),
        OrderItemModel(productId: 999, name: 'Món lạ', price: 15000, quantity: 1),
      ];

      final payload = OrderRepository.buildKitchenItemsPayload(unsent, products);

      expect(payload, hasLength(3));
      expect(payload[0]['kitchenGroup'], kKitchenGroupDrink);
      expect(payload[1]['kitchenGroup'], kKitchenGroupFood);
      expect(payload[2].containsKey('kitchenGroup'), isFalse);
    });

    test('handles empty products list cleanly without throwing', () {
      final unsent = [
        OrderItemModel(productId: 1, name: 'Cà phê đen', price: 20000, quantity: 1),
      ];
      final payload = OrderRepository.buildKitchenItemsPayload(unsent, const []);
      expect(payload, hasLength(1));
      expect(payload.first['name'], 'Cà phê đen');
      expect(payload.first.containsKey('kitchenGroup'), isFalse);
    });
  });

  group('Base64ImageCache', () {
    setUp(Base64ImageCache.clear);
    tearDown(Base64ImageCache.clear);

    // PNG 1x1 tối giản hợp lệ
    const pngBase64A =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    const pngBase64B =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

    test('returns identical Uint8List instance on cache hit and supports data URL prefix', () {
      final a1 = Base64ImageCache.decode('p1', pngBase64A);
      final a2 = Base64ImageCache.decode('p1', pngBase64A);
      final withPrefix = Base64ImageCache.decode('p1_prefixed', 'data:image/png;base64,$pngBase64A');

      expect(a1, isNotNull);
      expect(identical(a1, a2), isTrue);
      expect(withPrefix, orderedEquals(a1!));
      expect(Base64ImageCache.length, 2);
    });

    test('invalidates automatically when payload changes for the same itemKey', () {
      final first = Base64ImageCache.decode('p1', pngBase64A);
      final second = Base64ImageCache.decode('p1', pngBase64B);

      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(identical(first, second), isFalse);
      expect(second, isNot(orderedEquals(first!)));
    });

    test('returns null on empty or corrupt base64 without caching', () {
      expect(Base64ImageCache.decode('empty', '   '), isNull);
      expect(Base64ImageCache.decode('bad', '%%%not-valid-base64%%%'), isNull);
      expect(Base64ImageCache.length, 0);
    });

    test('enforces maxEntries LRU eviction and clear() resets length', () {
      for (int i = 0; i < Base64ImageCache.maxEntries + 15; i++) {
        final raw = base64Encode(Uint8List.fromList([i & 0xff, (i >> 8) & 0xff, 42]));
        final bytes = Base64ImageCache.decode('item_$i', raw);
        expect(bytes, isNotNull);
      }
      expect(Base64ImageCache.length, Base64ImageCache.maxEntries);

      Base64ImageCache.clear();
      expect(Base64ImageCache.length, 0);
    });
  });

  group('KitchenOrderModel cached json getters', () {
    test('parses items, itemGroups, cancelledQtys, hasCancellation, isFullyCancelled, groupsPresent accurately', () {
      final rawItems = [
        {
          'productId': 1,
          'name': 'Trà đào',
          'price': 35000,
          'quantity': 2,
          'kitchenGroup': kKitchenGroupDrink,
          'cancelledQty': 1,
        },
        {
          'productId': 2,
          'name': 'Bánh mì que',
          'price': 20000,
          'quantity': 1,
          'kitchenGroup': kKitchenGroupFood,
          'cancelledQty': 1,
        },
      ];
      final order = KitchenOrderModel(
        tableName: 'Bàn 03',
        itemsJson: jsonEncode(rawItems),
        timestamp: 1733000000000,
      );

      expect(order.items, hasLength(2));
      expect(order.items[0].name, 'Trà đào');
      expect(order.itemGroups, [kKitchenGroupDrink, kKitchenGroupFood]);
      expect(order.cancelledQtys, [1, 1]);
      expect(order.hasCancellation, isTrue);
      expect(order.isFullyCancelled, isFalse);
      expect(order.groupsPresent, {kKitchenGroupDrink, kKitchenGroupFood});

      // Thử lại nhiều lần vẫn cho kết quả nhất quán & trả bản copy bảo vệ
      final copied = order.items;
      copied.clear();
      expect(order.items, hasLength(2));
    });

    test('detects fully cancelled order and invalid json safely', () {
      final fullCancel = KitchenOrderModel(
        tableName: 'Bàn 04',
        itemsJson: jsonEncode([
          {'productId': 1, 'name': 'Cà phê sữa', 'price': 25000, 'quantity': 2, 'cancelledQty': 2},
        ]),
        timestamp: 1733000000000,
      );
      expect(fullCancel.hasCancellation, isTrue);
      expect(fullCancel.isFullyCancelled, isTrue);

      final corrupt = KitchenOrderModel(
        tableName: 'Bàn 05',
        itemsJson: '{bad json',
        timestamp: 1733000000000,
      );
      expect(corrupt.items, isEmpty);
      expect(corrupt.itemGroups, isEmpty);
      expect(corrupt.cancelledQtys, isEmpty);
      expect(corrupt.hasCancellation, isFalse);
      expect(corrupt.isFullyCancelled, isFalse);
      expect(corrupt.groupsPresent, isEmpty);
    });
  });
}
