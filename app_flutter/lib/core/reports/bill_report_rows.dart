// Dòng báo cáo hóa đơn dùng chung cho màn hình báo cáo & xuất Excel (thuần Dart).
//
// - Trạng thái: PAID → "Hoàn thành", CANCELLED → "Đã hủy".
// - "Giảm giá món" = tổng lineDiscountTotal của các dòng.
// - "Giảm giá đơn" = totalDiscount − giảm giá món (voucher/CTKM + đổi điểm).
import 'package:intl/intl.dart';

import '../../data/models/bill_model.dart';
import '../../data/models/product_model.dart';
import '../../data/models/order_item_model.dart';
import 'report_calculator.dart';
import 'topping_split.dart';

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
    'Tiền hàng',
    'Giảm giá món',
    'Giảm giá đơn',
    'VAT',
    'Tổng thanh toán',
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
        b.subTotal,
        b.reportItemDiscount,
        b.reportOrderDiscount,
        b.vatAmount,
        b.finalAmount,
        b.paymentMethod,
        voucherCodes(b),
        b.removedItemsCount,
        b.removedItemsAmount,
      ];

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
    'Giảm giá món',
    'Giảm giá đơn chia về món',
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
              part.quantity > 0 ? (part.grossRevenue / part.quantity).round() : 0,
              part.grossRevenue,
              part.itemDiscount,
              part.orderDiscount,
              part.netRevenue,
            ],
      ];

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
            e.unitPrice,
            e.amount,
            e.reason,
            e.staffFullName.isNotEmpty ? e.staffFullName : e.staffUsername,
            e.sentToKitchen ? 'Có' : 'Không',
          ])
      .toList();
}
