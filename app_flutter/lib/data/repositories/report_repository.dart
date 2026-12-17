import '../../core/domain/business_day.dart';
import '../../core/domain/customer_search.dart';
import '../../core/domain/shift_scope.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:cloud_firestore/cloud_firestore.dart' hide Transaction, Query;
import 'rtdb_query_once.dart';
import 'rtdb_rest_query.dart';
import 'package:firebase_database/firebase_database.dart';
import '../../core/reports/bill_isolate_parser.dart';
import '../../core/reports/bill_query_window.dart';
import '../../core/reports/daily_sales_cache.dart';
import '../../core/reports/report_date_utils.dart';
import '../models/app_models.dart';
import '../../core/permissions/app_permissions.dart';
import 'seed_data.dart';
import 'today_bills_store.dart';
import 'open_shift_local_store.dart';
import '../services/customer_import_service.dart';

class ReportRepository {
  final DatabaseReference Function() _getRoot;
  final String Function() _getCurrentStoreCode;
  final DatabaseReference Function() _getStoreRef;
  final DatabaseReference Function() _getStoreInfoRef;
  final DatabaseReference Function() _getAuditLogsRef;
  final DatabaseReference Function() _getCashShiftsRef;
  final TodayBillsStore _todayBillsStore;
  final void Function(String storeCode)? _onSwitchStore;

  /// Danh tính tài khoản hiện tại để tách ca/két theo tài khoản (do AuthService đăng ký).
  /// canViewAll = có quyền VIEW_ALL_SHIFTS (chủ / quản lý).
  ({String uid, String username, bool canViewAll, bool canViewAllBills}) Function()? shiftIdentityProvider;

  ({String uid, String username, bool canViewAll, bool canViewAllBills}) get shiftIdentity {
    final p = shiftIdentityProvider;
    if (p != null) return p();
    String uid = '';
    try {
      uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    } catch (_) {}
    return (uid: uid, username: '', canViewAll: false, canViewAllBills: false);
  }

  /// Ca vừa mở cục bộ, chờ luồng realtime xác nhận (tránh khoảng trống khi mạng chậm).
  CashShiftModel? _optimisticOpenShift;

  /// Ca đang mở nhớ trên máy — dùng khi app vừa mở lại (bị tắt vì thiếu RAM…) mà chưa có danh sách ca từ máy chủ.
  final OpenShiftLocalStore _localOpenShift = OpenShiftLocalStore();

  /// Đồng bộ bản nhớ trên máy theo danh sách ca hiện có (gọi sau mỗi lần cập nhật danh sách)
  void _syncLocalOpenShift() {
    final id = shiftIdentity;
    final list = _cachedCashShiftsList;
    if (id.uid.isEmpty || list == null || _cachedCashShiftsStoreCode != _currentStoreCode) return;
    final own = findOwnOpenShift(list, uid: id.uid, username: id.username);
    if (own != null && own.isOpen && (own.storeCode.isEmpty || own.storeCode == _currentStoreCode)) {
      _localOpenShift.save(own, id.uid);
    } else if (_optimisticOpenShift == null) {
      // Danh sách chưa có ca đã nhớ (bản lưu tạm cũ trên máy, máy chủ chưa trả về) → chưa đủ căn cứ, giữ bản nhớ.
      // Chỉ bỏ khi danh sách CÓ ca đó mà ca không còn mở (đã chốt ở máy khác…).
      if (_rememberedShiftMissingFrom(list) != null) return;
      _localOpenShift.clear(storeCode: _currentStoreCode);
    }
  }

  /// Ca đang mở đã nhớ trên máy nếu [list] KHÔNG có ca đó mà vẫn nằm trong khoảng thời gian [list] bao phủ (danh sách là
  /// bản lưu tạm cũ). Ca quá 36 giờ hoặc cũ hơn ca cũ nhất của danh sách đầy (100 ca) → không tin (null).
  CashShiftModel? _rememberedShiftMissingFrom(List<CashShiftModel> list) {
    final id = shiftIdentity;
    final rem = _localOpenShift.shiftFor(uid: id.uid, storeCode: _currentStoreCode);
    if (rem == null || list.any((s) => s.id == rem.id)) return null;
    return rememberedShiftUsable(rem, list, nowMs: DateTime.now().millisecondsSinceEpoch) ? rem : null;
  }

  @visibleForTesting
  static bool rememberedShiftUsable(CashShiftModel rem, List<CashShiftModel> list, {required int nowMs}) {
    if (!rem.isOpen || list.any((s) => s.id == rem.id)) return false;
    if (nowMs - rem.openedAt > 36 * 3600 * 1000) return false;
    if (list.length >= 100) {
      final oldest = list.map((s) => s.openedAt).reduce((a, b) => a < b ? a : b);
      if (rem.openedAt < oldest) return false;
    }
    return true;
  }

  /// Ca ĐANG MỞ CỦA TÀI KHOẢN HIỆN TẠI (không bao giờ là ca của người khác).
  CashShiftModel? get activeShiftCache {
    final id = shiftIdentity;
    final fromList = findOwnOpenShift(_cachedCashShiftsList ?? const <CashShiftModel>[], uid: id.uid, username: id.username);
    if (fromList != null) {
      if (fromList.storeCode.isNotEmpty && fromList.storeCode != _currentStoreCode) return null;
      return fromList;
    }
    final o = _optimisticOpenShift;
    if (o != null && o.isOpen && shiftOwnedBy(o, uid: id.uid, username: id.username)) {
      if (o.storeCode.isNotEmpty && o.storeCode != _currentStoreCode) return null;
      return o;
    }
    // Chưa có danh sách ca từ máy chủ (vừa mở lại app) → dùng ca đang mở đã nhớ trên máy
    final list = _cachedCashShiftsList;
    if (list == null || _cachedCashShiftsStoreCode != _currentStoreCode) {
      return _localOpenShift.shiftFor(uid: id.uid, storeCode: _currentStoreCode);
    }
    // Danh sách là bản lưu tạm cũ chưa có ca đã nhớ → vẫn coi là đang trong ca (máy chủ trả về sẽ xác nhận / bỏ)
    return _rememberedShiftMissingFrom(list);
  }

  /// Ca đang mở của tài khoản hiện tại trong một danh sách ca bất kỳ.
  CashShiftModel? ownOpenShiftIn(Iterable<CashShiftModel> shifts) {
    final id = shiftIdentity;
    final own = findOwnOpenShift(shifts, uid: id.uid, username: id.username);
    if (own != null) {
      if (own.storeCode.isNotEmpty && own.storeCode != _currentStoreCode) return null;
      return own;
    }
    return activeShiftCache;
  }

  /// Chỉ giữ những ca tài khoản hiện tại được phép thấy.
  List<CashShiftModel> scopeVisibleShifts(Iterable<CashShiftModel> shifts, {String? filterOwner}) {
    final id = shiftIdentity;
    return scopeShifts(shifts, uid: id.uid, username: id.username, canViewAll: id.canViewAll, filterOwner: filterOwner);
  }

  List<CashShiftModel>? _cachedCashShiftsList; // TOÀN BỘ ca của chi nhánh (thô); luôn lọc qua scopeVisibleShifts khi trả ra
  Stream<List<CashShiftModel>>? _cachedCashShiftsStream;
  StreamSubscription<List<CashShiftModel>>? _underlyingCashShiftsSub;
  String? _cachedCashShiftsStoreCode;

  ReportRepository({
    required DatabaseReference Function() getRoot,
    required String Function() getCurrentStoreCode,
    required DatabaseReference Function() getStoreRef,
    required DatabaseReference Function() getStoreInfoRef,
    required DatabaseReference Function() getAuditLogsRef,
    required DatabaseReference Function() getCashShiftsRef,
    required TodayBillsStore todayBillsStore,
    void Function(String storeCode)? onSwitchStore,
  })  : _getRoot = getRoot,
        _getCurrentStoreCode = getCurrentStoreCode,
        _getStoreRef = getStoreRef,
        _getStoreInfoRef = getStoreInfoRef,
        _getAuditLogsRef = getAuditLogsRef,
        _getCashShiftsRef = getCashShiftsRef,
        _todayBillsStore = todayBillsStore,
        _onSwitchStore = onSwitchStore {
    // Đọc sẵn ca đang mở đã nhớ trên máy để màn bán hàng có ngay khi app vừa mở lại
    unawaited(_localOpenShift.load());
  }

  DatabaseReference get _root => _getRoot();
  String get _currentStoreCode => _getCurrentStoreCode();
  DatabaseReference get storeRef => _getStoreRef();
  DatabaseReference get storeInfoRef => _getStoreInfoRef();
  DatabaseReference get auditLogsRef => _getAuditLogsRef();
  DatabaseReference get cashShiftsRef => _getCashShiftsRef();
  DatabaseReference get customersRef => storeRef.child('customers');

  /// Cờ bật/tắt tra cứu Firestore `kmt_customers` kế thừa (4 truy vấn trong [lookupCustomer],
  /// mỗi truy vấn tối đa 2 giây, và 1 truy vấn trong [getAllCustomers]).
  /// Đang GIỮ `true` (CHƯA TẮT) chờ chủ quán xác nhận có hệ thống khác đọc Firestore `kmt_customers`
  /// của project `tramapp-36f53` hay không. Khi chủ quán duyệt tắt, chỉ cần đổi thành `false`.
  static bool useFirestoreCustomers = true;

  void clearSession() {
    clearShiftCache();
    _legacyRawByStore.clear();
    _rangeBillsCache.clear();
    _storeBusinessDayCache.clear();
  }

  void clearShiftCache() {
    _optimisticOpenShift = null;
    _cachedCashShiftsList = null;
    _underlyingCashShiftsSub?.cancel();
    _underlyingCashShiftsSub = null;
    _cachedCashShiftsStream = null;
    _cachedCashShiftsStoreCode = null;
  }

