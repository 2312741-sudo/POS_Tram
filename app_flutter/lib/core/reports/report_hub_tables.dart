// Bảng của Trung tâm báo cáo (màn hình + xuất Excel / PDF) — thuần Dart, khớp lib/reports-hub.ts (web).
//
// Định nghĩa chung toàn hệ thống:
//   Tổng doanh thu (Gross sale) − Tổng giảm giá (món + đơn + đổi điểm) = Doanh thu thuần (Net sale)
//   Doanh thu thuần + VAT = Thực thu (tiền khách trả = Tiền mặt + Chuyển khoản + Thẻ)
//
// Ô tiền là [Vnd]: hiển thị "1.234.000 đ" nhưng xuất Excel là SỐ (cộng / lọc được trong Excel).
// Dòng TỔNG CỘNG cộng từ chính các dòng của bảng → luôn khớp với các dòng và với Báo cáo tổng quan.
import '../../data/models/bill_model.dart';
import '../../data/models/product_model.dart';
import '../../data/models/shift_model.dart';
import '../../data/models/table_model.dart';
import 'bill_report_rows.dart';
import 'report_calculator.dart';
import 'report_date_utils.dart';
import 'report_models.dart';
import 'vnd_cell.dart';

export 'vnd_cell.dart';

class HubTable {
  final List<String> headers;
  final List<List<dynamic>> rows;
  final List<dynamic>? total;
  const HubTable(this.headers, this.rows, [this.total]);

  int col(String header) => headers.indexOf(header);

  /// Giá trị số của ô (Vnd / int) — dùng cho test & cộng tổng
  static int valueOf(dynamic cell) {
    if (cell is Vnd) return cell.v;
    if (cell is int) return cell;
    if (cell is num) return cell.round();
    return 0;
  }
}

class ReportHubTables {
  static Pct _pct(num v) => Pct(v);

  static int _sum<T>(Iterable<T> list, int Function(T) f) => list.fold<int>(0, (s, x) => s + f(x));

  static Pct _margin(int net, int profit) => _pct(net > 0 ? ((profit / net) * 10000).round() / 100.0 : 0);

  static String _payLabel(String key) =>
      key == 'CASH' ? 'Tiền mặt' : (key == 'TRANSFER_QR' ? 'Chuyển khoản QR' : 'Thẻ / Khác');

