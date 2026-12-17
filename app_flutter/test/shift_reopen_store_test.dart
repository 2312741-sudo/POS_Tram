// Mở lại app không nhận ca đang mở (phải đổi cửa hàng qua lại mới hết):
// - getAllStores không được tự đổi cửa hàng đang dùng khi đọc tên cửa hàng hiện tại bị chậm / lỗi.
// - Danh sách ca là bản lưu tạm cũ (chưa có ca vừa mở) → vẫn dùng ca đang mở đã nhớ trên máy.
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/data/models/app_models.dart';
import 'package:tram_flutter/data/models/shift_model.dart';
import 'package:tram_flutter/data/repositories/report_repository.dart';

CashShiftModel _shift(String id, int openedAt, {String status = 'OPEN'}) => CashShiftModel.fromMap({
      'storeCode': 'TRAM02',
      'staffUid': 'u1',
      'status': status,
      'openedAt': openedAt,
    }, id);

void main() {
  group('pickMyStores — không bao giờ bỏ cửa hàng đang mở', () {
    StoreInfoModel info(String c) => StoreInfoModel(storeCode: c, storeName: 'Tên $c');

    test('đọc tên cửa hàng hiện tại lỗi → vẫn giữ (trước đây bị bỏ rồi app tự chuyển sang cửa hàng khác)', () {
      final list = ReportRepository.pickMyStores(['TRAM01', 'TRAM02'], {'TRAM01': info('TRAM01'), 'TRAM02': null}, 'TRAM02');
      expect(list.map((s) => s.storeCode), ['TRAM01', 'TRAM02']);
    });

    test('cửa hàng khác bị từ chối → bỏ; danh sách sắp xếp, không trùng', () {
      final list = ReportRepository.pickMyStores(['TRAM03', 'tram01', 'TRAM02'],
          {'TRAM03': null, 'tram01': info('TRAM01'), 'TRAM02': info('TRAM02')}, 'TRAM02');
      expect(list.map((s) => s.storeCode), ['TRAM01', 'TRAM02']);
    });

    test('userIndex chưa đọc được → vẫn có cửa hàng hiện tại', () {
      expect(ReportRepository.pickMyStores(const [], const {}, 'TRAM05').single.storeCode, 'TRAM05');
    });
  });

  group('rememberedShiftUsable — ca đã nhớ khi danh sách là bản lưu tạm cũ', () {
    const now = 1765000000000;
    final rem = _shift('SHIFT_NEW', now - 3600 * 1000);

    test('danh sách cũ chưa có ca vừa mở → dùng ca đã nhớ', () {
      expect(ReportRepository.rememberedShiftUsable(rem, [_shift('SHIFT_OLD', now - 86400000, status: 'CLOSED')], nowMs: now), isTrue);
      expect(ReportRepository.rememberedShiftUsable(rem, const [], nowMs: now), isTrue);
    });

    test('danh sách CÓ ca đó (vd đã chốt ở máy khác) → không dùng bản nhớ', () {
      expect(ReportRepository.rememberedShiftUsable(rem, [_shift('SHIFT_NEW', rem.openedAt, status: 'CLOSED')], nowMs: now), isFalse);
    });

    test('ca nhớ quá 36 giờ hoặc cũ hơn cả danh sách đầy 100 ca → không tin', () {
      expect(ReportRepository.rememberedShiftUsable(_shift('X', now - 40 * 3600 * 1000), const [], nowMs: now), isFalse);
      final full = [for (var i = 0; i < 100; i++) _shift('S$i', now - 600000 + i, status: 'CLOSED')];
      expect(ReportRepository.rememberedShiftUsable(rem, full, nowMs: now), isFalse);
    });
  });

  group('sameDayOpenShift — bấm "Mở ca" khi đang có ca mở cùng ngày → tiếp tục ca cũ', () {
    // 10:00 ngày 16/12/2026 giờ VN
    final base = DateTime.utc(2026, 12, 16, 3).millisecondsSinceEpoch;
    CashShiftModel s(String id, int openedAt, {String status = 'OPEN', String uid = 'u1', String store = 'TRAM02'}) =>
        CashShiftModel.fromMap({'storeCode': store, 'staffUid': uid, 'status': status, 'openedAt': openedAt}, id);
    final fresh = s('NEW', base + 5 * 3600 * 1000);

    test('có ca mở sáng nay → trả ca đó', () {
      expect(ReportRepository.sameDayOpenShift([s('OLD', base)], fresh, 'TRAM02', 240)?.id, 'OLD');
    });

    test('ca hôm qua / đã chốt / của người khác / cửa hàng khác → không (mở ca mới như cũ)', () {
      final list = [
        s('Y', base - 24 * 3600 * 1000),
        s('C', base, status: 'CLOSED'),
        s('O', base, uid: 'u2'),
        s('S', base, store: 'TRAM01'),
      ];
      expect(ReportRepository.sameDayOpenShift(list, fresh, 'TRAM02', 240), isNull);
    });
  });
}