  // ==================== STORE INFO ====================
  Stream<StoreInfoModel> storeInfoStream() {
    return storeInfoRef.onValue.map((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) {
        return StoreInfoModel(
          storeCode: _currentStoreCode,
          storeName: _currentStoreCode == 'TRAM02'
              ? 'POS Trạm - Chi nhánh 02 (Sài Gòn)'
              : (_currentStoreCode == 'TRAM01' ? 'POS Trạm - Trụ sở 01 (Đà Lạt)' : 'POS Trạm - $_currentStoreCode'),
        );
      }
      return StoreInfoModel.fromMap(
        Map<dynamic, dynamic>.from(event.snapshot.value as Map),
        _currentStoreCode,
      );
    }).asyncMap(_withChainLoyalty).handleError((_) => StoreInfoModel(
      storeCode: _currentStoreCode,
      storeName: _currentStoreCode == 'TRAM02'
          ? 'POS Trạm - Chi nhánh 02 (Sài Gòn)'
          : (_currentStoreCode == 'TRAM01' ? 'POS Trạm - Trụ sở 01 (Đà Lạt)' : 'POS Trạm - $_currentStoreCode'),
    ));
  }

  /// Cấu hình điểm toàn chuỗi (loyalty_config) ưu tiên hơn cấu hình riêng của chi nhánh; không đọc được → giữ nguyên.
  Future<StoreInfoModel> _withChainLoyalty(StoreInfoModel info) async {
    // Giờ bắt đầu ngày kinh doanh KHÔNG nạp từ đây: bản đọc cả nút storeInfo có thể thiếu trường (bản lưu tạm trên máy)
    // → ra 0h sai. FirebaseService lắng nghe riêng storeInfo/businessDayStartMinute.
    try {
      final snap = await storeInfoRef.root.child('loyalty_config').get().timeout(const Duration(seconds: 2));
      return info.withChainLoyalty(snap.value);
    } catch (_) {
      return info;
    }
  }

  /// Bản storeInfo đọc được gần nhất của TỪNG cửa hàng — mạng chậm thì dùng lại bản này thay vì bản mặc định
  static final Map<String, StoreInfoModel> _lastGoodInfo = {};

  StoreInfoModel _fallbackInfo(String code) =>
      _lastGoodInfo[code] ??
      StoreInfoModel(
        storeCode: code,
        storeName: code == 'TRAM02'
            ? 'POS Trạm - Chi nhánh 02 (Sài Gòn)'
            : (code == 'TRAM01' ? 'POS Trạm - Trụ sở 01 (Đà Lạt)' : 'POS Trạm - $code'),
        isFallback: true,
      );

  Future<StoreInfoModel> getStoreInfo() async {
    final code = _currentStoreCode;
    try {
      final snap = await storeInfoRef.get().timeout(const Duration(seconds: 5));
      if (!snap.exists || snap.value == null) {
        return _fallbackInfo(code);
      }
      final map = Map<dynamic, dynamic>.from(snap.value as Map);
      if (map['defaultVatRate'] == 8 || map['defaultVatRate'] == 8.0) {
        map['defaultVatRate'] = 0.0;
        storeInfoRef.update({'defaultVatRate': 0.0}).catchError((_) {});
      }
      // Bản đọc CÓ trường giờ bắt đầu ngày → nạp luôn (nguồn phụ, phòng listener riêng về chậm khi mạng nghẽn);
      // bản THIẾU trường (có thể là bản lưu tạm thiếu) thì không đụng.
      if (map.containsKey('businessDayStartMinute') && code == _currentStoreCode) {
        BusinessDay.startMinutes = BusinessDay.normalize(map['businessDayStartMinute']);
      }
      final info = await _withChainLoyalty(StoreInfoModel.fromMap(map, code));
      _lastGoodInfo[code] = info;
      return info;
    } catch (_) {
      return _fallbackInfo(code);
    }
  }

  Future<void> saveStoreInfo(StoreInfoModel info) async {
    if (info.isFallback) {
      throw StateError('Chưa tải được thông tin cửa hàng — không lưu để tránh ghi đè tài khoản ngân hàng / máy in thật.');
    }
    // Dùng update() thay vì set(): giữ nguyên các trường do máy chủ / trường khác ghi mà
    // model không quản lý (ownerId, chamCongStoreId, chamCongStoreName...).
    await storeInfoRef.update(info.toMap());
  }

  /// Cài đặt cửa hàng: ghi các trường chỉnh được ở màn Cài đặt cửa hàng (thông tin, VietQR, tùy chọn bán hàng,
  /// giờ bắt đầu ngày kinh doanh). Dùng update() nên không đụng các trường khác (máy in, điểm, Chấm Công…).
  Future<void> saveStoreSettings(StoreInfoModel info, {required int businessDayStartMinute}) async {
    if (info.isFallback) {
      throw StateError('Chưa tải được thông tin cửa hàng — tải lại rồi mới lưu.');
    }
    final start = BusinessDay.normalize(businessDayStartMinute);
    await storeInfoRef.update({
      'storeName': info.storeName,
      'address': info.address,
      'phone': info.phone,
      'wifiName': info.wifiName,
      'bankId': info.bankId,
      'bankAccount': info.bankAccount,
      'accountName': info.accountName,
      'defaultVatRate': info.defaultVatRate,
      'allowStackPromotions': info.allowStackPromotions,
      'allowStaffViewShiftDifference': info.allowStaffViewShiftDifference,
      'businessDayStartMinute': start,
    });
    BusinessDay.startMinutes = start;
    _storeBusinessDayCache[_currentStoreCode] = start;
    unawaited(invalidateDailySalesCache(storeCode: _currentStoreCode));
  }

  Future<void> updateStoreShiftDifferenceSetting(bool allow, {String? storeCode}) async {
    final targetRef = storeCode != null && storeCode.isNotEmpty
        ? _root.child('stores').child(storeCode).child('storeInfo')
        : storeInfoRef;
    await targetRef.update({'allowStaffViewShiftDifference': allow});
  }

  // ==================== ALL STORES ====================
  Stream<List<StoreInfoModel>> storesStream() {
    return storeInfoRef.onValue.map<List<StoreInfoModel>>((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) {
        return [StoreInfoModel(storeCode: _currentStoreCode, storeName: 'POS Trạm - $_currentStoreCode')];
      }
      final sInfo = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
      return [StoreInfoModel.fromMap(sInfo, _currentStoreCode)];
    }).handleError((_) => [StoreInfoModel(storeCode: _currentStoreCode, storeName: 'POS Trạm - $_currentStoreCode')]);
  }

  Future<List<StoreInfoModel>> getAllStores() async {
    final fallback = [StoreInfoModel(storeCode: _currentStoreCode, storeName: 'POS Trạm - $_currentStoreCode')];
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (uid.isEmpty) return fallback;
      // Các cửa hàng tài khoản này thuộc về (userIndex do máy chủ ghi, chỉ đọc được của chính mình)
      final idx = await queryOnce(_root.child('userIndex').child(uid), timeout: const Duration(seconds: 6));
      final codes = <String>[];
      if (idx.exists && idx.value is Map) {
        (idx.value as Map).forEach((k, v) {
          if (v == true) codes.add(k.toString().toUpperCase());
        });
      }
      final read = <String, StoreInfoModel?>{};
      await Future.wait(codes.map((code) async {
        try {
          final snap = await queryOnce(_root.child('stores').child(code).child('storeInfo'), timeout: const Duration(seconds: 6));
          read[code] = snap.exists && snap.value is Map
              ? StoreInfoModel.fromMap(Map<dynamic, dynamic>.from(snap.value as Map), code)
              : StoreInfoModel(storeCode: code, storeName: 'POS Trạm - $code');
        } on TimeoutException {
          // Mạng chậm (vừa mở lại app…) → vẫn là cửa hàng của tài khoản, chỉ chưa có tên
          read[code] = StoreInfoModel(storeCode: code, storeName: 'POS Trạm - $code');
        } catch (_) {
          read[code] = null; // bị từ chối (đã bị khóa ở cửa hàng đó) → bỏ
        }
      }));
      return pickMyStores(codes, read, _currentStoreCode);
    } catch (_) {
      return fallback;
    }
  }

  /// Danh sách cửa hàng của tài khoản: theo userIndex ([codes]), bỏ cửa hàng bị từ chối đọc (read[code] == null),
  /// LUÔN giữ cửa hàng đang mở. Không bao giờ tự đổi cửa hàng đang dùng — trước đây khi mở lại app mạng chậm, đọc tên
  /// cửa hàng hiện tại quá 4 giây là app lặng lẽ chuyển dữ liệu sang cửa hàng khác (tiêu đề vẫn ghi cửa hàng cũ) → không
  /// thấy ca đang mở, phải đổi cửa hàng qua lại mới hết.
  @visibleForTesting
  static List<StoreInfoModel> pickMyStores(List<String> codes, Map<String, StoreInfoModel?> read, String currentStoreCode) {
    final cur = currentStoreCode.toUpperCase().trim();
    final out = <String, StoreInfoModel>{};
    for (final c in ([...codes]..sort())) {
      final code = c.toUpperCase().trim();
      if (code.isEmpty) continue;
      final info = read[c] ?? read[code];
      if (info != null) {
        out[code] = info;
      } else if (code == cur) {
        out[code] = StoreInfoModel(storeCode: code, storeName: 'POS Trạm - $code');
      }
    }
    if (cur.isNotEmpty && !out.containsKey(cur)) {
      out[cur] = StoreInfoModel(storeCode: cur, storeName: 'POS Trạm - $cur');
    }
    final list = out.values.toList()..sort((a, b) => a.storeCode.compareTo(b.storeCode));
    return list;
  }

  /// Chi nhánh tài khoản này được XEM BÁO CÁO — xét quyền theo vai trò Ở TỪNG chi nhánh (vd Quản lý TRAM01 nhưng chỉ
  /// là Nhân viên TRAM05 → không xem được báo cáo TRAM05), không lấy quyền của chi nhánh đang mở.
  Future<List<StoreInfoModel>> getReportableStores() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final stores = await getAllStores();
    if (uid.isEmpty) return const <StoreInfoModel>[];
    final checked = await Future.wait(stores.map((s) async {
      try {
        final parts = await Future.wait([
          _root.child('stores').child(s.storeCode).child('users').child(uid).get().timeout(const Duration(seconds: 4)),
          _root.child('stores').child(s.storeCode).child('roles').get().timeout(const Duration(seconds: 4)),
        ]);
        final u = parts[0];
        if (!u.exists || u.value is! Map) return null;
        final profile = UserModel.fromMap(Map<dynamic, dynamic>.from(u.value as Map), uid);
        if (!profile.isActive) return null;
        final roles = <RoleModel>[];
        final r = parts[1].value;
        if (r is Map) {
          r.forEach((k, v) {
            if (v is Map) roles.add(RoleModel.fromMap(Map<dynamic, dynamic>.from(v), k.toString()));
          });
        }
        final ok = profile.isOwner ||
            profile.isManager ||
            profile.isStoreOwner(s.ownerId) ||
            profile.can(AppPermissions.viewReports, roles, s.ownerId);
        return ok ? s : null;
      } catch (_) {
        return null; // không đọc được hồ sơ / vai trò → không cho xem
      }
    }));
    return checked.whereType<StoreInfoModel>().toList();
  }

  // ==================== STORE INITIALIZATION & SEEDER ====================
  Future<bool> checkStoreExists(String code) async {
    try {
      final snap = await _root.child('stores').child(code.toUpperCase().trim()).get().timeout(const Duration(seconds: 2));
      return snap.exists && snap.value != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> initializeDefaultStoreData(String storeCode, String storeName) async {
    final code = storeCode.toUpperCase().trim();
    if (_onSwitchStore != null) {
      _onSwitchStore(code);
    }

    try {
      final info = StoreInfoModel(
        storeCode: code,
        storeName: storeName,
        address: 'Đà Lạt, Lâm Đồng',
        phone: '0987654321',
        wifiName: 'Tram_WiFi_Free',
        bankId: 'MB',
        allowStackPromotions: true,
        defaultVatRate: 0.0,
      );
      await storeRef.child('storeInfo').set(info.toMap()).timeout(const Duration(seconds: 2));

      for (final t in SeedData.defaultTables) {
        storeRef.child('tables').child(t.firebaseKey).set(t.toMap()).catchError((_) {});
      }
      for (final p in SeedData.defaultProducts) {
        final key = p.name.replaceAll(RegExp(r'[.#$\[\]]'), '_');
        storeRef.child('products').child(key).set(p.toMap()).catchError((_) {});
      }
      for (final c in SeedData.defaultCategories) {
        storeRef.child('categories').child(c.name).set({'name': c.name}).catchError((_) {});
      }
      for (final z in SeedData.defaultZones) {
        storeRef.child('zones').child(z.name).set({'name': z.name}).catchError((_) {});
      }
    } catch (_) {}
  }

  // ==================== AUDIT LOGS ====================
  /// ĐỦ mọi thao tác trong khoảng [fromMs, toMs] (theo timestamp), mới nhất trước — cho màn Giám sát khi chọn khoảng ngày
  Future<List<AuditLogModel>> auditLogsInRange(int fromMs, int toMs) async {
    final snap = await queryOnce(auditLogsRef.orderByChild('timestamp').startAt(fromMs).endAt(toMs), timeout: const Duration(seconds: 20));
    final list = <AuditLogModel>[];
    final v = snap.value;
    if (v is Map) {
      v.forEach((k, e) {
        if (e is Map) {
          try {
            list.add(AuditLogModel.fromMap(Map<dynamic, dynamic>.from(e), logId: k.toString()));
          } catch (_) {}
        }
      });
    }
    list.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return list;
  }

  Stream<List<AuditLogModel>> auditLogsStream() {
    return Stream<List<AuditLogModel>>.multi((controller) {
      // 150 thao tác MỚI NHẤT theo thời gian. Trước đây limitToLast theo KHÓA: app ghi khóa '-O…' (push), web ghi
      // 'log_…' / 'LOG_…' → khóa web luôn xếp sau nên 150 mục chỉ toàn thao tác web cũ, mất hết thao tác trên app.
      final sub = auditLogsRef.orderByChild('timestamp').limitToLast(150).onValue.listen(
        (event) {
          if (controller.isClosed) return;
          if (!event.snapshot.exists || event.snapshot.value == null || event.snapshot.value is! Map) {
            controller.add(<AuditLogModel>[]);
            return;
          }
          final map = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
          final list = <AuditLogModel>[];
          map.forEach((k, v) {
            if (v is Map) {
              try {
                list.add(AuditLogModel.fromMap(Map<dynamic, dynamic>.from(v), logId: k.toString()));
              } catch (_) {}
            }
          });
          list.sort((a, b) => b.timestamp.compareTo(a.timestamp));
          controller.add(list);
        },
        onError: (_) {
          if (!controller.isClosed) controller.add(<AuditLogModel>[]);
        },
      );
      controller.onCancel = () => sub.cancel();
    }, isBroadcast: true);
  }

  Future<void> logAction(AuditLogModel log) async {
    try {
      final key = auditLogsRef.push().key ?? DateTime.now().millisecondsSinceEpoch.toString();
      final map = log.toMap();
      map['storeCode'] ??= _currentStoreCode;
      await auditLogsRef.child(key).set(map);
    } catch (_) {}
  }

  // ==================== KIOTVIET CASH SHIFT (QUẢN LÝ KÉT TIỀN CA) ====================
  /// Danh sách ca đã lọc theo tài khoản (nhân viên: chỉ ca của mình; chủ/quản lý: tất cả).
  List<CashShiftModel>? get cachedCashShiftsList =>
      _cachedCashShiftsList == null ? null : scopeVisibleShifts(_cachedCashShiftsList!);

  Stream<List<CashShiftModel>> cashShiftsStream() {
    if (_cachedCashShiftsStream != null && _cachedCashShiftsStoreCode == _currentStoreCode) {
      return _cachedCashShiftsStream!;
    }
    _cachedCashShiftsStoreCode = _currentStoreCode;
    _underlyingCashShiftsSub?.cancel();
    // Luồng của cửa hàng trước (đổi cửa hàng rồi vẫn chạy ngầm, widget cũ còn giữ) KHÔNG được ghi đè danh sách ca /
    // bản nhớ ca đang mở của cửa hàng hiện tại — trước đây ghi đè làm mất ca đang mở sau khi đổi cửa hàng qua lại.
    final code = _currentStoreCode;
    bool live() => code == _currentStoreCode;

    final rawStream = cashShiftsRef.orderByChild('openedAt').limitToLast(100).onValue.map<List<CashShiftModel>>((event) {
      final list = (!event.snapshot.exists || event.snapshot.value == null)
          ? <CashShiftModel>[]
          : _parseShifts(event.snapshot.value);
      if (!live()) return list; // luồng của cửa hàng trước: không đụng bộ nhớ ca hiện tại
      _cachedCashShiftsList = list;
      _cachedCashShiftsStoreCode = code;
      if (list.any((s) => s.id == _optimisticOpenShift?.id)) _optimisticOpenShift = null;
      _syncLocalOpenShift();
      return list;
    });

    final broadcast = rawStream.asBroadcastStream();
    _underlyingCashShiftsSub = broadcast.listen((list) {
      if (live()) _cachedCashShiftsList = list;
    }, onError: (_) {});

    _cachedCashShiftsStream = Stream<List<CashShiftModel>>.multi((controller) {
      // Replay ngay lập tức dữ liệu cache nếu có cho listener mới (tránh việc listener mới bị kẹt không nhận được dữ liệu ban đầu)
      if (_cachedCashShiftsList != null && _cachedCashShiftsStoreCode == _currentStoreCode) {
        controller.add(scopeVisibleShifts(_cachedCashShiftsList!));
      }
      final sub = broadcast.listen(
        (data) => controller.add(scopeVisibleShifts(data)),
        onError: (_) => controller.add(scopeVisibleShifts(_cachedCashShiftsList ?? const <CashShiftModel>[])),
        onDone: () => controller.close(),
      );
      controller.onCancel = () {
        sub.cancel();
      };
    }, isBroadcast: true);

    return _cachedCashShiftsStream!;
  }

  List<CashShiftModel> _parseShifts(Object? value) {
    final list = <CashShiftModel>[];
    if (value is Map) {
      Map<dynamic, dynamic>.from(value).forEach((k, v) {
        if (v is Map) {
          try {
            final s = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(v), k.toString());
            if (s.openedAt > 0) list.add(s);
          } catch (_) {}
        }
      });
    } else if (value is List) {
      for (int i = 0; i < value.length; i++) {
        final v = value[i];
        if (v is Map) {
          try {
            final s = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(v), (v['id'] ?? i).toString());
            if (s.openedAt > 0) list.add(s);
          } catch (_) {}
        }
      }
    }
    list.sort((a, b) => b.openedAt.compareTo(a.openedAt));
    return list;
  }

  Future<List<CashShiftModel>> getRecentCashShifts({int limit = 50, bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _cachedCashShiftsList != null &&
        _cachedCashShiftsList!.isNotEmpty &&
        _cachedCashShiftsStoreCode == _currentStoreCode) {
      return scopeVisibleShifts(_cachedCashShiftsList!);
    }
    try {
      // Lấy dư để sau khi lọc theo tài khoản vẫn đủ ca của chính họ
      final snap = await queryOnce(cashShiftsRef.limitToLast(limit * 4), timeout: const Duration(seconds: 4));
      if (!snap.exists || snap.value == null) {
        if (_cachedCashShiftsStoreCode == _currentStoreCode && _cachedCashShiftsList != null) {
          return scopeVisibleShifts(_cachedCashShiftsList!);
        }
        return <CashShiftModel>[];
      }
      final list = _parseShifts(snap.value);
      _cachedCashShiftsList = list;
      _cachedCashShiftsStoreCode = _currentStoreCode;
      _syncLocalOpenShift();
      return scopeVisibleShifts(list);
    } catch (_) {
      return scopeVisibleShifts(_cachedCashShiftsList ?? <CashShiftModel>[]);
    }
  }

  /// Ca đang mở của TÀI KHOẢN HIỆN TẠI (null nếu tài khoản này chưa mở ca, dù người khác đang có ca mở).
  Future<CashShiftModel?> getCurrentOpenShift({bool forceRefresh = false}) async {
    await _localOpenShift.load();
    final cached = activeShiftCache;
    if (!forceRefresh && cached != null && cached.isOpen) return cached;
    final id = shiftIdentity;
    try {
      final code = _currentStoreCode;
      // settle: sự kiện đầu tiên đến ngay thường là bản lưu tạm trên máy → chờ thêm chút cho bản từ máy chủ
      final snap = await queryOnce(cashShiftsRef.limitToLast(300),
          timeout: const Duration(seconds: 5), settle: const Duration(milliseconds: 1200));
      if (code != _currentStoreCode) return activeShiftCache; // đã đổi cửa hàng trong lúc đọc
      final all = (!snap.exists || snap.value == null) ? <CashShiftModel>[] : _parseShifts(snap.value);
      // Cập nhật bản sao thô để activeShiftCache/lọc dùng được ngay
      _cachedCashShiftsList = all;
      _cachedCashShiftsStoreCode = _currentStoreCode;
      _syncLocalOpenShift();
      final own = findOwnOpenShift(all, uid: id.uid, username: id.username);
      if (own != null && own.storeCode.isNotEmpty && own.storeCode != _currentStoreCode) return null;
      return own ?? activeShiftCache;
    } catch (_) {
      final c = activeShiftCache;
      return (c != null && c.isOpen) ? c : null;
    }
  }

  /// Mở ca. Trả về ca đang dùng: chính [shift], hoặc ca ĐANG MỞ CÙNG NGÀY KINH DOANH của tài khoản ở cửa hàng này nếu đã
  /// có (máy vừa mở lại chưa nhận ra ca → nhân viên bấm "Mở ca" lần nữa: tiếp tục ca cũ, KHÔNG đóng ca cũ / tách doanh số).
  Future<CashShiftModel> openCashShift(CashShiftModel shift) async {
    final id = shiftIdentity;
    if (shift.staffUid.isEmpty || (id.uid.isNotEmpty && shift.staffUid != id.uid)) {
      throw Exception('Ca phải được mở bởi chính tài khoản đang đăng nhập');
    }
    final existing = await _findSameDayOwnOpenShift(shift);
    if (existing != null) {
      _optimisticOpenShift = existing;
      _localOpenShift.save(existing, id.uid.isNotEmpty ? id.uid : existing.staffUid);
      if (_cachedCashShiftsList != null) {
        _cachedCashShiftsList = [existing, ..._cachedCashShiftsList!.where((s) => s.id != existing.id)];
      }
      return existing;
    }
    // Nhân viên xoay ca nhiều cửa hàng: phải chốt ca đang mở ở cửa hàng khác trước khi mở ca mới
    await _assertNoOpenShiftElsewhere(shift);
    _optimisticOpenShift = shift;
    _localOpenShift.save(shift, id.uid.isNotEmpty ? id.uid : shift.staffUid);
    if (_cachedCashShiftsList != null) {
      _cachedCashShiftsList = [shift, ..._cachedCashShiftsList!.where((s) => s.id != shift.id)];
    }
    try {
      // Mỗi tài khoản 1 ca: đóng ca CŨ CÒN TREO của CHÍNH tài khoản này (không đụng ca người khác)
      final snap = await queryOnce(cashShiftsRef.limitToLast(300), timeout: const Duration(seconds: 3));
      if (snap.exists && snap.value != null) {
        for (final s in _parseShifts(snap.value)) {
          if (s.isOpen && s.id != shift.id && shiftOwnedBy(s, uid: shift.staffUid, username: shift.staffUsername)) {
            await cashShiftsRef.child(s.id).update({
              'status': 'CLOSED',
              'closedAt': shift.openedAt,
              'staffUid': shift.staffUid,
            }).catchError((_) {});
          }
        }
      }
    } catch (_) {}
    // Lỗi ghi ca được ném ra cho UI (mất mạng: dữ liệu giữ cục bộ, tự đồng bộ)
    await _awaitWrite(cashShiftsRef.child(shift.id).set(shift.toMap()), 'mở ca ${shift.shiftCode}');
    logAction(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: shift.staffUsername,
      userFullName: shift.staffFullName,
      userRole: 'CASHIER',
      action: 'OPEN_SHIFT',
      targetType: 'SHIFT',
      targetId: shift.shiftCode,
      details: 'Mở ca bán hàng ${shift.shiftCode}, tiền đầu ca: ${shift.initialCash}đ',
    ));
    return shift;
  }

  /// Ca đang mở của chính tài khoản ở cửa hàng hiện tại, mở trong CÙNG ngày kinh doanh với [shift] (đọc máy chủ, chờ
  /// thêm bản từ máy chủ sau bản lưu tạm). Không đọc được → null (mở ca như thường).
  Future<CashShiftModel?> _findSameDayOwnOpenShift(CashShiftModel shift) async {
    try {
      final snap = await queryOnce(cashShiftsRef.orderByChild('staffUid').equalTo(shift.staffUid),
          timeout: const Duration(seconds: 4), settle: const Duration(milliseconds: 1200));
      final list = snap.exists && snap.value != null ? _parseShifts(snap.value) : <CashShiftModel>[];
      return sameDayOpenShift(list, shift, _currentStoreCode, BusinessDay.startMinutes);
    } catch (_) {
      return null;
    }
  }

  /// Ca đang mở của chủ [shift] ở [storeCode], cùng ngày kinh doanh với [shift] (mới nhất), khác [shift].
  @visibleForTesting
  static CashShiftModel? sameDayOpenShift(List<CashShiftModel> list, CashShiftModel shift, String storeCode, int dayStartMinutes) {
    final day = BusinessDay.dateOf(shift.openedAt, dayStartMinutes);
    CashShiftModel? best;
    for (final s in list) {
      if (s.id == shift.id || !s.isOpen) continue;
      if (!shiftOwnedBy(s, uid: shift.staffUid, username: shift.staffUsername)) continue;
      if (s.storeCode.isNotEmpty && storeCode.isNotEmpty && s.storeCode != storeCode) continue;
      if (BusinessDay.dateOf(s.openedAt, dayStartMinutes) != day) continue;
      if (best == null || s.openedAt > best.openedAt) best = s;
    }
    return best;
  }

  /// Chờ có kết nối máy chủ (tối đa [max]) — true nếu đã kết nối
  Future<bool> awaitServerConnection({Duration max = const Duration(seconds: 6)}) => _awaitServerConnection(max: max);

  /// Ném lỗi nếu CHÍNH tài khoản đang có ca mở ở cửa hàng khác (đọc userIndex rồi cash_shifts theo staffUid).
  /// Mất mạng / không đọc được cửa hàng nào đó → bỏ qua (không chặn bán hàng).
  Future<void> _assertNoOpenShiftElsewhere(CashShiftModel shift) async {
    try {
      final idx = await _root.child('userIndex').child(shift.staffUid).get().timeout(const Duration(seconds: 4));
      final v = idx.value;
      if (v is! Map) return;
      final here = _currentStoreCode.toUpperCase().trim();
      for (final e in v.entries) {
        final code = e.key.toString().toUpperCase().trim();
        if (e.value != true || code == here) continue;
        try {
          final snap = await queryOnce(
              _root.child('stores').child(code).child('cash_shifts').orderByChild('staffUid').equalTo(shift.staffUid),
              timeout: const Duration(seconds: 4));
          for (final s in _parseShifts(snap.value)) {
            if (s.isOpen) {
              throw _OpenShiftElsewhere('Bạn đang có ca ${s.shiftCode} tại cửa hàng $code chưa chốt. Hãy chốt ca đó trước khi mở ca mới.');
            }
          }
        } on _OpenShiftElsewhere {
          rethrow;
        } catch (_) {
          // cửa hàng không đọc được / mất mạng → bỏ qua
        }
      }
    } on _OpenShiftElsewhere catch (e) {
      throw Exception(e.message);
    } catch (_) {}
  }

  /// Chờ server xác nhận ghi; quá thời gian (mất mạng) thì coi như đã xếp hàng đồng bộ,
  /// lỗi thật (VD: permission-denied) được ném ra.
  Future<void> _awaitWrite(Future<void> write, String what) async {
    try {
      await write.timeout(const Duration(seconds: 6));
    } on TimeoutException {
      unawaited(write.catchError((Object e) => _logSyncFailure(what, e)));
    } catch (e) {
      throw Exception('Không lưu được $what: $e');
    }
  }

  void _logSyncFailure(String what, Object e) {
    logAction(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: 'system',
      userFullName: 'Hệ thống',
      userRole: 'SYSTEM',
      action: 'SYNC_WRITE_FAILED',
      targetType: 'SHIFT',
      targetId: what,
      details: 'Ghi "$what" thất bại: $e',
      isSuspicious: true,
    ));
  }

  /// Cộng dồn số liệu ca bằng transaction (nhiều máy cùng ca không ghi đè nhau).
  /// Trả về ca sau khi cập nhật (null nếu ca không tồn tại / chưa xác nhận do mất mạng).
  Future<CashShiftModel?> _incrementShift(
    String shiftId, {
    int cash = 0,
    int qr = 0,
    int card = 0,
    int cashIn = 0,
    int cashOut = 0,
    required String what,
  }) async {
    final fut = cashShiftsRef.child(shiftId).runTransaction((Object? current) {
      if (current == null) return Transaction.success(null);
      final m = Map<String, dynamic>.from(current as Map);
      int add(String k, int d) {
        final v = ((m[k] as num?)?.toInt() ?? 0) + d;
        return v < 0 ? 0 : v;
      }
      m['totalCashSales'] = add('totalCashSales', cash);
      m['totalQrSales'] = add('totalQrSales', qr);
      m['totalCardSales'] = add('totalCardSales', card);
      m['cashIn'] = add('cashIn', cashIn);
      m['cashOut'] = add('cashOut', cashOut);
      return Transaction.success(m);
    });
    try {
      final res = await fut.timeout(const Duration(seconds: 6));
      final v = res.snapshot.value;
      if (!res.committed || v == null) return null;
      final updated = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(v as Map), shiftId);
      if (_optimisticOpenShift?.id == shiftId) _optimisticOpenShift = updated.isOpen ? updated : null;
      if (_cachedCashShiftsList != null) {
        _cachedCashShiftsList = _cachedCashShiftsList!.map((s) => s.id == shiftId ? updated : s).toList();
      }
      return updated;
    } on TimeoutException {
      unawaited(fut.then((_) {}, onError: (Object e) => _logSyncFailure(what, e)));
      return null;
    }
  }

  Future<void> recordCashShiftSale({
    required int cashAmount,
    required int qrAmount,
    required int cardAmount,
    String? shiftId,
  }) async {
    final targetId = shiftId ?? (activeShiftCache ?? await getCurrentOpenShift())?.id;
    if (targetId == null) return;
    try {
      await _incrementShift(targetId,
          cash: cashAmount, qr: qrAmount, card: cardAmount, what: 'doanh số ca $targetId');
    } catch (e) {
      _logSyncFailure('doanh số ca $targetId (+$cashAmount TM, +$qrAmount QR, +$cardAmount thẻ)', e);
      rethrow;
    }
  }

  Future<void> addCashShiftAdjustment({
    required String shiftId,
    required int amount,
    required bool isCashIn,
    required String reason,
  }) async {
    await _incrementShift(
      shiftId,
      cashIn: isCashIn ? amount : 0,
      cashOut: isCashIn ? 0 : amount,
      what: '${isCashIn ? "nộp" : "chi"} $amount ca $shiftId',
    );
  }

  /// Chốt ca. Chỉ CHỦ CA được chốt; người có VIEW_ALL_SHIFTS (chủ/quản lý) được đóng bắt buộc ca
  /// của tài khoản khác (có ghi nhật ký kiểm toán FORCE_CLOSE_SHIFT).
  /// [writeTotals]: ghi luôn doanh số của [shift] (đã tính lại từ hóa đơn, vd loại đơn hủy mà máy hủy không trừ được).
  Future<void> closeCashShift(CashShiftModel shift, int actualCash, String notes, {bool writeTotals = false}) async {
    final id = shiftIdentity;
    final isOwnerOfShift = shiftOwnedBy(shift, uid: id.uid, username: id.username);
    if (!isOwnerOfShift && !id.canViewAll) {
      throw Exception('Bạn không thể chốt ca của tài khoản khác');
    }
    final forced = !isOwnerOfShift;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_optimisticOpenShift?.id == shift.id) _optimisticOpenShift = null;
    _localOpenShift.clear(shiftId: shift.id);
    shift.status = 'CLOSED';
    shift.closedAt = nowMs;
    shift.actualCash = actualCash;
    shift.difference = actualCash - shift.expectedCash;
    shift.notes = notes;
    if (_cachedCashShiftsList != null) {
      _cachedCashShiftsList = _cachedCashShiftsList!.map((s) => s.id == shift.id ? shift : s).toList();
    }
    // Chỉ cập nhật các trường chốt ca (không ghi đè doanh số do máy khác cộng dồn)
    await _awaitWrite(
      cashShiftsRef.child(shift.id).update({
        'status': shift.status,
        'closedAt': shift.closedAt,
        'actualCash': shift.actualCash,
        'difference': shift.difference,
        'notes': shift.notes,
        if (writeTotals) 'totalCashSales': shift.totalCashSales,
        if (writeTotals) 'totalQrSales': shift.totalQrSales,
        if (writeTotals) 'totalCardSales': shift.totalCardSales,
        if (forced) 'forceClosedByUid': id.uid,
        if (forced) 'forceClosedByUsername': id.username,
      }),
      'chốt ca ${shift.shiftCode}',
    );
    logAction(AuditLogModel(
      timestamp: nowMs,
      username: forced ? id.username : shift.staffUsername,
      userFullName: forced ? id.username : shift.staffFullName,
      userRole: forced ? 'MANAGER' : 'CASHIER',
      action: forced ? 'FORCE_CLOSE_SHIFT' : 'CLOSE_SHIFT',
      targetType: 'SHIFT',
      targetId: shift.shiftCode,
      details: forced
          ? 'Đóng bắt buộc ca ${shift.shiftCode} của ${shift.staffUsername}: Doanh số ${shift.totalRevenue}đ, Lệch: ${shift.difference}đ'
          : 'Chốt ca ${shift.shiftCode}: Doanh số ${shift.totalRevenue}đ, Lệch: ${shift.difference}đ',
      isSuspicious: forced,
    ));
  }

  /// HỦY / XÓA HÓA ĐƠN ĐÃ THANH TOÁN: trừ tiền ở ĐÚNG CA ĐÃ THU TIỀN hóa đơn (nhân viên thu tiền), dù Chủ / Quản lý
  /// hủy hộ — tiền mặt trừ tiền mặt, chuyển khoản trừ chuyển khoản, hỗn hợp tách đúng từng phần (billShiftPortions).
  /// Ca đó đã chốt / không tìm thấy / không ghi được: không sửa ca cũ; phần TIỀN MẶT hoàn cho khách ghi thành khoản CHI
  /// của ca đang mở của người hủy (tiền ra từ két hiện tại). Không bao giờ ném lỗi; trả về mô tả cho nhật ký.
  Future<String> reverseBillFromShift(BillModel bill) async {
    final p = billShiftPortions(bill);
    if (p.cash + p.qr + p.card <= 0) return 'không có tiền cần trừ ở ca';
    CashShiftModel? target;
    try {
      final sid = (bill.shiftId ?? '').trim();
      if (sid.isNotEmpty) {
        final snap = await cashShiftsRef.child(sid).get().timeout(const Duration(seconds: 5));
        if (snap.exists && snap.value is Map) {
          target = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(snap.value as Map), sid);
        }
      }
      if (target == null) {
        final billTime = bill.reportTimeMs > 0 ? bill.reportTimeMs : bill.createdAt;
        final Query q = billTime > 0
            ? cashShiftsRef
                .orderByChild('openedAt')
                .startAt((billTime - 48 * 3600 * 1000).toDouble())
                .endAt((billTime + 2 * 3600 * 1000).toDouble())
            : cashShiftsRef.orderByChild('openedAt').limitToLast(100);
        final snap = await queryOnce(q, timeout: const Duration(seconds: 5));
        target = findBillShift(bill, snap.exists && snap.value != null ? _parseShifts(snap.value) : const <CashShiftModel>[]);
      }
    } catch (_) {
      target = null;
    }

    final money = '${p.cash > 0 ? "TM ${p.cash}đ " : ""}${p.qr > 0 ? "CK ${p.qr}đ " : ""}${p.card > 0 ? "thẻ ${p.card}đ" : ""}'.trim();
    String why;
    if (target != null && target.isOpen) {
      bool? done;
      try {
        done = await _decrementOpenShift(target.id, cash: p.cash, qr: p.qr, card: p.card, what: 'trừ HĐ ${bill.billCode} khỏi ca ${target.shiftCode}');
      } catch (_) {
        done = false; // vd nhân viên không có quyền ghi ca của người khác
      }
      // null = mất mạng, lệnh trừ vẫn chờ gửi → không ghi thêm khoản chi (tránh trừ 2 lần)
      if (done != false) return 'trừ $money khỏi ca ${target.shiftCode} (${target.staffFullName.isNotEmpty ? target.staffFullName : target.staffUsername})';
      why = 'không ghi được ca ${target.shiftCode}';
    } else {
      why = target == null ? 'không tìm thấy ca đã thu tiền' : 'ca ${target.shiftCode} đã chốt';
    }
    if (p.cash <= 0) return '$why — không có tiền mặt cần hoàn từ két';
    final own = activeShiftCache ?? await getCurrentOpenShift();
    if (own == null || !own.isOpen || own.id == target?.id) return '$why — người hủy không có ca mở, chưa ghi khoản chi ${p.cash}đ';
    try {
      await _incrementShift(own.id, cashOut: p.cash, what: 'chi hoàn tiền HĐ ${bill.billCode} ca ${own.id}');
      return '$why — ghi CHI hoàn tiền ${p.cash}đ vào ca ${own.shiftCode}';
    } catch (e) {
      _logSyncFailure('chi hoàn tiền HĐ ${bill.billCode} (${p.cash}đ) ca ${own.id}', e);
      return '$why — lỗi ghi khoản chi ${p.cash}đ';
    }
  }

  /// Trừ doanh số ở ca CHƯA CHỐT (transaction; ca đã chốt → hủy giao dịch). true: đã trừ; false: ca đã chốt / không có;
  /// null: mất mạng (lệnh vẫn chờ gửi).
  Future<bool?> _decrementOpenShift(String shiftId, {required int cash, required int qr, required int card, required String what}) async {
    final fut = cashShiftsRef.child(shiftId).runTransaction((Object? current) {
      if (current == null) return Transaction.success(null);
      final m = Map<String, dynamic>.from(current as Map);
      if ((m['status']?.toString().toUpperCase() ?? '') == 'CLOSED' || m['closedAt'] != null) return Transaction.abort();
      int sub(String k, int d) {
        final v = ((m[k] as num?)?.toInt() ?? 0) - d;
        return v < 0 ? 0 : v;
      }
      m['totalCashSales'] = sub('totalCashSales', cash);
      m['totalQrSales'] = sub('totalQrSales', qr);
      m['totalCardSales'] = sub('totalCardSales', card);
      return Transaction.success(m);
    });
    try {
      final res = await fut.timeout(const Duration(seconds: 6));
      final v = res.snapshot.value;
      if (!res.committed || v == null) return false;
      final updated = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(v as Map), shiftId);
      if (_optimisticOpenShift?.id == shiftId) _optimisticOpenShift = updated.isOpen ? updated : null;
      if (_cachedCashShiftsList != null) {
        _cachedCashShiftsList = _cachedCashShiftsList!.map((s) => s.id == shiftId ? updated : s).toList();
      }
      return true;
    } on TimeoutException {
      unawaited(fut.then((_) {}, onError: (Object e) => _logSyncFailure(what, e)));
      return null;
    }
  }

  // ==================== KIOTVIET CUSTOMER LOYALTY (CRM) ====================
  Future<KmtCustomerModel?> lookupCustomer(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return null;
    final normalizedPhone = clean.replaceAll(RegExp(r'[^0-9]'), '');

    try {
      // 1. Tra cứu Firestore kmt_customers (Hệ sinh thái Khuyến Mãi Trạm)
      if (useFirestoreCustomers) {
      try {
        // A. Tra cứu theo so_dien_thoai
        if (normalizedPhone.isNotEmpty) {
          final phoneSnap = await FirebaseFirestore.instance
              .collection('kmt_customers')
              .where('so_dien_thoai', isEqualTo: normalizedPhone)
              .limit(1)
              .get()
              .timeout(const Duration(seconds: 2));
          if (phoneSnap.docs.isNotEmpty) {
            final doc = phoneSnap.docs.first;
            return await _preferRtdb(KmtCustomerModel.fromMap(doc.data(), doc.id));
          }

          final legacyPhoneSnap = await FirebaseFirestore.instance
              .collection('kmt_customers')
              .where('phone', isEqualTo: clean)
              .limit(1)
              .get()
              .timeout(const Duration(seconds: 2));
          if (legacyPhoneSnap.docs.isNotEmpty) {
            final doc = legacyPhoneSnap.docs.first;
            return await _preferRtdb(KmtCustomerModel.fromMap(doc.data(), doc.id));
          }
        }

        // B. Tra cứu theo ma_khach_hang (Doc ID hoặc field)
        final docSnap = await FirebaseFirestore.instance
            .collection('kmt_customers')
            .doc(clean.toUpperCase())
            .get()
            .timeout(const Duration(seconds: 2));
        if (docSnap.exists && docSnap.data() != null) {
          return await _preferRtdb(KmtCustomerModel.fromMap(docSnap.data()!, docSnap.id));
        }

        final codeSnap = await FirebaseFirestore.instance
            .collection('kmt_customers')
            .where('ma_khach_hang', isEqualTo: clean.toUpperCase())
            .limit(1)
            .get()
            .timeout(const Duration(seconds: 2));
        if (codeSnap.docs.isNotEmpty) {
          final doc = codeSnap.docs.first;
          return await _preferRtdb(KmtCustomerModel.fromMap(doc.data(), doc.id));
        }
      } catch (_) {}
      }

      // 2. Tra cứu dự phòng từ RTDB stores/{storeCode}/customers
      final snap = await customersRef.get().timeout(const Duration(seconds: 2));
      if (snap.exists && snap.value != null) {
        final map = Map<dynamic, dynamic>.from(snap.value as Map);
        for (final entry in map.entries) {
          final c = KmtCustomerModel.fromMap(Map<dynamic, dynamic>.from(entry.value), entry.key.toString());
          if (c.phone == clean ||
              (normalizedPhone.isNotEmpty && c.phone.replaceAll(RegExp(r'[^0-9]'), '') == normalizedPhone) ||
              c.code.toLowerCase() == clean.toLowerCase()) {
            return c;
          }
        }
      }

      // 3. Nếu thuộc chuỗi 4 cửa hàng Trạm và chưa có ở chi nhánh này, tra cứu ở các chi nhánh Trạm khác
      const tramChain = ['TRAM01', 'TRAM02', 'TRAM03', 'TRAM04'];
      if (tramChain.contains(_currentStoreCode)) {
        for (final other in tramChain) {
          if (other == _currentStoreCode) continue;
          try {
            final otherSnap = await _root.child('stores').child(other).child('customers').get().timeout(const Duration(seconds: 2));
            if (otherSnap.exists && otherSnap.value != null) {
              final map = Map<dynamic, dynamic>.from(otherSnap.value as Map);
              for (final entry in map.entries) {
                final c = KmtCustomerModel.fromMap(Map<dynamic, dynamic>.from(entry.value), entry.key.toString());
                if (c.phone == clean ||
                    (normalizedPhone.isNotEmpty && c.phone.replaceAll(RegExp(r'[^0-9]'), '') == normalizedPhone) ||
                    c.code.toLowerCase() == clean.toLowerCase()) {
                  // Tự động đồng bộ sang chi nhánh hiện tại để các lần tra cứu sau tức thì
                  customersRef.child(c.id).set(c.toMap()).catchError((_) {});
                  return c;
                }
              }
            }
          } catch (_) {}
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// RTDB là nguồn chuẩn của điểm: khách tìm thấy trên Firestore mà đã có ở RTDB thì dùng bản RTDB.
  Future<KmtCustomerModel> _preferRtdb(KmtCustomerModel fromFirestore) async {
    try {
      final snap = await customersRef.child(fromFirestore.id).get().timeout(const Duration(seconds: 2));
      if (snap.exists && snap.value is Map) {
        return KmtCustomerModel.fromMap(Map<dynamic, dynamic>.from(snap.value as Map), fromFirestore.id);
      }
    } catch (_) {}
    return fromFirestore;
  }

  static const Set<String> _pointFields = {'diem_hien_tai', 'currentPoints', 'totalPoints'};

  /// Lưu thông tin khách vào RTDB stores/{storeCode}/customers (nguồn chuẩn).
  /// Nếu thuộc chuỗi 4 cửa hàng Trạm (TRAM01-04), đồng bộ sang cả 4 chi nhánh.
  /// - KHÔNG đổi điểm: điểm chỉ thay đổi qua LoyaltyService (thao tác hóa đơn) hoặc Quản lý.
  /// - Khách mới có điểm (lấy từ Firestore) → nhập qua importCustomerToStore để giữ số dư thật.
  Future<void> saveCustomer(KmtCustomerModel customer) async {
    try {
      const tramChain = ['TRAM01', 'TRAM02', 'TRAM03', 'TRAM04'];
      final targetStores = tramChain.contains(_currentStoreCode) ? tramChain : [_currentStoreCode];
      final info = Map<String, dynamic>.from(customer.toMap())..removeWhere((k, _) => _pointFields.contains(k));

      for (final sCode in targetStores) {
        try {
          final ref = _root.child('stores').child(sCode).child('customers').child(customer.id);
          final snap = await ref.get().timeout(const Duration(seconds: 2));
          if (snap.exists) {
            await ref.update(info);
          } else {
            if (customer.currentPoints == 0 && customer.totalPoints == 0) {
              await ref.set(customer.toMap());
            } else {
              await CustomerImportService.importToStore(storeCode: sCode, customerId: customer.id);
              await ref.update(info);
            }
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Khách của chi nhánh (RTDB, điểm là bản sao số dư dùng chung) cho ô "Tìm khách" - nhẹ hơn [getAllCustomers].
  /// Tự động dùng chung khách giữa 4 chi nhánh Trạm (TRAM01, TRAM02, TRAM03, TRAM04).
  Future<List<CustomerCandidate>> getBranchCandidates() async {
    try {
      const tramChain = ['TRAM01', 'TRAM02', 'TRAM03', 'TRAM04'];
      final targetStores = tramChain.contains(_currentStoreCode) ? tramChain : [_currentStoreCode];
      final Map<String, CustomerCandidate> map = {};

      for (final sCode in targetStores) {
        try {
          final snap = await _root.child('stores').child(sCode).child('customers').get().timeout(const Duration(seconds: 2));
          if (snap.value is! Map) continue;
          for (final e in Map<dynamic, dynamic>.from(snap.value as Map).entries) {
            if (e.value is! Map) continue;
            final m = Map<dynamic, dynamic>.from(e.value as Map);
            final c = KmtCustomerModel.fromMap(m, e.key.toString());
            final dedupKey = c.phone.isNotEmpty ? 'p_${c.phone}' : 'id_${c.id}';
            if (!map.containsKey(dedupKey)) {
              int t(Object? v) => v is num ? v.toInt() : 0;
              final last = [t(m['ngay_cap_nhat']), t(m['lastVisitAt']), c.createdAt ?? 0].reduce((a, b) => a > b ? a : b);
              map[dedupKey] = CustomerCandidate(
                id: c.id,
                name: c.fullName,
                phone: c.phone,
                points: c.currentPoints,
                totalPoints: c.totalPoints,
                lastVisitAt: last,
                gender: c.gender,
                birthday: c.birthday,
              );
            }
          }
        } catch (_) {}
      }
      return map.values.toList();
    } catch (_) {
      return [];
    }
  }

  /// Lấy toàn bộ danh sách khách hàng để xem báo cáo CRM và xuất file Excel
  Future<List<KmtCustomerModel>> getAllCustomers() async {
    final Map<String, KmtCustomerModel> map = {};

    // 1. Đọc từ Firestore kmt_customers
    if (useFirestoreCustomers) {
      try {
        final snap = await FirebaseFirestore.instance
            .collection('kmt_customers')
            .get()
            .timeout(const Duration(seconds: 4));
        for (final doc in snap.docs) {
          final c = KmtCustomerModel.fromMap(doc.data(), doc.id);
          map[c.id] = c;
        }
      } catch (_) {}
    }

    // 2. Đọc RTDB (ưu tiên hơn Firestore). Nếu thuộc chuỗi Trạm, gom từ cả 4 chi nhánh
    const tramChain = ['TRAM01', 'TRAM02', 'TRAM03', 'TRAM04'];
    final targetStores = tramChain.contains(_currentStoreCode) ? tramChain : [_currentStoreCode];
    for (final sCode in targetStores) {
      try {
        final snap = await _root.child('stores').child(sCode).child('customers').get().timeout(const Duration(seconds: 2));
        if (snap.exists && snap.value != null) {
          final rawMap = Map<dynamic, dynamic>.from(snap.value as Map);
          for (final entry in rawMap.entries) {
            final id = entry.key.toString();
            // RTDB là nguồn chuẩn của điểm → ghi đè bản Firestore (có thể trễ)
            map[id] = KmtCustomerModel.fromMap(Map<dynamic, dynamic>.from(entry.value), id);
          }
        }
      } catch (_) {}
    }

    final list = map.values.toList();
    list.sort((a, b) => b.currentPoints.compareTo(a.currentPoints));
    return list;
  }

  // ==================== REPORT DATA QUERIES ====================
  static const int _rangeCacheTtlMs = 5 * 60 * 1000;
  static const int _maxRangeCacheEntries = 20;

  final Map<String, ({Object? bills, Object? history})> _legacyRawByStore = {};
  final Map<String, ({int fetchedAtMs, List<BillModel> bills})> _rangeBillsCache = {};
  final Map<String, int> _storeBusinessDayCache = {};

  String _resolveStoreCode(String? storeCode) {
    return (storeCode != null && storeCode.trim().isNotEmpty)
        ? storeCode.trim().toUpperCase()
        : _currentStoreCode;
  }

  DatabaseReference _getStoreBillsRef(String? storeCode) {
    final code = _resolveStoreCode(storeCode);
    return _root.child('stores').child(code).child('bills');
  }

  DatabaseReference _getStoreHistoryRef(String? storeCode) {
    final code = _resolveStoreCode(storeCode);
    return _root.child('stores').child(code).child('history');
  }

  DatabaseReference _getStoreProductsRef(String? storeCode) {
    final code = _resolveStoreCode(storeCode);
    return _root.child('stores').child(code).child('products');
  }

  DatabaseReference _getStoreCashShiftsRef(String? storeCode) {
    final code = _resolveStoreCode(storeCode);
    return _root.child('stores').child(code).child('cash_shifts');
  }

  Future<int> _resolveBusinessDayStartMinutes(String storeCode) async {
    final code = _resolveStoreCode(storeCode);
    if (code == _currentStoreCode) return BusinessDay.startMinutes;
    final info = _lastGoodInfo[code];
    if (info != null) return info.businessDayStartMinute;
    final cached = _storeBusinessDayCache[code];
    if (cached != null) return cached;
    try {
      final snap = await _root
          .child('stores')
          .child(code)
          .child('storeInfo')
          .child('businessDayStartMinute')
          .get()
          .timeout(const Duration(seconds: 2));
      final mins = BusinessDay.normalize(snap.value);
      _storeBusinessDayCache[code] = mins;
      return mins;
    } catch (_) {
      return BusinessDay.startMinutes;
    }
  }

  /// Đọc 1 lần, LỖI / QUÁ GIỜ thì ném lỗi (không trả null như _safeQueryGet): báo cáo theo khoảng ngày không được coi
  /// "đọc hỏng" là "không có hóa đơn" — trước đây mạng chậm quá 8 giây → số / biểu đồ bị ghi đè thành 0đ.
  Future<Object?> _strictQueryGet(Query q, {Duration timeout = const Duration(seconds: 25)}) async {
    // Bản đầu về ngay thường là bộ nhớ đệm trên máy → chờ thêm chút để nhận bản máy chủ
    final snap = await queryOnce(q, timeout: timeout, settle: const Duration(milliseconds: 3000));
    return snap.exists ? snap.value : null;
  }

  /// Đọc hóa đơn theo khoảng THẲNG TỪ MÁY CHỦ (REST, giống web) — không qua bộ nhớ đệm trên máy (xem rtdb_rest_query.dart).
  /// Máy chủ từ chối cách đọc này (mã lỗi HTTP) → dùng listener như trước; lỗi mạng / quá giờ → ném lỗi.
  Future<Object?> _serverRangeGet(
    DatabaseReference ref,
    String orderBy, {
    Object? startAt,
    Object? endAt,
  }) async {
    try {
      return await rtdbRestQuery(ref.path, orderBy: orderBy, startAt: startAt, endAt: endAt);
    } on RtdbRestException catch (e) {
      debugPrint('Đọc REST ${ref.path} theo $orderBy lỗi ${e.statusCode} → dùng listener');
      Query q = ref.orderByChild(orderBy);
      if (startAt != null) q = startAt is num ? q.startAt(startAt.toDouble()) : q.startAt(startAt);
      if (endAt != null) q = endAt is num ? q.endAt(endAt.toDouble()) : q.endAt(endAt);
      return _strictQueryGet(q);
    }
  }

  Future<Object?> _safeQueryGet(Query q, {Duration timeout = const Duration(seconds: 8)}) async {
    try {
      final snap = await queryOnce(q, timeout: timeout, settle: const Duration(milliseconds: 3000));
      return snap.exists ? snap.value : null;
    } catch (_) {
      return null;
    }
  }

  /// Chờ có kết nối máy chủ (tối đa [max]) trước khi đọc 1 lần. Lúc mới mở app, `get()` khi chưa kết nối xong trả về
  /// bộ nhớ tạm trên máy — với truy vấn theo ngày thường là TRỐNG → báo cáo / biểu đồ hiện 0đ tới khi kéo làm mới.
  Future<bool> _awaitServerConnection({Duration max = const Duration(seconds: 6)}) async {
    try {
      return await _root
          .child('.info/connected')
          .onValue
          .map((e) => e.snapshot.value == true)
          .firstWhere((c) => c, orElse: () => false)
          .timeout(max);
    } catch (_) {
      return false;
    }
  }

  /// Đọc 1 lần/chi nhánh các bản ghi hóa đơn cũ không có trường số `timestamp` hợp lệ.
  /// 01/11/2026 00:00 (giờ VN): từ đây mọi hóa đơn app + web đều có `timestamp` số.
  static final int _legacyCutoffMs = DateTime.utc(2026, 10, 31, 17).millisecondsSinceEpoch;

  /// 03/12/2026 00:00 giờ VN: từ đây (đo trên dữ liệu thật 09/12) mọi hóa đơn có `timestamp` số và `bills` / `history`
  /// giống hệt nhau → đoạn từ mốc này chỉ đọc `history` theo `timestamp` + `cancelledAt` (trước đây 2 node × 3 trường =
  /// tải mỗi hóa đơn ~4 lần). Khớp web SINGLE_NODE_FROM_MS.
  static final int singleNodeFromMs = DateTime.utc(2026, 12, 2, 17).millisecondsSinceEpoch;

  /// Chia [fromMs, toMs] tại [cutoffMs]: `full` = đoạn trước mốc (đọc đủ), `single` = đoạn từ mốc (chỉ history).
  @visibleForTesting
  static ({List<int>? full, List<int>? single}) splitRangeAtSingleNode(int fromMs, int toMs, [int? cutoffMs]) {
    final c = cutoffMs ?? singleNodeFromMs;
    if (toMs < fromMs) return (full: null, single: null);
    return (
      full: fromMs < c ? [fromMs, toMs < c - 1 ? toMs : c - 1] : null,
      single: toMs >= c ? [fromMs > c ? fromMs : c, toMs] : null,
    );
  }

  Future<({Object? bills, Object? history})> _getLegacyBillsRaw(String code, {bool online = true}) async {
    final cached = _legacyRawByStore[code];
    if (cached != null) return cached;
    final bRef = _getStoreBillsRef(code);
    final hRef = _getStoreHistoryRef(code);
    // Lỗi / quá giờ → bỏ qua lần này, KHÔNG giữ bản trống trong bộ đệm cả phiên
    final List<Object?> parts;
    try {
      parts = await Future.wait<Object?>([
        _serverRangeGet(bRef, 'timestamp', endAt: 0),
        _serverRangeGet(bRef, 'timestamp', startAt: ''),
        _serverRangeGet(hRef, 'timestamp', endAt: 0),
        _serverRangeGet(hRef, 'timestamp', startAt: ''),
      ]);
    } catch (_) {
      return (bills: null, history: null);
    }
    final mergedBills = BillQueryWindow.mergeRawNodeSnapshots([parts[0], parts[1]]);
    final mergedHist = BillQueryWindow.mergeRawNodeSnapshots([parts[2], parts[3]]);
    final res = (
      bills: mergedBills.isEmpty ? null : mergedBills,
      history: mergedHist.isEmpty ? null : mergedHist,
    );
    if (online) _legacyRawByStore[code] = res; // chưa kết nối máy chủ thì không giữ (có thể là bản trống từ bộ nhớ tạm)
    return res;
  }

  Future<({List<BillModel> bills, bool online})> _fetchBillsInMsWindow(
    String code,
    int fromMs,
    int toMs, {
    required int businessDayStartMinutes,
  }) async {
    final online = await _awaitServerConnection();
    final bRef = _getStoreBillsRef(code);
    final hRef = _getStoreHistoryRef(code);

    // `timestamp` (giờ thanh toán) + `cancelledAt` (hủy sau) + `createdAt` (giờ tạo — hóa đơn do bản app cũ ghi KHÔNG có
    // `timestamp` nhưng luôn có `createdAt`). Bỏ `createdAt` từng làm tháng 11 chỉ còn vài ngày cuối (28 triệu / 428
    // đơn). createdAt nới về trước 24h để gồm đơn tạo hôm trước, thanh toán trong khoảng; lọc lại theo ngày ở dưới.
    // Web cũng đọc đủ 3 trường này.
    final plan = splitRangeAtSingleNode(fromMs, toMs);
    // Hóa đơn cũ không có `timestamp` số chỉ có ở dữ liệu TRƯỚC [_legacyCutoffMs] (từ đó app + web luôn ghi
    // timestamp). Quét chúng = tải TOÀN BỘ hóa đơn cũ (có thể rất lớn → app đứng, sơ đồ bàn không mở được) → chỉ quét
    // khi khoảng cần xem bắt đầu trước mốc này; biểu đồ 7 ngày / hôm nay / tháng này không quét nữa.
    final legacyFuture = fromMs < _legacyCutoffMs
        ? _getLegacyBillsRaw(code, online: online)
        : Future.value((bills: null as Object?, history: null as Object?));
    final List<Object?> queryResults;
    final ({Object? bills, Object? history}) legacy;
    final full = plan.full;
    final single = plan.single;
    try {
      queryResults = await Future.wait<Object?>([
        // Đoạn trước mốc: đủ 2 node × 3 trường (dữ liệu cũ có đơn thiếu timestamp)
        if (full != null) ...[
          _serverRangeGet(bRef, 'timestamp', startAt: full[0], endAt: full[1]),
          _serverRangeGet(bRef, 'cancelledAt', startAt: full[0], endAt: full[1]),
          _serverRangeGet(hRef, 'timestamp', startAt: full[0], endAt: full[1]),
          _serverRangeGet(hRef, 'cancelledAt', startAt: full[0], endAt: full[1]),
          _serverRangeGet(bRef, 'createdAt', startAt: full[0] - 24 * 3600 * 1000, endAt: full[1]),
          _serverRangeGet(hRef, 'createdAt', startAt: full[0] - 24 * 3600 * 1000, endAt: full[1]),
        ] else ...List<Future<Object?>>.filled(6, Future<Object?>.value(null)),
        // Đoạn từ mốc: chỉ history theo giờ thanh toán + giờ hủy
        if (single != null) ...[
          _serverRangeGet(hRef, 'timestamp', startAt: single[0], endAt: single[1]),
          _serverRangeGet(hRef, 'cancelledAt', startAt: single[0], endAt: single[1]),
        ] else ...List<Future<Object?>>.filled(2, Future<Object?>.value(null)),
      ]);
      legacy = await legacyFuture;
    } catch (e) {
      throw BillsReadException('Không tải được hóa đơn từ máy chủ (mạng chậm hoặc mất kết nối). Kéo để thử lại.');
    }

    final mergedRawBills = BillQueryWindow.mergeRawNodeSnapshots([
      queryResults[0],
      queryResults[1],
      queryResults[4],
      legacy.bills,
    ]);
    final mergedRawHistory = BillQueryWindow.mergeRawNodeSnapshots([
      queryResults[2],
      queryResults[3],
      queryResults[5],
      queryResults[6],
      queryResults[7],
      legacy.history,
    ]);

    final bills = await parseBillsOffMainThread(
      mergedRawBills.isEmpty ? null : mergedRawBills,
      mergedRawHistory.isEmpty ? null : mergedRawHistory,
      businessDayStartMinutes,
    );
    return (bills: bills, online: online);
  }

  /// Luồng hóa đơn dùng chung (chỉ lắng nghe từ đầu ngày kinh doanh hiện tại).
  Stream<List<BillModel>> storeBillsStream({String? storeCode, int? minSinceMs}) {
    final code = _resolveStoreCode(storeCode);
    return _todayBillsStore.stream(storeCode: code, minSinceMs: minSinceMs);
  }

  Future<List<BillModel>> getStoreBills({
    String? storeCode,
    DateTime? startDate,
    DateTime? endDate,
    bool forceRefresh = false,
  }) async {
    final code = _resolveStoreCode(storeCode);
    final offsetMin = await _resolveBusinessDayStartMinutes(code);

    if (startDate != null && endDate != null) {
      final window = BillQueryWindow.forBusinessDates(
        startDate,
        endDate,
        businessDayStartMinutes: offsetMin,
      );
      final todayBiz = BillQueryWindow.currentBusinessDate(businessDayStartMinutes: offsetMin);
      final endDayOnly = DateTime(endDate.year, endDate.month, endDate.day);
      final isPastOnly = endDayOnly.isBefore(todayBiz);
      final cacheKey =
          '$code|${ReportDateUtils.formatYmd(startDate)}|${ReportDateUtils.formatYmd(endDate)}|$offsetMin';
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      if (!forceRefresh && isPastOnly) {
        final cached = _rangeBillsCache[cacheKey];
        if (cached != null && (nowMs - cached.fetchedAtMs) < _rangeCacheTtlMs) {
          return cached.bills;
        }
      }

      try {
        final fetched = await _fetchBillsInMsWindow(
          code,
          window.fromMs,
          window.toMs,
          businessDayStartMinutes: offsetMin,
        );
        final deduped = fetched.bills;
        final filtered = deduped.where((b) {
          final dt = ReportDateUtils.toUtc7(BusinessDay.shiftMs(b.reportTimeMs, offsetMin));
          return ReportDateUtils.isInRange(dt, startDate, endDate);
        }).toList();

        // Chỉ giữ đệm khi đọc được từ máy chủ (chưa kết nối → có thể là bản trống từ bộ nhớ tạm)
        if (isPastOnly && fetched.online) {
          _rangeBillsCache.remove(cacheKey);
          _rangeBillsCache[cacheKey] = (fetchedAtMs: nowMs, bills: filtered);
          while (_rangeBillsCache.length > _maxRangeCacheEntries) {
            _rangeBillsCache.remove(_rangeBillsCache.keys.first);
          }
        }
        return filtered;
      } catch (_) {
        // Đọc hỏng: trả bản đã có trong phiên; không có thì báo lỗi (màn hình giữ số cũ) — KHÔNG trả danh sách trống
        final cached = _rangeBillsCache[cacheKey];
        if (cached != null) return cached.bills;
        rethrow;
      }
    }

    // Yêu cầu "Tất cả thời gian" tường minh (vd tab Hóa đơn → Tất cả)
    try {
      final results = await Future.wait<Object?>([
        _safeQueryGet(_getStoreBillsRef(code), timeout: const Duration(seconds: 10)),
        _safeQueryGet(_getStoreHistoryRef(code), timeout: const Duration(seconds: 10)),
      ]);
      return await parseBillsOffMainThread(results[0], results[1], offsetMin);
    } catch (_) {
      return <BillModel>[];
    }
  }

  /// Lấy tổng doanh số theo từng ngày kinh doanh trong khoảng `[startDate, endDate]`.
  /// Ngày đã qua được đọc/lưu từ bộ nhớ đệm cục bộ trên máy (`DailySalesLocalCache`) để so sánh tháng / target nhanh,
  /// không cần Cloud Function ghi dữ liệu.
  static bool _clearedPersistedDailySales = false;

  Future<List<DailySalesSummary>> getDailySalesRange({
    String? storeCode,
    required DateTime startDate,
    required DateTime endDate,
    bool forceRefresh = false,
    List<BillModel> Function(List<BillModel>)? billFilter,
    void Function(List<DailySalesSummary> cached)? onCached,
  }) async {
    final code = _resolveStoreCode(storeCode);
    final offsetMin = await _resolveBusinessDayStartMinutes(code);
    final yms = DailySalesAggregator.enumerateYmdRange(startDate, endDate);
    if (yms.isEmpty) return const <DailySalesSummary>[];
    final todayYmd = ReportDateUtils.formatYmd(
      BillQueryWindow.currentBusinessDate(businessDayStartMinutes: offsetMin),
    );
    // Chỉ Chủ / Quản lý xem toàn bộ hóa đơn mới dùng bản lưu (nhân viên chỉ thấy phần của mình → số khác nhau)
    final canUseSavedCopy = shiftIdentity.canViewAllBills;

    // KHÔNG dùng tổng doanh số ngày cũ lưu lâu dài trên máy: hóa đơn ngày cũ bị hủy / sửa ở MÁY KHÁC (hoặc web), hay
    // đồng bộ trễ do mất mạng, không làm mới được số đã lưu → target / so sánh tháng sai mà không ai biết.
    // Luôn tính lại từ hóa đơn (getStoreBills đã có bộ đệm 5 phút trong phiên cho khoảng ngày đã qua).
    // Hiện NGAY bản đã lưu lần trước (để màn hình không trống), rồi luôn tính lại từ hóa đơn bên dưới và ghi đè:
    // số đã lưu chỉ để hiển thị tạm vài giây, KHÔNG bao giờ là kết quả cuối (khác bản trước: lưu rồi dùng mãi).
    if (!_clearedPersistedDailySales) {
      _clearedPersistedDailySales = true;
      await DailySalesLocalCache.purgeLegacyOnce(); // dọn số lưu theo cách cũ (có thể đã sai), 1 lần mỗi máy
    }
    if (onCached != null && canUseSavedCopy && !forceRefresh) {
      final saved = await DailySalesLocalCache.loadStoreCache(code, offsetMin);
      final pastYms = yms.where((d) => d.compareTo(todayYmd) < 0).toList();
      if (pastYms.isNotEmpty && pastYms.every(saved.containsKey)) {
        onCached([
          for (final d in yms) saved[d] ?? DailySalesSummary.empty(d, businessDayStartMinute: offsetMin),
        ]);
      }
    }

    final resultByYmd = <String, DailySalesSummary>{};
    final missing = <String>[...yms];

    if (missing.isNotEmpty) {
      final minMissing = DateTime.parse(missing.first);
      final maxMissing = DateTime.parse(missing.last);
      final raw = await getStoreBills(
        storeCode: code,
        startDate: minMissing,
        endDate: maxMissing,
        forceRefresh: forceRefresh,
      );
      final scopedBills = billFilter != null ? billFilter(raw) : raw;
      final summarized = DailySalesAggregator.summarizeByDay(
        scopedBills,
        businessDayStartMinute: offsetMin,
      );
      for (final d in missing) {
        resultByYmd[d] = summarized[d] ?? DailySalesSummary.empty(d, businessDayStartMinute: offsetMin);
      }
      if (canUseSavedCopy) {
        unawaited(DailySalesLocalCache.savePastDays(
          storeCode: code,
          businessDayStartMinute: offsetMin,
          entries: {for (final d in missing) d: resultByYmd[d]!},
          todayYmd: todayYmd,
        ));
      }
    }

    return yms
        .map((d) => resultByYmd[d] ?? DailySalesSummary.empty(d, businessDayStartMinute: offsetMin))
        .toList();
  }

  Future<void> invalidateDailySalesCache({String? storeCode}) async {
    if (storeCode == null || storeCode.trim().isEmpty) {
      _rangeBillsCache.clear();
      await DailySalesLocalCache.clearAll();
      return;
    }
    final code = _resolveStoreCode(storeCode);
    final prefix = '$code|';
    _rangeBillsCache.removeWhere((k, _) => k.startsWith(prefix));
    await DailySalesLocalCache.invalidateStore(code);
  }

  Future<List<BillModel>> getBillsForShift(CashShiftModel shift, {String? storeCode}) async {
    try {
      final code = _resolveStoreCode(storeCode);
      final offsetMin = await _resolveBusinessDayStartMinutes(code);
      final start = shift.openedAt - (10 * 60 * 1000);
      final end = (shift.closedAt ?? DateTime.now().millisecondsSinceEpoch) + (10 * 60 * 1000);
      final all = (await _fetchBillsInMsWindow(
        code,
        start,
        end,
        businessDayStartMinutes: offsetMin,
      )).bills;
      return all.where((b) => billBelongsToShift(b, shift)).toList();
    } catch (_) {
      return <BillModel>[];
    }
  }

  Future<CashShiftModel?> getCashShiftById(String shiftId, {String? storeCode}) async {
    final sid = shiftId.trim();
    if (sid.isEmpty) return null;
    try {
      final snap = await _getStoreCashShiftsRef(storeCode).child(sid).get().timeout(const Duration(seconds: 4));
      if (!snap.exists || snap.value is! Map) return null;
      return CashShiftModel.fromMap(Map<dynamic, dynamic>.from(snap.value as Map), sid);
    } catch (_) {
      return null;
    }
  }

  Future<List<CashShiftModel>> getCashShiftsInRange({
    String? storeCode,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final code = _resolveStoreCode(storeCode);
    final offsetMin = await _resolveBusinessDayStartMinutes(code);
    final window = BillQueryWindow.forBusinessDates(
      startDate,
      endDate,
      businessDayStartMinutes: offsetMin,
    );
    // Ca có thể mở trước lúc lọc (ca qua đêm) → nới trước 24h rồi lọc lại ở client
    final queryFrom = (window.fromMs - 24 * 3600 * 1000).toDouble();
    final queryTo = window.toMs.toDouble();
    try {
      final raw = await _safeQueryGet(
        _getStoreCashShiftsRef(code).orderByChild('openedAt').startAt(queryFrom).endAt(queryTo),
      );
      if (raw == null) return <CashShiftModel>[];
      return scopeVisibleShifts(_parseShifts(raw));
    } catch (_) {
      return <CashShiftModel>[];
    }
  }

  Future<Map<int, ProductModel>> getProductsMap({String? storeCode}) async {
    try {
      final snap = await _getStoreProductsRef(storeCode).get().timeout(const Duration(seconds: 4));
      if (!snap.exists || snap.value == null) return <int, ProductModel>{};
      final result = <int, ProductModel>{};
      if (snap.value is Map) {
        final map = Map<dynamic, dynamic>.from(snap.value as Map);
        map.forEach((k, v) {
          if (v is Map) {
            try {
              final p = ProductModel.fromMap(v, k.toString());
              final effId = p.effectiveId;
              if (effId > 0) result[effId] = p;
              if (p.id > 0) result[p.id] = p;
            } catch (_) {}
          }
        });
      } else if (snap.value is List) {
        final list = snap.value as List;
        for (int i = 0; i < list.length; i++) {
          final v = list[i];
          if (v is Map) {
            try {
              final p = ProductModel.fromMap(v, i.toString());
              final effId = p.effectiveId;
              if (effId > 0) result[effId] = p;
              if (p.id > 0) result[p.id] = p;
            } catch (_) {}
          }
        }
      }
      return result;
    } catch (_) {
      return <int, ProductModel>{};
    }
  }
}

/// Lỗi nội bộ: tài khoản đang có ca mở ở cửa hàng khác
class _OpenShiftElsewhere implements Exception {
  final String message;
  _OpenShiftElsewhere(this.message);
}

/// Đọc hóa đơn từ máy chủ không thành công (lỗi / quá giờ) — phân biệt với "không có hóa đơn".
class BillsReadException implements Exception {
  final String message;
  BillsReadException(this.message);
  @override
  String toString() => message;
}
