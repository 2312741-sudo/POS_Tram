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