  /// [code]: mã báo cáo (ReportKind.code), vd 'BC_TONGHOP'
  static HubTable build(
    String code,
    List<BillModel> bills, {
    Map<int, ProductModel>? productsMap,
    List<CashShiftModel> shifts = const [],
    List<TableModel> tables = const [],
    String storeCode = '',
    String storeName = '',
    String billStatus = 'ALL',
    String productSearch = '',
    String productSort = 'REV_DESC',
  }) {
    final o = ReportCalculator.calculateOverviewReport(bills, productsMap: productsMap);
    final hasBills = bills.isNotEmpty;

    switch (code) {
      case 'BC_TONGHOP':
        return HubTable(['Chỉ số tài chính', 'Giá trị', 'Đơn vị tính'], [
          ['Tổng doanh thu (Gross sale)', Vnd(o.grossRevenue), 'VND'],
          ['Giảm giá món', Vnd(o.itemDiscounts), 'VND'],
          ['Giảm giá đơn / voucher', Vnd(o.billDiscounts), 'VND'],
          ['Giảm giá đổi điểm', Vnd(o.pointsDiscounts), 'VND'],
          ['Tổng giảm giá', Vnd(o.totalDiscount), 'VND'],
          ['Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá', Vnd(o.afterDiscount), 'VND'],
          ['Tiền thuế GTGT (VAT)', Vnd(o.vatTotal), 'VND'],
          ['Thực thu (Doanh thu thuần + VAT)', Vnd(o.netRevenue), 'VND'],
          ['Tổng giá vốn hàng bán (COGS)', Vnd(o.totalCostPrice), 'VND'],
          ['Lợi nhuận gộp = Doanh thu thuần − Giá vốn', Vnd(o.grossProfit), 'VND'],
          ['Tỷ suất lợi nhuận gộp', _pct(o.grossProfitMarginPercent), '%'],
          ['Tổng số hóa đơn hoàn tất', o.paidBillsCount, 'Đơn'],
          ['Thực thu trung bình / đơn', Vnd(o.avgRevenuePerPaidBill), 'VND/đơn'],
          ['Tổng số lượt khách phục vụ', o.totalGuests, 'Khách'],
          ['Hóa đơn hủy & Thất thoát', '${o.cancelledBillsCount} đơn (${Vnd(o.cancelledTotalValue)})', 'VND'],
        ]);

      case 'BC_DOANHTHU_KY':
        final list = ReportCalculator.calculateRevenueByPeriod(bills, PeriodType.day);
        return HubTable(
          ['Thời gian', 'Số hóa đơn', 'Tổng doanh thu', 'Giảm giá', 'Doanh thu thuần', 'VAT', 'Thực thu', 'Tiền mặt', 'Chuyển khoản', 'Thẻ / Ví', 'Tỷ trọng (%)'],
          [
            for (final p in list)
              [p.periodKey, p.billCount, Vnd(p.grossRevenue), Vnd(p.totalDiscount), Vnd(p.grossRevenue - p.totalDiscount), Vnd(p.vatAmount), Vnd(p.netRevenue),
                Vnd(p.cashRevenue), Vnd(p.transferRevenue), Vnd(p.cardRevenue), _pct(p.percentage)],
          ],
          hasBills
              ? ['TỔNG CỘNG', _sum(list, (p) => p.billCount), Vnd(_sum(list, (p) => p.grossRevenue)), Vnd(_sum(list, (p) => p.totalDiscount)),
                  Vnd(_sum(list, (p) => p.grossRevenue - p.totalDiscount)), Vnd(_sum(list, (p) => p.vatAmount)), Vnd(_sum(list, (p) => p.netRevenue)),
                  Vnd(_sum(list, (p) => p.cashRevenue)), Vnd(_sum(list, (p) => p.transferRevenue)), Vnd(_sum(list, (p) => p.cardRevenue)), const Pct(100)]
              : null,
        );

      case 'BC_NHOMHANG':
        final list = ReportCalculator.calculateCategoryReport(bills, productsMap: productsMap);
        return HubTable(
          ['Nhóm hàng', 'Số lượng bán', 'Tổng doanh thu', 'Giảm giá (món + đơn)', 'Doanh thu thuần', 'Giá vốn (COGS)', 'Lợi nhuận gộp', 'Tỷ suất LN (%)'],
          [
            for (final c in list)
              [c.category, c.quantity, Vnd(c.grossRevenue), Vnd(c.totalDiscount), Vnd(c.netRevenue), Vnd(c.costPrice), Vnd(c.grossProfit), _pct(c.grossProfitMarginPercent)],
          ],
          hasBills
              ? ['TỔNG CỘNG', _sum(list, (c) => c.quantity), Vnd(_sum(list, (c) => c.grossRevenue)), Vnd(_sum(list, (c) => c.totalDiscount)),
                  Vnd(_sum(list, (c) => c.netRevenue)), Vnd(_sum(list, (c) => c.costPrice)), Vnd(_sum(list, (c) => c.grossProfit)),
                  _margin(_sum(list, (c) => c.netRevenue), _sum(list, (c) => c.grossProfit))]
              : null,
        );

      case 'BC_HANGHOA':
        var list = ReportCalculator.calculateProductReport(bills, productsMap: productsMap);
        final q = productSearch.trim().toLowerCase();
        if (q.isNotEmpty) {
          list = list
              .where((p) => p.productName.toLowerCase().contains(q) || p.productCode.toLowerCase().contains(q) || p.category.toLowerCase().contains(q))
              .toList();
        }
        if (productSort == 'QTY_DESC') {
          list.sort((a, b) => b.quantity.compareTo(a.quantity));
        } else if (productSort == 'NAME_ASC') {
          list.sort((a, b) => a.productName.compareTo(b.productName));
        } else {
          list.sort((a, b) => b.netRevenue.compareTo(a.netRevenue));
        }
        return HubTable(
          ['Mã món', 'Tên món', 'Nhóm', 'ĐVT', 'Đơn giá', 'Số lượng', 'Tổng doanh thu', 'Giảm giá (món + đơn)', 'Doanh thu thuần', 'Giá vốn', 'Lợi nhuận gộp', 'Tỷ suất LN (%)'],
          [
            for (final p in list)
              [p.productCode, p.productName, p.category, p.unit, Vnd(p.basePrice), p.quantity, Vnd(p.grossRevenue), Vnd(p.totalDiscount),
                Vnd(p.netRevenue), Vnd(p.costPrice), Vnd(p.grossProfit), _pct(p.grossProfitMarginPercent)],
          ],
          hasBills
              ? ['TỔNG CỘNG', '', '', '', '', _sum(list, (p) => p.quantity), Vnd(_sum(list, (p) => p.grossRevenue)), Vnd(_sum(list, (p) => p.totalDiscount)),
                  Vnd(_sum(list, (p) => p.netRevenue)), Vnd(_sum(list, (p) => p.costPrice)), Vnd(_sum(list, (p) => p.grossProfit)),
                  _margin(_sum(list, (p) => p.netRevenue), _sum(list, (p) => p.grossProfit))]
              : null,
        );

      case 'BC_NHANVIEN':
        final r = ReportCalculator.calculateStaffPerformance(bills);
        return HubTable(['Nhân viên', 'Tài khoản', 'Vai trò', 'Số món / Đơn', 'Doanh thu thuần các món đã order', 'Thực thu đã chốt (thu ngân)'], [
          for (final s in r.orderStaff) [s.staffFullName, s.staffUsername, 'Nhận order', '${s.itemsCount} món', Vnd(s.netRevenue), const Vnd(0)],
          for (final c in r.cashierStaff) [c.staffFullName, c.staffUsername, 'Thu ngân', '${c.billCount} đơn', const Vnd(0), Vnd(c.netRevenue)],
        ]);

      case 'BC_KHUNGGIO':
        final list = ReportCalculator.calculateHourlyReport(bills).where((h) => h.billCount > 0).toList();
        return HubTable(
          ['Khung giờ', 'Số đơn', 'Tổng doanh thu', 'Tổng giảm giá', 'Doanh thu thuần', 'Tiền thuế VAT', 'Thực thu'],
          [
            for (final h in list)
              [h.hourLabel, h.billCount, Vnd(h.grossRevenue), Vnd(h.totalDiscount), Vnd(h.grossRevenue - h.totalDiscount), Vnd(h.vatAmount), Vnd(h.netRevenue)],
          ],
          hasBills
              ? ['TỔNG CỘNG', _sum(list, (h) => h.billCount), Vnd(_sum(list, (h) => h.grossRevenue)), Vnd(_sum(list, (h) => h.totalDiscount)),
                  Vnd(_sum(list, (h) => h.grossRevenue - h.totalDiscount)), Vnd(_sum(list, (h) => h.vatAmount)), Vnd(_sum(list, (h) => h.netRevenue))]
              : null,
        );

      case 'BC_PTTT':
        final map = ReportCalculator.calculatePaymentMethodsReport(bills);
        final list = map.entries.toList();
        return HubTable(
          ['Hình thức thanh toán', 'Số giao dịch', 'Tổng doanh thu', 'Giảm giá', 'Doanh thu thuần', 'Tiền VAT', 'Thực thu'],
          [
            for (final e in list)
              [_payLabel(e.key), e.value.billCount, Vnd(e.value.grossRevenue), Vnd(e.value.totalDiscount),
                Vnd(e.value.grossRevenue - e.value.totalDiscount), Vnd(e.value.vatAmount), Vnd(e.value.finalAmount)],
          ],
          // Số giao dịch: hóa đơn trả hỗn hợp tính ở mỗi phương thức → có thể lớn hơn số hóa đơn
          hasBills
              ? ['TỔNG CỘNG', _sum(list, (e) => e.value.billCount), Vnd(_sum(list, (e) => e.value.grossRevenue)), Vnd(_sum(list, (e) => e.value.totalDiscount)),
                  Vnd(_sum(list, (e) => e.value.grossRevenue - e.value.totalDiscount)), Vnd(_sum(list, (e) => e.value.vatAmount)),
                  Vnd(_sum(list, (e) => e.value.finalAmount))]
              : null,
        );

      case 'BC_KHUYENMAI':
        final p = ReportCalculator.calculatePromotionsReport(bills);
        final rows = <List<dynamic>>[
          for (final c in p.campaigns)
            [c.promoCode, c.name, 'Voucher / CTKM', c.usedCount, c.comboCount, Vnd(c.discountAmount)],
          if (p.pointsRedemption.usedCount > 0)
            ['KMT_POINTS', 'Đổi điểm thưởng', 'Tích điểm', p.pointsRedemption.usedCount, 0, Vnd(p.pointsRedemption.discountAmount)],
          for (final it in p.itemDiscounts.details)
            ['ITEM_PROMO', it.productName, 'Giảm theo món', it.quantity, 0, Vnd(it.discountAmount)],
        ];
        return HubTable(
          ['Mã CT / Voucher', 'Tên chương trình', 'Loại hình', 'Lượt áp dụng', 'Số combo', 'Chi phí giảm giá'],
          rows,
          rows.isNotEmpty
              ? ['TỔNG CỘNG', '', '', _sum(rows, (r) => HubTable.valueOf(r[3])), _sum(rows, (r) => HubTable.valueOf(r[4])), Vnd(_sum(rows, (r) => HubTable.valueOf(r[5])))]
              : null,
        );

      case 'BC_CTKM':
        final list = ReportCalculator.calculateCampaignReport(bills);
        return HubTable(
          ['Tên chương trình', 'Mã CT', 'Loại', 'Số hóa đơn', 'Số combo', 'Tổng giảm giá', 'Doanh thu HĐ', 'Lượt dùng voucher', 'Điểm đã đổi'],
          [
            for (final c in list)
              [c.name, c.code, c.type, c.billCount, c.comboCount, Vnd(c.discountAmount), Vnd(c.revenue), c.voucherCodesUsed, c.pointsUsed],
          ],
        );

      case 'BC_HOADON':
        final list = BillReportRows.filterByStatus(ReportCalculator.deduplicateBills(bills), billStatus);
        final paid = list.where((b) => b.status == 'PAID').toList();
        return HubTable(
          BillReportRows.summaryHeaders,
          list.map(BillReportRows.summaryRow).toList(),
          // Tổng chỉ cộng hóa đơn hoàn thành (đơn hủy không tính doanh thu) — khớp Báo cáo tổng quan
          paid.isNotEmpty ? BillReportRows.summaryTotalRow(paid) : null,
        );

      case 'BC_CHITIET_MON':
        final rows = BillReportRows.filterByStatus(ReportCalculator.deduplicateBills(bills), billStatus).expand((b) => BillReportRows.itemRows(b, productsMap: productsMap)).toList();
        return HubTable(BillReportRows.itemHeaders, rows, rows.isNotEmpty ? BillReportRows.itemTotalRow(rows) : null);

      case 'BC_XOAMON':
        final rows = BillReportRows.filterByStatus(ReportCalculator.deduplicateBills(bills), billStatus).expand((b) => BillReportRows.deletedRows(b, productsMap: productsMap)).toList();
        return HubTable(
          BillReportRows.deletedHeaders,
          rows,
          rows.isNotEmpty ? ['TỔNG CỘNG', '', '', '', '', '', _sum(rows, (r) => HubTable.valueOf(r[6])), '', Vnd(_sum(rows, (r) => HubTable.valueOf(r[8]))), '', '', ''] : null,
        );

      case 'BC_HUYMON':
        final c = ReportCalculator.calculateCancellationReport(bills);
        return HubTable(
          ['Thời điểm hủy', 'Mã hóa đơn', 'Bàn / Khu vực', 'Nhân viên', 'Lý do hủy', 'Chi tiết món', 'Giá trị thất thoát'],
          [
            for (final b in c.bills)
              [ReportDateUtils.formatDisplayDateTime(ReportDateUtils.toUtc7(b.cancelledAt)), b.billCode, b.tableName, b.staffFullName, b.reason, b.items.join(', '), Vnd(b.subTotal)],
          ],
          c.bills.isNotEmpty ? ['TỔNG CỘNG', '${c.bills.length} đơn', '', '', '', '', Vnd(_sum(c.bills, (b) => b.subTotal))] : null,
        );

      case 'BC_CAKET':
        final list = ReportCalculator.calculateCashShiftReport(shifts, bills);
        return HubTable(['Mã ca', 'Tên ca', 'Thu ngân', 'Đầu ca', 'Bán tiền mặt', 'Nộp thêm', 'Chi vặt', 'Két kỳ vọng', 'Thực kiểm', 'Chênh lệch'], [
          for (final s in list)
            [s.shiftCode, s.shiftName, s.staffFullName, Vnd(s.initialCash), Vnd(s.cashSales), Vnd(s.cashIn), Vnd(s.cashOut), Vnd(s.expectedCash), Vnd(s.actualCash), Vnd(s.difference)],
        ]);

      case 'BC_LOINHUAN':
        final gp = ReportCalculator.calculateGrossProfitReport(bills, productsMap: productsMap);
        final items = gp.items;
        return HubTable(
          ['Mã món', 'Tên món', 'Số lượng', 'Đơn giá bán', 'Đơn giá vốn', 'Doanh thu thuần', 'Tổng giá vốn', 'Lợi nhuận gộp', 'Tỷ suất LN (%)'],
          [
            for (final it in items)
              [it.productCode, it.productName, it.quantity, Vnd(it.basePrice), Vnd(it.costPrice ~/ (it.quantity > 0 ? it.quantity : 1)),
                Vnd(it.netRevenue), Vnd(it.costPrice), Vnd(it.grossProfit), _pct(it.grossProfitMarginPercent)],
          ],
          items.isNotEmpty
              ? ['TỔNG CỘNG', '', _sum(items, (i) => i.quantity), '', '', Vnd(_sum(items, (i) => i.netRevenue)), Vnd(_sum(items, (i) => i.costPrice)),
                  Vnd(_sum(items, (i) => i.grossProfit)), _margin(_sum(items, (i) => i.netRevenue), _sum(items, (i) => i.grossProfit))]
              : null,
        );

      case 'BC_CUOINGAY_Z':
      default:
        final z = ReportCalculator.generateEndOfDayZReport(
          bills: bills,
          shifts: shifts,
          tables: tables,
          productsMap: productsMap,
          storeCode: storeCode,
          storeName: storeName,
        );
        final t1 = z.tab1TongHop;
        return HubTable(['Chỉ tiêu cuối ngày', 'Giá trị', 'Ghi chú đối soát'], [
          ['Tổng doanh thu (Gross sale)', Vnd(t1.grossRevenue), 'Giá bán trước giảm giá'],
          ['Giảm giá món', Vnd(t1.itemDiscounts), 'Giảm trên món + khuyến mãi theo món'],
          ['Giảm giá đơn / voucher / đổi điểm', Vnd(t1.billDiscounts), 'Giảm cả hóa đơn'],
          ['Tổng giảm giá', Vnd(t1.totalDiscount), 'Giảm món + giảm đơn'],
          ['Doanh thu thuần (Net sale)', Vnd(t1.afterDiscount), 'Tổng doanh thu − Tổng giảm giá'],
          ['Thuế GTGT (VAT)', Vnd(t1.vatTotal), 'Đã chốt trên hóa đơn'],
          ['Thực thu', Vnd(t1.netRevenue), 'Doanh thu thuần + VAT (khách trả)'],
          ['Hoàn trả (Refund)', Vnd(t1.refundAmount), 'Đơn trả lại tiền'],
          ['Thực thu sau hoàn trả', Vnd(t1.netRevenueWithoutRefund), 'Thực thu − Hoàn trả'],
          ['Tiền mặt thu được', Vnd(z.tab2ThuChi.cashSales), 'Thu ngân chốt'],
          ['Chuyển khoản QR thu được', Vnd(z.tab2ThuChi.transferSales), 'VietQR ngân hàng'],
          ['Thẻ / khác thu được', Vnd(z.tab2ThuChi.cardSales), 'TM + CK + Thẻ = Thực thu'],
          ['Tổng sản phẩm bán ra', z.tab3HangHoa.totalItemsSold, 'Gồm cả topping'],
          ['Số hóa đơn đã hủy', t1.cancelledBillsCount, Vnd(t1.cancelledBillsAmount).toString()],
          ['Số món xóa / hủy', t1.deletedItemsCount, 'Món đã lưu bị xóa + món của đơn hủy'],
          ['Tổng tiền xóa / hủy món', Vnd(t1.deletedItemsAmount), 'Không cộng chung với giá trị đơn hủy'],
        ]);
    }
  }

