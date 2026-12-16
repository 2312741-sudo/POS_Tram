/**
 * Đối chiếu chéo: MỌI báo cáo + file Excel phải ra cùng một con số.
 *  Tổng doanh thu (Gross sale) − Tổng giảm giá (món + đơn + điểm) = Doanh thu thuần (Net sale);
 *  Doanh thu thuần + VAT = Thực thu.
 * Bộ dữ liệu = golden + các ca khó: giảm % đơn, voucher, đổi điểm, KM mua X tặng Y, topping,
 * trả hỗn hợp TM + QR, hóa đơn cũ thiếu totalDiscount/subTotal, đơn hủy chưa thanh toán, bill trùng id,
 * hóa đơn tách cũ bị lưu OPEN.
 */
import { describe, it, expect } from "vitest";
import fs from "fs";
import path from "path";
import * as XLSX from "xlsx";
import {
  calculateOverviewReport, calculateRevenueByPeriod, calculateCategoryReport, calculateProductReport,
  calculateStaffPerformance, calculateHourlyReport, calculatePaymentMethodsReport, calculateGrossProfitReport,
  generateEndOfDayZReport, deduplicateBills, isRevenueBill, billSubTotal, billTotalDiscount, billNetSale,
  billFinalAmount, billItemDiscount, billOtherOrderDiscount, billPointsDiscount, HistoryOrder, ProductItem,
} from "../lib/reports";
import { buildHubTable, ReportKind } from "../lib/reports-hub";
import { soldItemRows, staffItemSummary } from "../lib/staff-sales-report";
import { splitBillLines } from "../lib/topping-split";
import {
  buildReportsWorkbook, exportOverviewReport, exportRevenueByPeriodReport, exportCategorySalesReport,
  exportProductSalesReport, exportHourlyReport, exportPaymentMethodsReport, exportGrossProfitReport, exportEndOfDayZReport,
  exportShiftPromotionsExcel, numericSafeRows, buildCampaignReportWorkbook,
} from "../lib/export";
import { calculateCampaignReport } from "../lib/promotion-report";

const g = JSON.parse(fs.readFileSync(path.resolve(__dirname, "../../docs/report_golden.json"), "utf-8"));
const productsMap: Record<string | number, ProductItem> = {};
g.catalogue.products.forEach((p: ProductItem) => {
  productsMap[p.productId || String(p.id)] = p;
  productsMap[p.name] = p;
});
g.catalogue.toppings.forEach((t: { name: string; costPrice: number }) => {
  productsMap[t.name] = { name: t.name, costPrice: t.costPrice, isTopping: true } as unknown as ProductItem;
});
const lookupTopping = (name: string) => {
  const t = g.catalogue.toppings.find((x: { name: string }) => x.name === name);
  return t ? { name: t.name, costPrice: t.costPrice } : undefined;
};

// Các ca khó dùng chung với test của app (app_flutter/test/report_consistency_test.dart)
const cases = JSON.parse(fs.readFileSync(path.resolve(__dirname, "../../docs/report_consistency_cases.json"), "utf-8"));
const extra: HistoryOrder[] = cases.extraBills;
// Bill trùng id (đồng bộ 2 nguồn) — chỉ được tính 1 lần
const bills: HistoryOrder[] = [...g.bills, ...extra, { ...g.bills[1] }];

const paid = deduplicateBills(bills).filter(isRevenueBill);
const sum = <T>(list: T[], f: (x: T) => number) => list.reduce((s, x) => s + (Number(f(x)) || 0), 0);

const o = calculateOverviewReport(bills);
const NET = o.afterDiscount;

