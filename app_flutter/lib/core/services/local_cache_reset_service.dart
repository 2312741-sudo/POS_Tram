// lib/core/services/local_cache_reset_service.dart
// Dịch vụ đánh dấu và xóa an toàn bộ nhớ đệm cục bộ của Firebase Realtime Database + ảnh cache
// trước khi khởi tạo Firebase ở lần mở app kế tiếp.
// Tuyệt đối KHÔNG xóa thông tin đăng nhập (SharedPreferences / FirebaseAuth) hay cấu hình máy in.

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../reports/daily_sales_cache.dart';
import '../utils/base64_image_cache.dart';

class CacheClearReport {
  final bool ran;
  final List<String> deletedPaths;

  const CacheClearReport({
    required this.ran,
    required this.deletedPaths,
  });
}

class LocalCacheResetService {
  LocalCacheResetService._();

  static const String pendingFlagKey = 'tram_pending_clear_rtdb_cache';
  static const String scheduledAtKey = 'tram_pending_clear_rtdb_cache_at';

  /// Phân loại tệp/thư mục bộ nhớ tạm RTDB hoặc bộ nhớ đệm ảnh có thể xóa an toàn.
  /// Luôn trả `false` với dữ liệu đăng nhập, cài đặt máy in, SharedPreferences và file xuất báo cáo.
  @visibleForTesting
  static bool isRtdbOrImageCacheEntry(
    String basename, {
    required bool isInDatabasesDir,
  }) {
    final lower = basename.trim().toLowerCase();
    if (lower.isEmpty) return false;

    const protectedSubstrings = [
      'shared_preferences',
      'fluttersharedpreferences',
      'firebase_auth',
      'auth',
      'printer',
      'tram_pos_',
      'print_queue',
      'keychain',
      '.plist',
      '.xlsx',
      '.pdf',
    ];
    for (final marker in protectedSubstrings) {
      if (lower.contains(marker)) return false;
    }

    if (lower == 'libcachedimagedata' || lower.startsWith('libcachedimagedata.')) {
      return true;
    }

    const rtdbMarkers = [
      'firebase_database',
      'firebasedatabase',
      'firebase-database',
      'firebase_realtime_database',
    ];
    for (final marker in rtdbMarkers) {
      if (lower.contains(marker)) return true;
    }

    if (isInDatabasesDir &&
        (lower.contains('tramapp-36f53') || lower.contains('default-rtdb'))) {
      return true;
    }

    return false;
  }

  static Future<bool> isCacheClearScheduled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(pendingFlagKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Đánh dấu xóa bộ nhớ tạm RTDB ở lần mở app kế tiếp, đồng thời xóa ngay cache RAM & tổng ngày.
  /// Không đụng vào khóa đăng nhập hay cấu hình máy in trong SharedPreferences.
  static Future<void> scheduleCacheClear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(pendingFlagKey, true);
    await prefs.setInt(scheduledAtKey, DateTime.now().millisecondsSinceEpoch);

    Base64ImageCache.clear();
    await DailySalesLocalCache.clearAll();
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
  }

  static Future<Directory?> _safeDir(Future<Directory> Function() getter) async {
    try {
      return await getter();
    } catch (_) {
      return null;
    }
  }

  static void _addScanDir(
    List<({Directory dir, bool isInDatabasesDir})> targets,
    Set<String> seenPaths,
    Directory? dir, {
    required bool isInDatabasesDir,
  }) {
    if (dir == null) return;
    final norm = dir.path;
    if (norm.isEmpty || seenPaths.contains(norm)) return;
    seenPaths.add(norm);
    targets.add((dir: dir, isInDatabasesDir: isInDatabasesDir));
  }

  /// Chạy TRƯỚC `Firebase.initializeApp()` và `FirebaseService().init()` trong `main()`.
  /// Chỉ xóa các file/thư mục cache RTDB và cache ảnh nếu đã được đánh dấu trước đó.
  static Future<CacheClearReport> runPendingCacheClearBeforeFirebaseInit({
    Directory? appSupportDir,
    Directory? appDocsDir,
    Directory? tempDir,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final scheduled = prefs.getBool(pendingFlagKey) ?? false;
      if (!scheduled) {
        return const CacheClearReport(ran: false, deletedPaths: <String>[]);
      }

      final deletedPaths = <String>[];

      if (!kIsWeb) {
        final support = appSupportDir ?? await _safeDir(getApplicationSupportDirectory);
        final docs = appDocsDir ?? await _safeDir(getApplicationDocumentsDirectory);
        final temp = tempDir ?? await _safeDir(getTemporaryDirectory);

        final targets = <({Directory dir, bool isInDatabasesDir})>[];
        final seenPaths = <String>{};

        if (docs != null) {
          _addScanDir(
            targets,
            seenPaths,
            Directory('${docs.parent.path}${Platform.pathSeparator}databases'),
            isInDatabasesDir: true,
          );
          _addScanDir(targets, seenPaths, docs, isInDatabasesDir: false);
        }
        if (support != null) {
          _addScanDir(
            targets,
            seenPaths,
            Directory('${support.parent.path}${Platform.pathSeparator}databases'),
            isInDatabasesDir: true,
          );
          _addScanDir(targets, seenPaths, support, isInDatabasesDir: false);
          _addScanDir(
            targets,
            seenPaths,
            Directory('${support.parent.path}${Platform.pathSeparator}Caches'),
            isInDatabasesDir: false,
          );
        }
        if (temp != null) {
          _addScanDir(targets, seenPaths, temp, isInDatabasesDir: false);
        }

        for (final target in targets) {
          try {
            if (!await target.dir.exists()) continue;
            await for (final entity in target.dir.list(followLinks: false)) {
              final name = entity.uri.pathSegments.isNotEmpty
                  ? entity.uri.pathSegments.where((s) => s.isNotEmpty).last
                  : entity.path.split(Platform.pathSeparator).last;
              if (!isRtdbOrImageCacheEntry(
                name,
                isInDatabasesDir: target.isInDatabasesDir,
              )) {
                continue;
              }
              try {
                await entity.delete(recursive: true);
                deletedPaths.add(entity.path);
              } catch (_) {}
            }
          } catch (_) {}
        }
      }

      await DailySalesLocalCache.clearAll();
      Base64ImageCache.clear();
      await prefs.setBool(pendingFlagKey, false);
      await prefs.remove(scheduledAtKey);
      return CacheClearReport(ran: true, deletedPaths: deletedPaths);
    } catch (_) {
      return const CacheClearReport(ran: false, deletedPaths: <String>[]);
    }
  }
}
