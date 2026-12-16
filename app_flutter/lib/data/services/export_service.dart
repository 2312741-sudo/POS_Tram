import 'dart:io';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/app_models.dart';
import '../../core/reports/bill_report_rows.dart';
import '../../core/reports/report_calculator.dart';
import '../../core/utils/share_utils.dart';
import 'firebase_service.dart';
import '../../core/reports/topping_split.dart';

class ExportService {
  static String sanitizeFileName(String input) {
    const vietMap = {
      'à': 'a', 'á': 'a', 'ả': 'a', 'ã': 'a', 'ạ': 'a',
      'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
      'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
      'è': 'e', 'é': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ẹ': 'e',
      'ê': 'e', 'ề': 'e', 'ế': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
      'ì': 'i', 'í': 'i', 'ỉ': 'i', 'ĩ': 'i', 'ị': 'i',
      'ò': 'o', 'ó': 'o', 'ỏ': 'o', 'õ': 'o', 'ọ': 'o',
      'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
      'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
      'ù': 'u', 'ú': 'u', 'ủ': 'u', 'ũ': 'u', 'ụ': 'u',
      'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
      'ỳ': 'y', 'ý': 'y', 'ỷ': 'y', 'ỹ': 'y', 'ỵ': 'y',
      'đ': 'd', 'Đ': 'D'
    };
    final buffer = StringBuffer();
    for (int i = 0; i < input.length; i++) {
      buffer.write(vietMap[input[i]] ?? input[i]);
    }
    return buffer.toString()
        .replaceAll(RegExp(r'[^a-zA-Z0-9\s_\-]'), '')
        .replaceAll(RegExp(r'\s+'), '_');
  }

  Future<String?> exportReportExcel({
    required String reportType,
    required String storeName,
    List<String>? headers,
    List<List<dynamic>>? rows,
    List<BillModel>? bills,
  }) async {
    try {
      final actualHeaders = headers ?? ['Mã HĐ', 'Bàn', 'Khu vực', 'Thu ngân', 'Thời gian', 'Trạng thái', 'Tiền hàng', 'Giảm giá món', 'Giảm giá đơn', 'Tổng giảm giá', 'Điểm dùng', 'VAT', 'Tổng tiền', 'HTTT', 'Khách hàng', 'SĐT', 'Số món xóa / hủy', 'Tiền xóa / hủy món'];
      final actualRows = rows ?? (bills?.map((b) => [
        b.billCode,
        b.tableName,
        b.zone,
        b.staffFullName.isNotEmpty ? b.staffFullName : b.staffUsername,
        DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(b.createdAt)),
        BillReportRows.statusLabel(b.status),
        b.subTotal,
        b.itemDiscountTotal,
        b.orderLevelDiscount,
        b.totalDiscount,
        b.pointsDiscount,
        b.vatAmount,
        b.finalAmount,
        b.paymentMethod,
        b.customerName ?? '',
        b.customerPhone ?? '',
        b.removedItemsCount,
        b.removedItemsAmount,
      ]).toList() ?? []);

      final excel = Excel.createExcel();
      final sheet = excel['TongQuan'];
      excel.setDefaultSheet('TongQuan');

      // Title Row
      sheet.appendRow([TextCellValue('BÁO CÁO $reportType - ${storeName.toUpperCase()}')]);
      final nowStr = DateFormat('HH:mm - dd/MM/yyyy').format(DateTime.now());
      sheet.appendRow([TextCellValue('Thời gian xuất: $nowStr')]);
      sheet.appendRow([]);

      // Headers Row
      sheet.appendRow(actualHeaders.map((h) => TextCellValue(h)).toList());

      // Data Rows
      for (final row in actualRows) {
        sheet.appendRow(row.map((cell) {
          if (cell is num) {
            return DoubleCellValue(cell.toDouble());
          }
          return TextCellValue(cell.toString());
        }).toList());
      }

      // Xuất Sheet 2: Chi tiết món & người nhận order nếu có bills
      if (bills != null && bills.isNotEmpty) {
        // Mã món hiện tại trong danh mục (hóa đơn cũ không lưu mã)
        final productsMap = <int, ProductModel>{};
        try {
          for (final p in await FirebaseService().getProducts()) {
            if (p.id > 0) productsMap[p.id] = p;
          }
        } catch (_) {}
        final itemSheet = excel['ChiTietMon'];
        itemSheet.appendRow([
          TextCellValue('Mã HĐ'),
          TextCellValue('Bàn'),
          TextCellValue('Mã món'),
          TextCellValue('Tên món'),
          TextCellValue('Tùy chọn (Size/Đường/Đá/Topping)'),
          TextCellValue('Ghi chú'),
          TextCellValue('Số lượng'),
          TextCellValue('Đơn giá (VNĐ)'),
          TextCellValue('Giảm giá món (VNĐ)'),
          TextCellValue('Giảm giá đơn chia về món (VNĐ)'),
          TextCellValue('Thành tiền (VNĐ)'),
          TextCellValue('Người nhận order món'),
          TextCellValue('Người thanh toán'),
          TextCellValue('Thời gian gọi món'),
        ]);

        for (final b in bills) {
          // Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món
          final lines = splitBillLines(b.items, b.reportTotalDiscount,
              (it) => splitLineParts(it, mainKey: it.name, mainUnitCost: 0, productsMap: productsMap));
          for (final line in lines) {
            final item = line.item;
            final orderTime = item.orderedAt != null
                ? DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(item.orderedAt!))
                : DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(b.createdAt));
            // Topping tách thành dòng riêng (số lượng + tiền riêng)
            for (final part in line.parts) {
              itemSheet.appendRow([
                TextCellValue(b.billCode),
                TextCellValue(b.tableName),
                TextCellValue(part.isTopping ? part.code : ReportCalculator.resolveProductCode(item.productId, item.name, productsMap)),
                TextCellValue(part.isTopping ? '+ ${part.name}' : item.name),
                TextCellValue(part.isTopping
                    ? 'Topping (kèm ${part.parentName})'
                    : [item.selectedSize, item.selectedSugar, item.selectedIce].where((x) => x.trim().isNotEmpty).join(' • ')),
                TextCellValue(part.isTopping ? '' : item.note),
                DoubleCellValue(part.quantity.toDouble()),
                DoubleCellValue(part.quantity > 0 ? (part.grossRevenue / part.quantity).roundToDouble() : 0),
                DoubleCellValue(part.itemDiscount.toDouble()),
                DoubleCellValue(part.orderDiscount.toDouble()),
                DoubleCellValue(part.netRevenue.toDouble()),
                TextCellValue(item.orderedByName.isNotEmpty ? item.orderedByName : b.orderStaffSummary),
                TextCellValue(b.staffFullName.isNotEmpty ? b.staffFullName : b.staffUsername),
                TextCellValue(orderTime),
              ]);
            }
          }
        }

