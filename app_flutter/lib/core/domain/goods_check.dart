// Đối chiếu RA / VỀ hàng theo ca hoặc cả ngày (vd. trà chanh nhận đầu ca, trả lại cuối ca).
// Đã dùng = Ra − Về; Bán POS = số món đã thanh toán; Chênh lệch = Đã dùng − Bán POS (> 0 thiếu, < 0 dư).
// KHÔNG đụng tồn kho. Bản web song song: web/lib/goods-check.ts.
import '../../data/models/app_models.dart';
import '../reports/report_calculator.dart';
import 'shift_scope.dart';

const String kGoodsCheckNode = 'goods_checks';
const String kGoodsCheckDayScope = 'DAY';

class GoodsCheckLine {
  final String productId;
  final String productName;
  final String? unit;
  int outQty;
  int returnQty;

  GoodsCheckLine({
    required this.productId,
    required this.productName,
    this.unit,
    this.outQty = 0,
    this.returnQty = 0,
  });

  Map<String, dynamic> toMap() => {
        'productId': productId,
        'productName': productName,
        if (unit != null && unit!.isNotEmpty) 'unit': unit,
        'outQty': outQty,
        'returnQty': returnQty,
      };
}

class GoodsCheckRow {
  final GoodsCheckLine line;
  final int usedQty;
  final int soldQty;
  final int diff;
  const GoodsCheckRow(this.line, this.usedQty, this.soldQty, this.diff);
}

class GoodsCheckResult {
  final List<GoodsCheckRow> rows;
  final int totalOut, totalReturn, totalUsed, totalSold, totalDiff;
  const GoodsCheckResult(this.rows, this.totalOut, this.totalReturn, this.totalUsed, this.totalSold, this.totalDiff);
}

class SoldLookup {
  final Map<String, int> byId;
  final Map<String, int> byName;
  const SoldLookup(this.byId, this.byName);
}

String goodsCheckId(String businessDate, String? shiftId) {
  final scope = (shiftId == null || shiftId.isEmpty ? kGoodsCheckDayScope : shiftId).replaceAll(RegExp(r'[.#$/\[\]]'), '_');
  return '${businessDate}_$scope';
}

int parseGoodsQty(Object? input) {
  final digits = (input ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return 0;
  return int.tryParse(digits.length > 9 ? digits.substring(0, 9) : digits) ?? 0;
}

String normalizeGoodsName(Object? s) => (s ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

/// Số đã bán theo món từ hóa đơn ĐÃ THANH TOÁN; [shiftId] → chỉ hóa đơn thuộc ca đó (cùng cách tính tiền ca két).
SoldLookup soldQtyLookup(Iterable<BillModel> bills, {String? shiftId, Iterable<CashShiftModel> shifts = const []}) {
  final byId = <String, int>{};
  final byName = <String, int>{};
  final sid = shiftId ?? '';
  for (final b in ReportCalculator.deduplicateBills(bills.toList())) {
    if (b.status != 'PAID') continue;
    if (sid.isNotEmpty) {
      final s = findBillShift(b, shifts);
      if (s == null || (s.id != sid && s.shiftCode != sid)) continue;
    }
    for (final it in b.items) {
      final q = it.quantity;
      if (q <= 0) continue;
      if (it.productId > 0) byId['${it.productId}'] = (byId['${it.productId}'] ?? 0) + q;
      final nm = normalizeGoodsName(it.name);
      if (nm.isNotEmpty) byName[nm] = (byName[nm] ?? 0) + q;
    }
  }
  return SoldLookup(byId, byName);
}

int soldQtyFor(GoodsCheckLine line, SoldLookup sold) {
  final id = line.productId.trim();
  if (id.isNotEmpty && sold.byId.containsKey(id)) return sold.byId[id]!;
  return sold.byName[normalizeGoodsName(line.productName)] ?? 0;
}

GoodsCheckResult evaluateGoodsCheck(List<GoodsCheckLine> lines, SoldLookup sold) {
  final rows = <GoodsCheckRow>[];
  var tOut = 0, tRet = 0, tUsed = 0, tSold = 0, tDiff = 0;
  for (final l in lines) {
    final out = l.outQty < 0 ? 0 : l.outQty;
    final ret = l.returnQty < 0 ? 0 : l.returnQty;
    final used = out - ret;
    final s = soldQtyFor(l, sold);
    rows.add(GoodsCheckRow(l, used, s, used - s));
    tOut += out;
    tRet += ret;
    tUsed += used;
    tSold += s;
    tDiff += used - s;
  }
  return GoodsCheckResult(rows, tOut, tRet, tUsed, tSold, tDiff);
}

String goodsDiffLabel(int diff) => diff == 0 ? 'Khớp' : (diff > 0 ? 'Thiếu $diff' : 'Dư ${-diff}');

List<GoodsCheckLine> goodsLinesFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <GoodsCheckLine>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['productName'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    int n(Object? x) {
      final i = x is num ? x.toInt() : int.tryParse('${x ?? ''}') ?? 0;
      return i < 0 ? 0 : i;
    }

    out.add(GoodsCheckLine(
      productId: (v['productId'] ?? '').toString(),
      productName: name,
      unit: v['unit']?.toString(),
      outQty: n(v['outQty']),
      returnQty: n(v['returnQty']),
    ));
  }
  return out;
}