describe("Đối chiếu chéo các báo cáo (cùng một bộ hóa đơn)", () => {
  it("Khớp số liệu chuẩn dùng chung với app", () => {
    for (const [k, v] of Object.entries(cases.expected.overview)) expect((o as unknown as Record<string, number>)[k], k).toBe(v);
    const pay = calculatePaymentMethodsReport(bills);
    for (const [m, exp] of Object.entries(cases.expected.paymentMethods as Record<string, Record<string, number>>)) {
      for (const [k, v] of Object.entries(exp)) expect((pay[m] as unknown as Record<string, number>)[k], `${m}.${k}`).toBe(v);
    }
  });

  it("Tổng quan: các thành phần cộng lại đúng", () => {
    expect(o.grossRevenue).toBe(sum(paid, billSubTotal));
    expect(o.totalDiscount).toBe(sum(paid, billTotalDiscount));
    expect(o.itemDiscounts + o.billDiscounts + o.pointsDiscounts).toBe(o.totalDiscount);
    expect(o.itemDiscounts).toBe(sum(paid, billItemDiscount));
    expect(o.billDiscounts).toBe(sum(paid, billOtherOrderDiscount));
    expect(o.pointsDiscounts).toBe(sum(paid, billPointsDiscount));
    expect(o.afterDiscount).toBe(o.grossRevenue - o.totalDiscount);
    expect(o.afterDiscount).toBe(sum(paid, billNetSale));
    expect(o.netRevenue).toBe(sum(paid, billFinalAmount));
    expect(o.paidBillsCount).toBe(paid.length);
    expect(o.grossProfit).toBe(o.afterDiscount - o.totalCostPrice);
  });

  it("Hóa đơn cũ thiếu totalDiscount: tổng giảm = giảm dòng + giảm đơn + điểm", () => {
    const legacy = extra[2];
    expect(billTotalDiscount(legacy)).toBe(4000 + 7000 + 2000);
    expect(billSubTotal(legacy)).toBe(89000);
    expect(billNetSale(legacy)).toBe(76000);
  });

  it("Hàng hóa / Nhóm hàng / Lợi nhuận gộp / NV x Món: doanh thu thuần các món = Doanh thu thuần tổng quan", () => {
    const products = calculateProductReport(bills, productsMap);
    expect(sum(products, (p) => p.grossRevenue)).toBe(o.grossRevenue);
    expect(sum(products, (p) => p.totalDiscount)).toBe(o.totalDiscount);
    expect(sum(products, (p) => p.netRevenue)).toBe(NET);
    expect(sum(products, (p) => p.itemDiscount + p.orderDiscount)).toBe(o.totalDiscount);

    const cats = calculateCategoryReport(bills, productsMap);
    expect(sum(cats, (c) => c.grossRevenue)).toBe(o.grossRevenue);
    expect(sum(cats, (c) => c.totalDiscount)).toBe(o.totalDiscount);
    expect(sum(cats, (c) => c.netRevenue)).toBe(NET);
    expect(sum(cats, (c) => c.costPrice)).toBe(sum(products, (p) => p.costPrice));

    const gp = calculateGrossProfitReport(bills, productsMap);
    expect(gp.summary.netRevenue).toBe(NET);
    expect(gp.summary.totalCOGS).toBe(sum(products, (p) => p.costPrice));

    const soldPaid = soldItemRows(bills, undefined, () => "", lookupTopping);
    expect(sum(soldPaid, (r) => r.netAmount)).toBe(NET);
    const { items } = staffItemSummary(soldPaid);
    expect(sum(items, (r) => r.netAmount)).toBe(NET);

    const staff = calculateStaffPerformance(bills);
    expect(sum(staff.orderStaff, (s) => s.netRevenue)).toBe(NET);
    expect(sum(staff.cashierStaff, (s) => s.netRevenue)).toBe(o.netRevenue);
  });

  it("Doanh thu theo ngày / khung giờ / hình thức thanh toán cộng lại = tổng quan", () => {
    const period = calculateRevenueByPeriod(bills, "DAY");
    expect(sum(period, (p) => p.billCount)).toBe(o.paidBillsCount);
    expect(sum(period, (p) => p.grossRevenue)).toBe(o.grossRevenue);
    expect(sum(period, (p) => p.discountAmount)).toBe(o.totalDiscount);
    expect(sum(period, (p) => p.vatAmount)).toBe(o.vatTotal);
    expect(sum(period, (p) => p.netRevenue)).toBe(o.netRevenue);
    expect(sum(period, (p) => p.cashRevenue + p.qrRevenue + p.cardRevenue)).toBe(o.netRevenue);

    const hourly = calculateHourlyReport(bills);
    expect(sum(hourly, (h) => h.billCount)).toBe(o.paidBillsCount);
    expect(sum(hourly, (h) => h.grossRevenue)).toBe(o.grossRevenue);
    expect(sum(hourly, (h) => h.totalDiscount)).toBe(o.totalDiscount);
    expect(sum(hourly, (h) => h.netRevenue)).toBe(o.netRevenue);

    const pay = Object.values(calculatePaymentMethodsReport(bills));
    expect(sum(pay, (p) => p.grossRevenue)).toBe(o.grossRevenue);
    expect(sum(pay, (p) => p.totalDiscount)).toBe(o.totalDiscount);
    expect(sum(pay, (p) => p.vatAmount)).toBe(o.vatTotal);
    expect(sum(pay, (p) => p.finalAmount)).toBe(o.netRevenue);
  });

  it("Báo cáo cuối ngày: tab tổng hợp, thu chi, hàng hóa, khu vực khớp nhau", () => {
    const z = generateEndOfDayZReport(bills, [], [], productsMap, { date: "2026-10-04" });
    const t1 = z.tab1_tongHop;
    expect(t1.grossRevenue).toBe(o.grossRevenue);
    expect(t1.itemDiscounts + t1.billDiscounts).toBe(t1.totalDiscount);
    expect(t1.afterDiscount).toBe(NET);
    expect(t1.netRevenue).toBe(o.netRevenue);
    expect(z.tab2_thuChi.totalRevenue).toBe(o.netRevenue);
    expect(sum(z.tab3_hangHoa.products, (p) => p.netRevenue)).toBe(NET);
    expect(sum(z.tab4_phongBan.zones, (x) => x.netRevenue)).toBe(o.netRevenue);
    expect(sum(z.tab4_phongBan.zones, (x) => x.billCount)).toBe(o.paidBillsCount);
  });

  it("Chi tiết món theo hóa đơn: giảm giá (món + đơn) của mỗi hóa đơn = tổng giảm giá hóa đơn", () => {
    for (const b of paid) {
      const parts = splitBillLines(b, lookupTopping).flatMap((l) => l.parts);
      expect(sum(parts, (p) => p.discount)).toBe(billTotalDiscount(b));
      expect(sum(parts, (p) => p.netRevenue)).toBe(billNetSale(b));
    }
  });
});