        // Sheet: Món đã xóa (có lý do)
        final deletedRows = bills.expand((b) => BillReportRows.deletedRows(b, productsMap: productsMap)).toList();
        if (deletedRows.isNotEmpty) {
          final delSheet = excel['MonXoa'];
          delSheet.appendRow(BillReportRows.deletedHeaders.map((h) => TextCellValue(h)).toList());
          for (final row in deletedRows) {
            delSheet.appendRow(row.map<CellValue?>((c) => c is num ? DoubleCellValue(c.toDouble()) : TextCellValue(c.toString())).toList());
          }
        }

        // Xuất Sheet 3: Lịch sử thao tác từng đơn hàng
        final logSheet = excel['LichSuThaoTac'];
        logSheet.appendRow([
          TextCellValue('Mã HĐ'),
          TextCellValue('Bàn'),
          TextCellValue('Thời gian'),
          TextCellValue('Nhân viên thao tác'),
          TextCellValue('Hành động'),
          TextCellValue('Chi tiết thao tác'),
        ]);

        for (final b in bills) {
          if (b.actionLogs.isNotEmpty) {
            for (final l in b.actionLogs) {
              final logTime = DateFormat('dd/MM/yyyy HH:mm:ss').format(DateTime.fromMillisecondsSinceEpoch(l.timestamp));
              logSheet.appendRow([
                TextCellValue(b.billCode),
                TextCellValue(b.tableName),
                TextCellValue(logTime),
                TextCellValue(l.staffFullName.isNotEmpty ? l.staffFullName : l.staffUsername),
                TextCellValue(l.action),
                TextCellValue(l.details),
              ]);
            }
          } else {
            // Log mặc định nếu đơn cũ chưa có log
            logSheet.appendRow([
              TextCellValue(b.billCode),
              TextCellValue(b.tableName),
              TextCellValue(DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(b.createdAt))),
              TextCellValue(b.orderStaffSummary),
              TextCellValue('ORDER_ITEMS'),
              TextCellValue('Gọi ${b.items.length} món'),
            ]);
            logSheet.appendRow([
              TextCellValue(b.billCode),
              TextCellValue(b.tableName),
              TextCellValue(DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(b.reportTimeMs))),
              TextCellValue(b.staffFullName.isNotEmpty ? b.staffFullName : b.staffUsername),
              TextCellValue('PAY_BILL'),
              TextCellValue('Thanh toán ${b.finalAmount}đ (${b.paymentMethod})'),
            ]);
          }
        }
      }

      final dateStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final safeStore = sanitizeFileName(storeName);
      final safeType = sanitizeFileName(reportType);
      final fileName = 'BaoCao_${safeType}_${safeStore}_$dateStr.xlsx';

      final dir = await getApplicationDocumentsDirectory();
      final filePath = '${dir.path}/$fileName';
      final fileBytes = excel.save();
      if (fileBytes != null) {
        final file = File(filePath);
        await file.writeAsBytes(fileBytes);
        await shareFilesSafe([XFile(filePath)], text: 'Báo cáo $reportType - $storeName');
        return filePath;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
