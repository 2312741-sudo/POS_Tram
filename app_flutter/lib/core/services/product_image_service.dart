import 'dart:convert';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import '../../firebase_options.dart';

class CompressedProductImage {
  final Uint8List bytes;
  final int width;
  final int height;
  final String contentType;

  const CompressedProductImage({
    required this.bytes,
    required this.width,
    required this.height,
    this.contentType = 'image/jpeg',
  });
}

/// Nén & thu nhỏ ảnh món ăn về tối đa [maxDimension]px (mặc định 800px),
/// định dạng JPEG ~40–80 KB ([targetMaxBytes]). Ném [FormatException] nếu bytes không phải ảnh hợp lệ.
CompressedProductImage compressProductImage(
  Uint8List rawBytes, {
  int maxDimension = 800,
  int targetMaxBytes = 80 * 1024,
}) {
  final decoded = img.decodeImage(rawBytes);
  if (decoded == null) {
    throw const FormatException('Không thể giải mã ảnh đã chọn');
  }

  var working = img.bakeOrientation(decoded);
  if (working.width > maxDimension || working.height > maxDimension) {
    if (working.width >= working.height) {
      working = img.copyResize(working, width: maxDimension);
    } else {
      working = img.copyResize(working, height: maxDimension);
    }
  }

  Uint8List encoded = Uint8List.fromList(img.encodeJpg(working, quality: 80));
  for (final q in const [72, 65, 58, 50]) {
    if (encoded.length <= targetMaxBytes) break;
    encoded = Uint8List.fromList(img.encodeJpg(working, quality: q));
  }

  return CompressedProductImage(
    bytes: encoded,
    width: working.width,
    height: working.height,
    contentType: 'image/jpeg',
  );
}

CompressedProductImage _compressInIsolate(Map<String, Object> args) {
  return compressProductImage(
    args['bytes']! as Uint8List,
    maxDimension: args['maxDimension']! as int,
    targetMaxBytes: args['targetMaxBytes']! as int,
  );
}

/// Chạy nén ảnh trong Isolate nền để không làm khựng khung hình UI khi chọn ảnh độ phân giải cao.
Future<CompressedProductImage> compressProductImageOffMainThread(
  Uint8List rawBytes, {
  int maxDimension = 800,
  int targetMaxBytes = 80 * 1024,
}) {
  return compute(_compressInIsolate, <String, Object>{
    'bytes': rawBytes,
    'maxDimension': maxDimension,
    'targetMaxBytes': targetMaxBytes,
  });
}

/// Tạo đường dẫn lưu trữ chuẩn trên Firebase Storage: `stores/{storeCode}/products/{slug}_{ts}.jpg`.
String buildStorageObjectPath(
  String storeCode,
  String productHint, {
  int? timestampMs,
}) {
  final cleanStore = storeCode.trim().isEmpty
      ? 'TRAM01'
      : storeCode.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  final rawSlug = productHint.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '_');
  final trimmedSlug = rawSlug.replaceAll(RegExp(r'^_+|_+$'), '');
  final safeSlug = trimmedSlug.isEmpty
      ? 'product'
      : (trimmedSlug.length > 40 ? trimmedSlug.substring(0, 40) : trimmedSlug);
  final ts = timestampMs ?? DateTime.now().millisecondsSinceEpoch;
  return 'stores/$cleanStore/products/${safeSlug}_$ts.jpg';
}

/// Ghép URL tải Firebase Storage chuẩn kèm `downloadToken`.
String buildFirebaseDownloadUrl(
  String bucket,
  String objectName,
  String downloadToken,
) {
  final encodedName = Uri.encodeComponent(objectName);
  return 'https://firebasestorage.googleapis.com/v0/b/$bucket/o/$encodedName?alt=media&token=$downloadToken';
}

class ProductImageService {
  static String defaultBucket() {
    final configured = DefaultFirebaseOptions.currentPlatform.storageBucket;
    if (configured != null && configured.trim().isNotEmpty) {
      return configured.trim();
    }
    return 'tramapp-36f53.firebasestorage.app';
  }

  static Future<String?> _defaultGetIdToken({bool forceRefresh = false}) async {
    return FirebaseAuth.instance.currentUser?.getIdToken(forceRefresh);
  }

  static Future<void> _defaultSyncClaims() async {
    await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
        .httpsCallable('syncStoragePermissions')
        .call();
  }

  /// Tải bytes ảnh đã nén lên Firebase Storage qua REST media endpoint (không cần thêm plugin native).
  /// Tự đồng bộ custom claim `menuEditStores` & thử lại 1 lần nếu gặp HTTP 401/403.
  static Future<String> uploadProductImageBytes({
    required Uint8List bytes,
    required String storeCode,
    required String productHint,
    String contentType = 'image/jpeg',
    String? bucket,
    http.Client? client,
    Future<String?> Function({bool forceRefresh})? getIdToken,
    Future<void> Function()? syncClaims,
    int? timestampMs,
  }) async {
    final targetBucket = (bucket ?? defaultBucket()).trim();
    final objectPath = buildStorageObjectPath(
      storeCode,
      productHint,
      timestampMs: timestampMs,
    );
    final uploadUri = Uri.parse(
      'https://firebasestorage.googleapis.com/v0/b/$targetBucket/o'
      '?uploadType=media&name=${Uri.encodeQueryComponent(objectPath)}',
    );

    final tokenReader = getIdToken ?? _defaultGetIdToken;
    final claimSyncer = syncClaims ?? _defaultSyncClaims;
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;

    Future<http.Response> postWithToken(String token) {
      return httpClient
          .post(
            uploadUri,
            headers: <String, String>{
              'Authorization': 'Firebase $token',
              'Content-Type': contentType,
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 25));
    }

    try {
      String? idToken = await tokenReader(forceRefresh: false);
      if (idToken == null || idToken.trim().isEmpty) {
        throw Exception('Phiên đăng nhập chưa sẵn sàng để tải ảnh lên Storage.');
      }

      var response = await postWithToken(idToken);
      if (response.statusCode == 401 || response.statusCode == 403) {
        await claimSyncer();
        idToken = await tokenReader(forceRefresh: true);
        if (idToken == null || idToken.trim().isEmpty) {
          throw Exception('Không làm mới được phiên đăng nhập sau khi đồng bộ quyền.');
        }
        response = await postWithToken(idToken);
      }

      if (response.statusCode == 401 || response.statusCode == 403) {
        throw Exception('Tài khoản chưa có quyền sửa thực đơn để tải ảnh chi nhánh $storeCode.');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Tải ảnh lên Storage thất bại (HTTP ${response.statusCode}).');
      }

      final parsed = jsonDecode(response.body);
      if (parsed is! Map<String, dynamic>) {
        throw Exception('Phản hồi Storage không hợp lệ.');
      }
      final name = parsed['name']?.toString().trim();
      final tokensRaw = parsed['downloadTokens']?.toString().trim() ?? '';
      final firstToken = tokensRaw.split(',').map((s) => s.trim()).firstWhere(
            (s) => s.isNotEmpty,
            orElse: () => '',
          );
      if (name == null || name.isEmpty || firstToken.isEmpty) {
        throw Exception('Storage chưa trả về đường dẫn hoặc download token.');
      }

      return buildFirebaseDownloadUrl(targetBucket, name, firstToken);
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }
}