describe("Trung tâm báo cáo (bảng + dòng TỔNG CỘNG) khớp tổng quan", () => {
  const ctx = { bills, productsMap, lookupTopping, date: "2026-10-04" };
  const t = (k: ReportKind) => buildHubTable(k, ctx);
  const col = (k: ReportKind, label: string) => {
    const tb = t(k);
    const i = tb.columns.findIndex((c) => c.label === label);
    if (i < 0) throw new Error(`${k}: thiếu cột ${label}`);
    return { rowsSum: sum(tb.rows, (r) => Number(r[i])), total: tb.total ? Number(tb.total[i]) : NaN };
  };

  it("Tổng quan hub", () => {
    const rows = t("overview").rows;
    const val = (prefix: string) => rows.find((r) => String(r[0]).startsWith(prefix))![1];
    expect(val("Tổng doanh thu")).toBe(o.grossRevenue);
    expect(val("Tổng giảm giá")).toBe(o.totalDiscount);
    expect(val("Doanh thu thuần")).toBe(NET);
    expect(val("Thực thu (")).toBe(o.netRevenue);
  });

  it.each([
    ["periodRevenue", "Doanh thu thuần", () => NET], ["periodRevenue", "Thực thu", () => o.netRevenue],
    ["category", "Doanh thu thuần", () => NET], ["category", "Giảm giá (món + đơn)", () => o.totalDiscount],
    ["product", "Doanh thu thuần", () => NET], ["product", "Giảm giá (món + đơn)", () => o.totalDiscount],
    ["staffItems", "Doanh thu thuần", () => NET],
    ["hourly", "Doanh thu thuần", () => NET], ["hourly", "Thực thu", () => o.netRevenue],
    ["paymentMethods", "Doanh thu thuần", () => NET], ["paymentMethods", "Thực thu", () => o.netRevenue],
    ["grossProfit", "Doanh thu thuần", () => NET],
  ] as [ReportKind, string, () => number][])("%s / %s: tổng các dòng = dòng TỔNG = tổng quan", (k, label, want) => {
    const c = col(k, label);
    expect(c.rowsSum).toBe(want());
    expect(c.total).toBe(want());
  });

  it("Danh sách hóa đơn & chi tiết món (chỉ hóa đơn hoàn thành)", () => {
    const ctxPaid = { ...ctx, billStatus: "PAID" as const };
    const bt = buildHubTable("bills", ctxPaid);
    const ci = (label: string) => bt.columns.findIndex((c) => c.label === label);
    expect(Number(bt.total![ci("Doanh thu thuần")])).toBe(NET);
    expect(Number(bt.total![ci("Thực thu")])).toBe(o.netRevenue);
    expect(Number(bt.total![ci("Giảm giá món")]) + Number(bt.total![ci("Giảm giá đơn / voucher / điểm")])).toBe(o.totalDiscount);
    const it = buildHubTable("billItems", ctxPaid);
    const ii = (label: string) => it.columns.findIndex((c) => c.label === label);
    expect(Number(it.total![ii("Thành tiền")])).toBe(NET);
    expect(Number(it.total![ii("Giảm giá (món + đơn)")])).toBe(o.totalDiscount);
    expect(Number(it.total![ii("Thành tiền trước giảm")])).toBe(o.grossRevenue);
  });

  it("Cuối ngày hub", () => {
    const rows = t("endOfDay").rows;
    const val = (prefix: string) => Number(rows.find((r) => String(r[0]).startsWith(prefix))![1]);
    expect(val("Doanh thu thuần")).toBe(NET);
    expect(val("Thực thu")).toBe(o.netRevenue);
    expect(val("Tiền mặt") + val("Chuyển khoản") + val("Thẻ")).toBe(o.netRevenue);
  });
});

