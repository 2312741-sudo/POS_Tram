// Dòng báo cáo hóa đơn dùng chung cho màn hình báo cáo & xuất Excel (thuần Dart).
//
// - Trạng thái: PAID → "Hoàn thành", CANCELLED → "Đã hủy".
// - Tổng doanh thu − (Giảm giá món + Giảm giá đơn / voucher / điểm) = Doanh thu thuần; + VAT = Thực thu.
// - "Giảm giá món" = giảm tay trên dòng + khuyến mãi theo món; "Giảm giá đơn" = tổng giảm − giảm giá món.
// - Chi tiết món: giảm giá đơn chia về từng món → "Thành tiền" cộng lại = Doanh thu thuần. Khớp lib/reports-hub.ts (web).
import 'package:intl/intl.dart';

import '../../data/models/bill_model.dart';
import '../../data/models/product_model.dart';
import '../../data/models/order_item_model.dart';
import 'report_calculator.dart';
import 'topping_split.dart';
import 'vnd_cell.dart';

class BillReportRows {
  static String statusLabel(String status) {
    switch (status) {
      case 'PAID':
        return 'Hoàn thành';
      case 'CANCELLED':
        return 'Đã hủy';
      case 'REFUNDED':
        return 'Đã hoàn tiền';
      case 'OPEN':
        return 'Đang mở';
      default:
        return status;
    }
  }

  /// Lọc theo trạng thái: 'ALL' (Hoàn thành + Đã hủy + Hoàn tiền), 'PAID', 'CANCELLED'.
  static List<BillModel> filterByStatus(List<BillModel> bills, String status) {
    if (status == 'ALL') return bills.where((b) => b.status != 'OPEN' && b.status != 'PRE_PRINT').toList();
    return bills.where((b) => b.status == status).toList();
  }