  /// Dòng file Excel / PDF của màn hình "Báo cáo cuối ngày" (cùng định nghĩa với Trung tâm báo cáo & web)
  static List<List<dynamic>> endOfDayExportRows(EndOfDayReportData z) {
    final t1 = z.tab1TongHop;
    final t2 = z.tab2ThuChi;
    return [
      ['Tổng doanh thu (Gross sale)', Vnd(t1.grossRevenue), 'VND'],
      ['Giảm giá món', Vnd(t1.itemDiscounts), 'VND'],
      ['Giảm giá đơn / voucher / đổi điểm', Vnd(t1.billDiscounts), 'VND'],
      ['Tổng giảm giá', Vnd(t1.totalDiscount), 'VND'],
      ['Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá', Vnd(t1.afterDiscount), 'VND'],
      ['Tiền thuế GTGT (VAT)', Vnd(t1.vatTotal), 'VND'],
      ['Thực thu (Doanh thu thuần + VAT)', Vnd(t1.netRevenue), 'VND'],
      ['Tiền hoàn trả hàng', Vnd(t1.refundAmount), 'VND'],
      ['Thực thu sau hoàn trả', Vnd(t1.netRevenueWithoutRefund), 'VND'],
      ['Số hóa đơn hoàn tất', t1.paidBillsCount, 'Đơn'],
      ['Thực thu trung bình / đơn', Vnd(t1.avgRevenuePerBill), 'VND/đơn'],
      ['Tổng số lượng khách', t1.totalGuests, 'Khách'],
      ['Bán hàng thu tiền mặt', Vnd(t2.cashSales), 'VND'],
      ['Bán hàng chuyển khoản QR', Vnd(t2.transferSales), 'VND'],
      ['Bán hàng qua thẻ / POS', Vnd(t2.cardSales), 'VND'],
      ['Tổng thực thu (TM + CK + Thẻ)', Vnd(t2.totalRevenue), 'VND'],
      ['Tổng thu nộp tiền vào quỹ', Vnd(t2.cashInTotal), 'VND'],
      ['Tổng chi rút tiền quỹ', Vnd(t2.cashOutTotal), 'VND'],
      ['Tổng tiền hoàn trả khách', Vnd(t2.refundTotal), 'VND'],
      ['Số hóa đơn đã hủy', t1.cancelledBillsCount, 'Đơn'],
      ['Giá trị hóa đơn hủy', Vnd(t1.cancelledBillsAmount), 'VND'],
      ['Số món xóa / hủy', t1.deletedItemsCount, 'Món'],
      ['Tổng tiền xóa / hủy món', Vnd(t1.deletedItemsAmount), 'VND'],
    ];
  }
}
