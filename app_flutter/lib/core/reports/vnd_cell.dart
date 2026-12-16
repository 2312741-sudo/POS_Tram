// Ô tiền VNĐ dùng chung cho bảng báo cáo & xuất Excel/PDF (thuần Dart).
import 'package:intl/intl.dart';

/// Ô tiền VNĐ: số nguyên, hiển thị có định dạng
class Vnd {
  final int v;
  const Vnd(this.v);
  static final NumberFormat _f = NumberFormat('#,###', 'vi_VN');
  @override
  String toString() => '${_f.format(v)} đ';
  @override
  bool operator ==(Object other) => other is Vnd && other.v == v;
  @override
  int get hashCode => v.hashCode;
}

/// Ô tỷ lệ %: hiển thị "12.5%", xuất Excel là SỐ 12.5 (tiêu đề cột ghi "(%)")
class Pct {
  final double v;
  const Pct(num v) : v = v + 0.0;
  @override
  String toString() {
    final s = v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    return '$s%';
  }

  @override
  bool operator ==(Object other) => other is Pct && other.v == v;
  @override
  int get hashCode => v.hashCode;
}

bool _isNumericCell(dynamic c) => c is num || c is Vnd || c is Pct;

bool _isPlaceholder(dynamic c) => c == null || (c is String && RegExp(r'^\s*[-—–]?\s*$').hasMatch(c));

/// Excel phải hiểu cột tiền / số lượng là SỐ: ở cột số (có ít nhất 1 ô là số), ô trống / gạch ('-', '—') của dòng dữ liệu
/// ghi là 0; ở dòng TỔNG ghi ô trống (số không cộng được, vd đơn giá) thay cho dấu gạch. Khớp numericSafeRows (web).
({List<List<dynamic>> rows, List<dynamic>? totalRow}) numericSafeRows(
  int width,
  List<List<dynamic>> rows,
  List<dynamic>? totalRow,
) {
  final numericCol = List<bool>.generate(width, (i) => rows.any((r) => i < r.length && _isNumericCell(r[i])));
  dynamic fix(dynamic v, int i, dynamic zero) => i < width && numericCol[i] && _isPlaceholder(v) ? zero : (v ?? '');
  return (
    rows: [
      for (final r in rows) [for (var i = 0; i < r.length; i++) fix(r[i], i, 0)],
    ],
    totalRow: totalRow == null
        ? null
        : [for (var i = 0; i < totalRow.length; i++) i == 0 ? totalRow[i] : fix(totalRow[i], i, '')],
  );
}