describe("File Excel tổng hợp: dòng TỔNG CỘNG của mỗi sheet khớp tổng quan", () => {
  const wb = buildReportsWorkbook({ bills, productsMap, lookupTopping, rangeLabel: "04/10/2026", range: { from: "2026-10-04", to: "2026-10-04" } });
  const sheet = (name: string) => {
    const r = XLSX.utils.sheet_to_json<unknown[]>(wb.Sheets[name], { header: 1 });
    const header = r[3] as string[];
    const body = (r.slice(4) as unknown[][]);
    const total = body.find((x) => String(x[0] ?? "").startsWith("TỔNG"));
    const data = body.filter((x) => x !== total);
    return {
      total: (label: string) => Number(total![header.indexOf(label)]),
      rowsSum: (label: string) => { const i = header.indexOf(label); if (i < 0) throw new Error(`${name}: thiếu cột ${label}`); return sum(data, (x) => Number(x[i])); },
    };
  };

  it("Tổng quan sheet", () => {
    const r = XLSX.utils.sheet_to_json<unknown[]>(wb.Sheets["Tổng quan"], { header: 1 }) as unknown[][];
    const val = (prefix: string) => Number(r.find((x) => String(x[0] ?? "").startsWith(prefix))![1]);
    expect(val("Doanh thu thuần")).toBe(NET);
    expect(val("Thực thu =")).toBe(o.netRevenue);
    expect(val("Tổng giảm giá")).toBe(o.totalDiscount);
  });

  it.each([
    ["Doanh thu theo ngày", "Doanh thu thuần", () => NET], ["Doanh thu theo ngày", "Thực thu", () => o.netRevenue],
    ["Thanh toán", "Doanh thu thuần", () => NET], ["Thanh toán", "Thực thu", () => o.netRevenue],
    ["Hàng hóa", "Doanh thu thuần", () => NET], ["Hàng hóa", "Giảm giá (món + đơn)", () => o.totalDiscount],
    ["Nhóm hàng", "Doanh thu thuần", () => NET],
    ["Khung giờ", "Doanh thu thuần", () => NET], ["Khung giờ", "Thực thu", () => o.netRevenue],
    ["Hóa đơn", "Doanh thu thuần", () => NET], ["Hóa đơn", "Thực thu", () => o.netRevenue], ["Hóa đơn", "Tổng giảm giá", () => o.totalDiscount],
    ["Lợi nhuận gộp", "Doanh thu thuần", () => NET],
  ] as [string, string, () => number][])("%s / %s", (name, label, want) => {
    const s = sheet(name);
    expect(s.total(label)).toBe(want());
    if (name !== "Hóa đơn") expect(s.rowsSum(label)).toBe(want());
  });

  it("Chi tiết món đã bán & NV x Món: Thành tiền = Doanh thu thuần", () => {
    expect(sheet("Chi tiết món đã bán").total("Thành tiền")).toBe(NET);
    expect(sheet("NV x Món").total("Doanh thu thuần")).toBe(NET);
  });
});

