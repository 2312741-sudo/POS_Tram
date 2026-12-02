import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:tram_flutter/core/services/product_image_service.dart';
import 'package:tram_flutter/data/models/product_model.dart';

Uint8List _makeLargePng(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (int y = 0; y < height; y++) {
    final g = (y * 255) ~/ height;
    for (int x = 0; x < width; x++) {
      final r = (x * 255) ~/ width;
      final b = ((x + y) * 128) ~/ (width + height);
      image.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('ProductModel imageUrl + fallback', () {
    test('parses imageUrl and preserves fallback priority cleanly', () {
      final legacy = ProductModel.fromMap(<String, dynamic>{
        'id': 10,
        'name': 'Trà chanh',
        'price': 25000,
        'unit': 'Ly',
        'category': 'Trà',
        'imageBase64': 'abc123',
      }, 'tra_chanh');
      expect(legacy.imageUrl, isNull);
      expect(legacy.imageBase64, 'abc123');
      expect(legacy.hasImage, isTrue);

      final migrated = ProductModel.fromMap(<String, dynamic>{
        'id': 11,
        'name': 'Trà đào',
        'price': 35000,
        'unit': 'Ly',
        'category': 'Trà',
        'imageUrl': 'https://firebasestorage.googleapis.com/v0/b/b/o/p.jpg?alt=media&token=t1',
      }, 'tra_dao');
      expect(migrated.imageUrl, contains('alt=media&token=t1'));
      expect(migrated.hasImage, isTrue);
      expect(migrated.toMap()['imageUrl'], migrated.imageUrl);

      final cleared = legacy.copyWith(
        imageUrl: 'https://example.com/a.jpg',
        clearImageBase64: true,
      );
      expect(cleared.imageUrl, 'https://example.com/a.jpg');
      expect(cleared.imageBase64, isNull);
      expect(cleared.toMap().containsKey('imageUrl'), isTrue);

      final wiped = cleared.copyWith(clearImageUrl: true);
      expect(wiped.imageUrl, isNull);
      expect(wiped.toMap().containsKey('imageUrl'), isFalse);
    });
  });

  group('compressProductImage & path helpers', () {
    test('resizes oversized 1200x900 image to <=800px and <=80KB JPEG', () {
      final png = _makeLargePng(1200, 900);
      final compressed = compressProductImage(png);
      expect(compressed.width, 800);
      expect(compressed.height, 600);
      expect(compressed.bytes.length, lessThanOrEqualTo(80 * 1024));
      expect(compressed.contentType, 'image/jpeg');
      final decoded = img.decodeJpg(compressed.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 800);
      expect(decoded.height, 600);
    });

    test('builds safe storage path and download URL', () {
      final path = buildStorageObjectPath('TRAM01', 'SP 001/Trà', timestampMs: 1700000000);
      expect(path, 'stores/TRAM01/products/sp_001_tr_1700000000.jpg');
      final url = buildFirebaseDownloadUrl('tramapp.appspot.com', path, 'tok-123');
      expect(
        url,
        'https://firebasestorage.googleapis.com/v0/b/tramapp.appspot.com/o/stores%2FTRAM01%2Fproducts%2Fsp_001_tr_1700000000.jpg?alt=media&token=tok-123',
      );
    });
  });

  group('ProductImageService.uploadProductImageBytes', () {
    test('uploads directly on HTTP 200', () async {
      final mockClient = MockClient((req) async {
        expect(req.method, 'POST');
        expect(req.headers['Authorization'], 'Firebase tok-1');
        expect(req.headers['Content-Type'], 'image/jpeg');
        return http.Response(
          jsonEncode(<String, dynamic>{
            'name': 'stores/TRAM01/products/sp01_1.jpg',
            'downloadTokens': 'tok-abc,tok-def',
          }),
          200,
        );
      });

      final url = await ProductImageService.uploadProductImageBytes(
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        storeCode: 'TRAM01',
        productHint: 'SP01',
        bucket: 'tramapp-test',
        client: mockClient,
        getIdToken: ({bool forceRefresh = false}) async => 'tok-1',
        syncClaims: () async => fail('Should not sync claims on 200'),
        timestampMs: 1,
      );

      expect(
        url,
        'https://firebasestorage.googleapis.com/v0/b/tramapp-test/o/stores%2FTRAM01%2Fproducts%2Fsp01_1.jpg?alt=media&token=tok-abc',
      );
    });

    test('syncs claims, force-refreshes token, and retries once on HTTP 403', () async {
      var attempt = 0;
      var synced = 0;
      final mockClient = MockClient((req) async {
        attempt++;
        if (attempt == 1) {
          expect(req.headers['Authorization'], 'Firebase stale-token');
          return http.Response('Permission denied', 403);
        }
        expect(req.headers['Authorization'], 'Firebase fresh-token');
        return http.Response(
          jsonEncode(<String, dynamic>{
            'name': 'stores/TRAM02/products/sp02_2.jpg',
            'downloadTokens': 'uuid-42',
          }),
          200,
        );
      });

      final url = await ProductImageService.uploadProductImageBytes(
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        storeCode: 'TRAM02',
        productHint: 'SP02',
        bucket: 'tramapp-test',
        client: mockClient,
        getIdToken: ({bool forceRefresh = false}) async =>
            forceRefresh ? 'fresh-token' : 'stale-token',
        syncClaims: () async {
          synced++;
        },
        timestampMs: 2,
      );

      expect(attempt, 2);
      expect(synced, 1);
      expect(url, contains('uuid-42'));
    });
  });
}
