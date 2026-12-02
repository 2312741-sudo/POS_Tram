// test/part_d_daily_sales_and_cache_test.dart
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tram_flutter/core/domain/business_day.dart';
import 'package:tram_flutter/core/reports/daily_sales_cache.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/core/reports/report_date_utils.dart';
import 'package:tram_flutter/core/reports/report_models.dart';
import 'package:tram_flutter/core/services/local_cache_reset_service.dart';
import 'package:tram_flutter/core/utils/base64_image_cache.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/repositories/report_repository.dart';
import 'package:tram_flutter/widgets/clear_cache_section.dart';

int _vnEpochMs(int y, int m, int d, int h, int min) {
  return DateTime.utc(y, m, d, h, min).subtract(const Duration(hours: 7)).millisecondsSinceEpoch;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BusinessDay.startMinutes = 0;
  });

  tearDown(() {
    BusinessDay.startMinutes = 0;
  });

  group('D.1 — DailySalesAggregator & DailySalesLocalCache', () {
    test('summarizeByDay khớp 100% với ReportCalculator.calculateRevenueByPeriod(DAY) kể cả ngày kinh doanh 04:00 & đơn hỗn hợp', () {
      const startMin = 240; // 04:00 sáng
      BusinessDay.startMinutes = startMin;

      final bills = <BillModel>[
        // Đơn tiền mặt lúc 10:00 ngày 01/12/2026 -> ngày KD 2026-12-01
        BillModel(
          id: 'B1',
          billCode: 'HD-01',
          tableName: 'Bàn 1',
          zone: 'Tầng 1',
          createdAt: _vnEpochMs(2026, 12, 1, 9, 50),
          closedAt: _vnEpochMs(2026, 12, 1, 10, 0),
          status: 'PAID',
          staffUsername: 'nv1',
          staffFullName: 'NV 1',
          items: const [],
          subTotal: 120000,
          totalDiscount: 20000,
          vatAmount: 8000,
          finalAmount: 108000,
          paymentMethod: 'CASH',
        ),
        // Bản ghi trùng ID B1 (giữa bills & history) - phải được khử trùng như ReportCalculator
        BillModel(
          id: 'B1',
          billCode: 'HD-01',
          tableName: 'Bàn 1',
          zone: 'Tầng 1',
          createdAt: _vnEpochMs(2026, 12, 1, 9, 50),
          closedAt: _vnEpochMs(2026, 12, 1, 10, 0),
          status: 'PAID',
          staffUsername: 'nv1',
          staffFullName: 'NV 1',
          items: const [],
          subTotal: 120000,
          totalDiscount: 20000,
          vatAmount: 8000,
          finalAmount: 108000,
          paymentMethod: 'CASH',
        ),
        // Đơn qua nửa đêm (01:30 sáng ngày 02/12/2026) -> với cutoff 04:00 phải rơi về 2026-12-01
        BillModel(
          id: 'B2',
          billCode: 'HD-02',
          tableName: 'Mang về',
          zone: 'Mang về',
          createdAt: _vnEpochMs(2026, 12, 2, 1, 20),
          closedAt: _vnEpochMs(2026, 12, 2, 1, 30),
          status: 'PAID',
          staffUsername: 'nv2',
          staffFullName: 'NV 2',
          items: const [],
          subTotal: 150000,
          totalDiscount: 10000,
          vatAmount: 0,
          finalAmount: 140000,
          paymentMethod: 'SPLIT',
          paymentSplits: [
            PaymentSplitModel(method: 'CASH', amount: 50000),
            PaymentSplitModel(method: 'TRANSFER_QR', amount: 90000),
          ],
        ),
        // Đơn ngày 02/12/2026 lúc 14:00 -> ngày KD 2026-12-02
        BillModel(
          id: 'B3',
          billCode: 'HD-03',
          tableName: 'Bàn 3',
          zone: 'Sân vườn',
          createdAt: _vnEpochMs(2026, 12, 2, 13, 55),
          closedAt: _vnEpochMs(2026, 12, 2, 14, 0),
          status: 'PAID',
          staffUsername: 'nv1',
          staffFullName: 'NV 1',
          items: const [],
          subTotal: 200000,
          totalDiscount: 0,
          vatAmount: 0,
          finalAmount: 200000,
          paymentMethod: 'CARD',
        ),
        // Đơn đã hủy ngày 02/12 -> không tính doanh thu nhưng đếm cancelledBillsCount
        BillModel(
          id: 'B4',
          billCode: 'HD-04',
          tableName: 'Bàn 4',
          zone: 'Tầng 1',
          createdAt: _vnEpochMs(2026, 12, 2, 15, 0),
          cancelledAt: _vnEpochMs(2026, 12, 2, 15, 10),
          status: 'CANCELLED',
          staffUsername: 'nv1',
          staffFullName: 'NV 1',
          items: const [],
          subTotal: 95000,
          totalDiscount: 0,
          vatAmount: 0,
          finalAmount: 95000,
          paymentMethod: 'CASH',
        ),
      ];

      final periodItems = ReportCalculator.calculateRevenueByPeriod(bills, PeriodType.day);
      final byDisplayKey = {for (final item in periodItems) item.periodKey: item};

      final dailyMap = DailySalesAggregator.summarizeByDay(bills, businessDayStartMinute: startMin);

      expect(dailyMap.length, 2);
      expect(dailyMap.containsKey('2026-12-01'), isTrue);
      expect(dailyMap.containsKey('2026-12-02'), isTrue);

      for (final entry in dailyMap.entries) {
        final displayDate = ReportDateUtils.formatDisplayDate(DateTime.parse(entry.key));
        final pItem = byDisplayKey[displayDate]!;
        final s = entry.value;
        expect(s.paidBillsCount, pItem.billCount, reason: 'paidBillsCount on ${entry.key}');
        expect(s.grossRevenue, pItem.grossRevenue, reason: 'grossRevenue on ${entry.key}');
        expect(s.totalDiscount, pItem.totalDiscount, reason: 'totalDiscount on ${entry.key}');
        expect(s.netRevenue, pItem.netRevenue, reason: 'netRevenue on ${entry.key}');
        expect(s.cashRevenue, pItem.cashRevenue, reason: 'cashRevenue on ${entry.key}');
        expect(s.transferRevenue, pItem.transferRevenue, reason: 'transferRevenue on ${entry.key}');
        expect(s.cardRevenue, pItem.cardRevenue, reason: 'cardRevenue on ${entry.key}');
      }

      // Kiểm tra chi tiết thêm của DailySalesSummary
      expect(dailyMap['2026-12-01']!.takeawayCount, 1);
      expect(dailyMap['2026-12-01']!.takeawayRevenue, 140000);
      expect(dailyMap['2026-12-02']!.cancelledBillsCount, 1);
    });

    test('DailySalesLocalCache chỉ lưu ngày đã hoàn tất (< todayYmd), giữ nguyên auth & printer prefs', () async {
      SharedPreferences.setMockInitialValues({
        'STORE_CODE': 'TRAM01',
        'USERNAME': 'owner1',
        'UID': 'uid_1',
        'tram_pos_printer_type': 'LAN',
        'tram_pos_lan_bill_printer_ip': '192.168.1.201',
      });

      await DailySalesLocalCache.savePastDays(
        storeCode: 'TRAM01',
        businessDayStartMinute: 240,
        todayYmd: '2026-12-03',
        entries: const {
          '2026-12-01': DailySalesSummary(
            ymd: '2026-12-01',
            paidBillsCount: 10,
            cancelledBillsCount: 0,
            grossRevenue: 1000000,
            totalDiscount: 50000,
            vatAmount: 0,
            netRevenue: 950000,
            cashRevenue: 400000,
            transferRevenue: 550000,
            cardRevenue: 0,
            takeawayCount: 2,
            takeawayRevenue: 180000,
            businessDayStartMinute: 240,
          ),
          '2026-12-03': DailySalesSummary(
            ymd: '2026-12-03',
            paidBillsCount: 3,
            cancelledBillsCount: 0,
            grossRevenue: 300000,
            totalDiscount: 0,
            vatAmount: 0,
            netRevenue: 300000,
            cashRevenue: 300000,
            transferRevenue: 0,
            cardRevenue: 0,
            takeawayCount: 0,
            takeawayRevenue: 0,
            businessDayStartMinute: 240,
          ),
        },
      );

      final loaded = await DailySalesLocalCache.loadStoreCache('TRAM01', 240);
      expect(loaded.containsKey('2026-12-01'), isTrue);
      expect(loaded['2026-12-01']!.netRevenue, 950000);
      expect(loaded.containsKey('2026-12-03'), isFalse);

      await DailySalesLocalCache.invalidateStore('TRAM01');
      final afterInvalidate = await DailySalesLocalCache.loadStoreCache('TRAM01', 240);
      expect(afterInvalidate, isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('STORE_CODE'), 'TRAM01');
      expect(prefs.getString('USERNAME'), 'owner1');
      expect(prefs.getString('UID'), 'uid_1');
      expect(prefs.getString('tram_pos_printer_type'), 'LAN');
      expect(prefs.getString('tram_pos_lan_bill_printer_ip'), '192.168.1.201');
    });
  });

  group('D.2 — LocalCacheResetService & ClearCacheSection', () {
    test('scheduleCacheClear bật cờ, xóa cache tổng ngày & ảnh base64, giữ nguyên auth + máy in', () async {
      SharedPreferences.setMockInitialValues({
        'STORE_CODE': 'TRAM02',
        'REMEMBER_STORE': true,
        'USERNAME': 'quanly',
        'USER_ROLE': 'ROLE_MANAGER',
        'FULL_NAME': 'Quản lý Trạm',
        'UID': 'uid_mgr',
        'tram_pos_printer_type': 'BLUETOOTH',
        'tram_pos_lan_bill_printer_ip': '192.168.1.205',
      });
      Base64ImageCache.decode('p1', 'AAAA');
      expect(Base64ImageCache.length, 1);

      await DailySalesLocalCache.savePastDays(
        storeCode: 'TRAM02',
        businessDayStartMinute: 0,
        todayYmd: '2026-12-03',
        entries: {
          '2026-12-01': DailySalesSummary.empty('2026-12-01', businessDayStartMinute: 0),
        },
      );

      await LocalCacheResetService.scheduleCacheClear();

      expect(await LocalCacheResetService.isCacheClearScheduled(), isTrue);
      expect(Base64ImageCache.length, 0);
      expect(await DailySalesLocalCache.loadStoreCache('TRAM02', 0), isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('STORE_CODE'), 'TRAM02');
      expect(prefs.getBool('REMEMBER_STORE'), isTrue);
      expect(prefs.getString('USERNAME'), 'quanly');
      expect(prefs.getString('USER_ROLE'), 'ROLE_MANAGER');
      expect(prefs.getString('FULL_NAME'), 'Quản lý Trạm');
      expect(prefs.getString('UID'), 'uid_mgr');
      expect(prefs.getString('tram_pos_printer_type'), 'BLUETOOTH');
      expect(prefs.getString('tram_pos_lan_bill_printer_ip'), '192.168.1.205');
    });

    test('runPendingCacheClearBeforeFirebaseInit xóa file cache RTDB & ảnh đệm nhưng giữ nguyên file auth/printer', () async {
      final rootTmp = await Directory.systemTemp.createTemp('tram_cache_reset_test_');
      addTearDown(() async {
        if (await rootTmp.exists()) {
          await rootTmp.delete(recursive: true);
        }
      });

      final appRoot = Directory('${rootTmp.path}/app_sandbox');
      final dbDir = Directory('${appRoot.path}/databases');
      final docsDir = Directory('${appRoot.path}/app_flutter');
      final supportDir = Directory('${appRoot.path}/Library/Application Support');
      final cachesDir = Directory('${appRoot.path}/Library/Caches');
      final tempDir = Directory('${appRoot.path}/tmp');
      await Future.wait([
        dbDir.create(recursive: true),
        docsDir.create(recursive: true),
        supportDir.create(recursive: true),
        cachesDir.create(recursive: true),
        tempDir.create(recursive: true),
      ]);

      // File RTDB persistence & image cache (phải bị xóa)
      final rtdbSqlite = File('${dbDir.path}/tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app_default');
      final rtdbWal = File('${dbDir.path}/tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app_default-wal');
      final rtdbIosDir = Directory('${supportDir.path}/firebase_database');
      final imgCacheDir = Directory('${tempDir.path}/libCachedImageData');
      await rtdbSqlite.writeAsString('rtdb-cache');
      await rtdbWal.writeAsString('rtdb-wal');
      await rtdbIosDir.create(recursive: true);
      await File('${rtdbIosDir.path}/data.ldb').writeAsString('ldb');
      await imgCacheDir.create(recursive: true);
      await File('${imgCacheDir.path}/img1.jpg').writeAsString('img');

      // File bảo vệ (phải còn nguyên)
      final prefsFile = File('${supportDir.path}/shared_preferences.json');
      final authFile = File('${supportDir.path}/firebase_auth_session.plist');
      final reportFile = File('${docsDir.path}/DoanhThu_20261202.xlsx');
      await prefsFile.writeAsString('{"STORE_CODE":"TRAM01"}');
      await authFile.writeAsString('auth-data');
      await reportFile.writeAsString('xlsx-data');

      // 1. Khi chưa bật cờ: không xóa gì
      SharedPreferences.setMockInitialValues({});
      final noOp = await LocalCacheResetService.runPendingCacheClearBeforeFirebaseInit(
        appSupportDir: supportDir,
        appDocsDir: docsDir,
        tempDir: tempDir,
      );
      expect(noOp.ran, isFalse);
      expect(await rtdbSqlite.exists(), isTrue);

      // 2. Khi đã bật cờ: xóa đúng file cache RTDB & ảnh, giữ file bảo vệ, tắt cờ
      await LocalCacheResetService.scheduleCacheClear();
      final ran = await LocalCacheResetService.runPendingCacheClearBeforeFirebaseInit(
        appSupportDir: supportDir,
        appDocsDir: docsDir,
        tempDir: tempDir,
      );

      expect(ran.ran, isTrue);
      expect(await rtdbSqlite.exists(), isFalse);
      expect(await rtdbWal.exists(), isFalse);
      expect(await rtdbIosDir.exists(), isFalse);
      expect(await imgCacheDir.exists(), isFalse);

      expect(await prefsFile.exists(), isTrue);
      expect(await authFile.exists(), isTrue);
      expect(await reportFile.exists(), isTrue);
      expect(await LocalCacheResetService.isCacheClearScheduled(), isFalse);
    });

    testWidgets('ClearCacheSection ẩn với Nhân viên/Bếp, hiện với Chủ/Quản lý và chỉ bấm được khi online', (tester) async {
      // 1. Nhân viên / Bếp -> ẩn hoàn toàn
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClearCacheSection(
              isOwnerOrManagerOverride: false,
              connectionStreamOverride: Stream.value(true),
              isScheduledOverride: () async => false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bộ nhớ tạm & hiệu năng'), findsNothing);

      // 2. Chủ / Quản lý -> chỉ bấm được khi online
      final controller = StreamController<bool>.broadcast();
      addTearDown(controller.close);
      var scheduledCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClearCacheSection(
              isOwnerOrManagerOverride: true,
              connectionStreamOverride: controller.stream,
              isScheduledOverride: () async => false,
              onScheduleOverride: () async {
                scheduledCount++;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Mặc định chưa nhận tín hiệu online -> nút disabled
      expect(find.text('Bộ nhớ tạm & hiệu năng'), findsOneWidget);
      expect(find.text('Đang mất mạng'), findsOneWidget);

      await tester.tap(find.text('Xóa bộ nhớ tạm (cần có mạng)'));
      await tester.pumpAndSettle();
      expect(find.text('Xóa bộ nhớ tạm ứng dụng?'), findsNothing);

      // Khi mạng kết nối -> nút bật và mở dialog cảnh báo chốt ca
      controller.add(true);
      await tester.pumpAndSettle();
      expect(find.text('Đang có mạng'), findsOneWidget);

      await tester.tap(find.text('Xóa bộ nhớ tạm'));
      await tester.pumpAndSettle();
      expect(find.text('Xóa bộ nhớ tạm ứng dụng?'), findsOneWidget);
      expect(find.textContaining('SAU KHI ĐÃ CHỐT CA'), findsOneWidget);

      await tester.tap(find.text('Xác nhận xóa bộ nhớ tạm'));
      await tester.pumpAndSettle();
      expect(scheduledCount, 1);
      expect(find.text('Đã đánh dấu xóa bộ nhớ tạm'), findsOneWidget);
    });
  });

  group('D.3 — Cờ Firestore kmt_customers chưa tắt khi chưa có xác nhận chủ quán', () {
    test('ReportRepository.useFirestoreCustomers mặc định vẫn bật (true)', () {
      expect(ReportRepository.useFirestoreCustomers, isTrue);
    });
  });

  test('purgeLegacyOnce: dọn số lưu theo cách cũ đúng 1 lần, lần sau giữ nguyên số mới lưu', () async {
    SharedPreferences.setMockInitialValues({});
    final day = DailySalesSummary.empty('2026-12-01', businessDayStartMinute: 240);
    await DailySalesLocalCache.savePastDays(storeCode: 'TRAM01', businessDayStartMinute: 240, entries: {'2026-12-01': day}, todayYmd: '2026-12-03');
    await DailySalesLocalCache.purgeLegacyOnce();
    expect(await DailySalesLocalCache.loadStoreCache('TRAM01', 240), isEmpty);
    await DailySalesLocalCache.savePastDays(storeCode: 'TRAM01', businessDayStartMinute: 240, entries: {'2026-12-01': day}, todayYmd: '2026-12-03');
    await DailySalesLocalCache.purgeLegacyOnce();
    expect((await DailySalesLocalCache.loadStoreCache('TRAM01', 240)).keys, ['2026-12-01']);
  });
}