describe("Các file Excel xuất riêng từng báo cáo khớp tổng quan", () => {
  const find = (rows: (string | number)[][], prefix: string, col = 1) => Number(rows.find((r) => String(r[0]).startsWith(prefix))![col]);
  it("Tổng quan", () => {
    const { opts } = exportOverviewReport(o)!;
    const rows = opts.rows as (string | number)[][];
    expect(find(rows, "Doanh thu thuần")).toBe(NET);
    expect(find(rows, "Thực thu (")).toBe(o.netRevenue);
  });
  it.each([
    ["period", () => exportRevenueByPeriodReport(calculateRevenueByPeriod(bills, "DAY"))!],
    ["category", () => exportCategorySalesReport(calculateCategoryReport(bills, productsMap))!],
    ["product", () => exportProductSalesReport(calculateProductReport(bills, productsMap))!],
    ["hourly", () => exportHourlyReport(calculateHourlyReport(bills))!],
    ["payment", () => exportPaymentMethodsReport(calculatePaymentMethodsReport(bills))!],
    ["grossProfit", () => exportGrossProfitReport(calculateGrossProfitReport(bills, productsMap))!],
  ] as [string, () => { opts: { headers: string[]; totalRow?: (string | number)[] } }][])("%s: cột Doanh thu thuần ở dòng tổng = %s", (_k, run) => {
    const { opts } = run();
    const i = opts.headers.findIndex((h) => h.startsWith("Doanh thu thuần"));
    expect(i).toBeGreaterThanOrEqual(0);
    expect(Number(opts.totalRow![i])).toBe(NET);
    const j = opts.headers.findIndex((h) => h.startsWith("Thực thu"));
    if (j >= 0) expect(Number(opts.totalRow![j])).toBe(o.netRevenue);
  });
  it("Cuối ngày", () => {
    const z = generateEndOfDayZReport(bills, [], [], productsMap, { date: "2026-10-04" });
    const { opts } = exportEndOfDayZReport(z)!;
    const rows = opts.rows as (string | number)[][];
    const v = (label: string) => Number(rows.find((r) => String(r[1]).startsWith(label))![2]);
    expect(v("Doanh thu thuần (")).toBe(NET);
    expect(v("Thực thu (")).toBe(o.netRevenue);
    expect(v("Tổng thực thu (TM")).toBe(o.netRevenue);
    expect(v("Tổng doanh thu thuần các món")).toBe(NET);
  });
  it("Khuyến mãi theo ca: giảm món + giảm đơn + điểm = tổng giảm; doanh thu thuần, thực thu = tổng quan", () => {
    const shift = { shiftCode: "CA1", staffFullName: "Thu ngân", storeCode: "TRAM01" } as never;
    const { opts } = exportShiftPromotionsExcel(shift, bills)!;
    const i = (h: string) => opts.headers.indexOf(h);
    const tr = opts.totalRow!;
    expect(Number(tr[i("Tổng doanh thu")])).toBe(o.grossRevenue);
    expect(Number(tr[i("Giảm giá món")]) + Number(tr[i("Giảm giá đơn / voucher")]) + Number(tr[i("Giảm giá đổi điểm")])).toBe(o.totalDiscount);
    expect(Number(tr[i("Tổng giảm giá")])).toBe(o.totalDiscount);
    expect(Number(tr[i("Doanh thu thuần")])).toBe(NET);
    expect(Number(tr[i("Thực thu")])).toBe(o.netRevenue);
  });
});

describe("Excel: ô bằng 0 phải là SỐ 0, không phải dấu gạch", () => {
  it("numericSafeRows: cột số → gạch/trống thành 0; dòng tổng → ô trống", () => {
    const r = numericSafeRows(4, [["A", 1, "—", "x"], ["B", "-", 2, "—"]], ["TỔNG", 1, "—", "—"]);
    expect(r.rows).toEqual([["A", 1, 0, "x"], ["B", 0, 2, "—"]]);
    expect(r.totalRow).toEqual(["TỔNG", 1, "", "—"]);
  });
  it("Báo cáo khuyến mãi theo chương trình: cột combo / giảm giá / điểm đều là số", () => {
    const wb = buildCampaignReportWorkbook(calculateCampaignReport(bills));
    for (const name of wb.SheetNames) {
      const aoa = XLSX.utils.sheet_to_json<unknown[]>(wb.Sheets[name], { header: 1 }) as unknown[][];
      const hi = aoa.findIndex((r) => r.some((c) => String(c).includes("combo")));
      const header = aoa[hi] as string[];
      const comboCol = header.findIndex((h) => String(h).includes("combo"));
      const data = aoa.slice(hi + 1).filter((r) => r.length > comboCol && r[0] != null && !String(r[0]).startsWith("CHI TIẾT") && !String(r[0]).startsWith("Chương trình"));
      expect(data.length).toBeGreaterThan(0);
      for (const r of data) expect(typeof r[comboCol], `${name}: ${JSON.stringify(r)}`).toBe("number");
    }
  });
  it("Hub khuyến mãi / nhân viên không còn dấu gạch ở cột số", () => {
    const ctx = { bills, productsMap, lookupTopping };
    for (const k of ["promotions", "staff", "product", "grossProfit", "billItems", "bills"] as ReportKind[]) {
      const tb = buildHubTable(k, ctx);
      const numericCols = tb.columns.map((c) => c.type === "money" || c.type === "int");
      for (const row of [...tb.rows, ...(tb.total ? [tb.total] : [])]) {
        row.forEach((v, i) => { if (numericCols[i]) expect(v === "-" || v === "—", `${k} cột ${tb.columns[i].label}`).toBe(false); });
      }
    }
  });
});