  static String _time(int ms) => DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(ms));

  static String voucherCodes(BillModel b) {
    final codes = <String>[];
    for (final d in b.discounts) {
      final c = d.toMap()['voucherCode']?.toString().trim() ?? '';
      if (c.isNotEmpty) codes.add(c);
    }
    return codes.join(', ');
  }

  static const List<String> summaryHeaders = [
    'Mã HĐ',
    'Thời gian',
    'Bàn',
    'Thu ngân',
    'Trạng thái',
    'Tổng doanh thu',
    'Giảm giá món',
    'Giảm giá đơn / voucher / điểm',
    'Doanh thu thuần',
    'VAT',
    'Thực thu',
    'HTTT',
    'Mã voucher',
    'Số món xóa / hủy',
    'Tiền xóa / hủy món',
  ];

  static List<dynamic> summaryRow(BillModel b) => [
        b.billCode,
        _time(b.reportTimeMs),
        b.tableName,
        b.staffFullName.isNotEmpty ? b.staffFullName : b.staffUsername,
        statusLabel(b.status),
        Vnd(b.subTotal),
        Vnd(b.reportItemDiscount),
        Vnd(b.reportOrderDiscount),
        Vnd(b.reportNetSale),
        Vnd(b.vatAmount),
        Vnd(b.finalAmount),
        b.paymentMethod,
        voucherCodes(b),
        b.removedItemsCount,
        Vnd(b.removedItemsAmount),
      ];

  /// Dòng tổng của danh sách hóa đơn — chỉ cộng hóa đơn HOÀN THÀNH (khớp Báo cáo tổng quan)
  static List<dynamic> summaryTotalRow(List<BillModel> paidBills) {
    int sum(int Function(BillModel) f) => paidBills.fold<int>(0, (s, b) => s + f(b));
    return [
      'TỔNG ${paidBills.length} HĐ HOÀN THÀNH', '', '', '', '',
      Vnd(sum((b) => b.subTotal)),
      Vnd(sum((b) => b.reportItemDiscount)),
      Vnd(sum((b) => b.reportOrderDiscount)),
      Vnd(sum((b) => b.reportNetSale)),
      Vnd(sum((b) => b.vatAmount)),
      Vnd(sum((b) => b.finalAmount)),
      '', '', '-', '-',
    ];
  }

  /// File Excel "Lịch sử hóa đơn" (lịch sử / quản lý hóa đơn / doanh thu): mỗi hóa đơn một dòng, tiền là số
  static const List<String> historyHeaders = [
    'Mã HĐ', 'Bàn', 'Khu vực', 'Thu ngân', 'Thời gian', 'Trạng thái',
    'Tổng doanh thu', 'Giảm giá món', 'Giảm giá đơn / voucher', 'Điểm dùng', 'Giảm giá đổi điểm', 'Tổng giảm giá',
    'Doanh thu thuần', 'VAT', 'Thực thu', 'HTTT', 'Khách hàng', 'SĐT', 'Số món xóa / hủy', 'Tiền xóa / hủy món',
  ];

  static List<dynamic> historyRow(BillModel b) => [
        b.billCode,
        b.tableName,
        b.zone,
        b.staffFullName.isNotEmpty ? b.staffFullName : b.staffUsername,
        _time(b.reportTimeMs),
        statusLabel(b.status),
        b.subTotal,
        b.reportItemDiscount,
        b.reportVoucherDiscount,
        b.pointsUsed,
        b.reportPointsDiscount,
        b.reportTotalDiscount,
        b.reportNetSale,
        b.vatAmount,
        b.finalAmount,
        b.paymentMethod,
        b.customerName ?? '',
        b.customerPhone ?? '',
        b.removedItemsCount,
        b.removedItemsAmount,
      ];

  /// Dòng tổng: chỉ cộng hóa đơn HOÀN THÀNH (đơn hủy / hoàn tiền không tính doanh thu)
  static List<dynamic> historyTotalRow(List<BillModel> bills) {
    final paid = ReportCalculator.deduplicateBills(bills).where((b) => b.status == 'PAID').toList();
    final rows = paid.map(historyRow).toList();
    int sum(int i) => rows.fold<int>(0, (s, r) => s + _num(r[i]));
    return ['TỔNG ${paid.length} HĐ HOÀN THÀNH', '', '', '', '', '', for (var i = 6; i <= 14; i++) sum(i), '', '', '', '', ''];
  }

  static const List<String> itemHeaders = [
    'Mã HĐ',
    'Trạng thái',
    'Bàn',
    'Mã món',
    'Tên món',
    'Tùy chọn',
    'Số lượng',
    'Đơn giá',
    'Thành tiền trước giảm',
    'Giảm giá (món + đơn)',
    'Thành tiền',
  ];

  /// Mỗi món một dòng; topping tách thành dòng riêng ngay dưới món gốc (số lượng + tiền riêng).
  /// Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món → Thành tiền = sau mọi giảm giá.
  static List<List<dynamic>> itemRows(BillModel b, {Map<int, ProductModel>? productsMap}) => [
        for (final line in splitBillLines(b.items, b.reportTotalDiscount,
            (i) => splitLineParts(i, mainKey: i.name, mainUnitCost: 0, productsMap: productsMap)))
          for (final part in line.parts)
            <dynamic>[
              b.billCode,
              statusLabel(b.status),
              b.tableName,
              part.isTopping ? part.code : ReportCalculator.resolveProductCode(line.item.productId, line.item.name, productsMap),
              part.isTopping ? '+ ${part.name}' : line.item.name,
              part.isTopping ? 'Topping (kèm ${part.parentName})' : _optionsWithoutToppings(line.item),
              part.quantity,
              Vnd(part.quantity > 0 ? (part.grossRevenue / part.quantity).round() : 0),
              Vnd(part.grossRevenue),
              Vnd(part.discount),
              Vnd(part.netRevenue),
            ],
      ];

  /// Dòng tổng của chi tiết món
  static List<dynamic> itemTotalRow(List<List<dynamic>> rows) {
    int sum(int i) => rows.fold<int>(0, (s, r) => s + _num(r[i]));
    return ['TỔNG CỘNG', '', '', '', '', '', sum(6), '-', Vnd(sum(8)), Vnd(sum(9)), Vnd(sum(10))];
  }

  static int _num(dynamic c) => c is Vnd ? c.v : (c is int ? c : 0);

  /// Size / đường / đá (topping đã có dòng riêng)
  static String _optionsWithoutToppings(OrderItemModel i) =>
      [i.selectedSize, i.selectedSugar, i.selectedIce].where((x) => x.trim().isNotEmpty).join(' • ');

  static const List<String> deletedHeaders = [
    'Mã HĐ',
    'Trạng thái',
    'Bàn',
    'Thời gian xóa',
    'Mã món',
    'Tên món',
    'Số lượng',
    'Đơn giá',
    'Giá trị xóa',
    'Lý do',
    'Nhân viên',
    'Đã gửi bếp',
  ];

  static List<List<dynamic>> deletedRows(BillModel b, {Map<int, ProductModel>? productsMap}) => b.removedItems
      .map((e) => <dynamic>[
            b.billCode,
            statusLabel(b.status),
            b.tableName,
            _time(e.timestamp),
            ReportCalculator.resolveProductCode(e.productId, e.name, productsMap),
            e.name,
            e.quantity,
            Vnd(e.unitPrice),
            Vnd(e.amount),
            e.reason,
            e.staffFullName.isNotEmpty ? e.staffFullName : e.staffUsername,
            e.sentToKitchen ? 'Có' : 'Không',
          ])
      .toList();
}
